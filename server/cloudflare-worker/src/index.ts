export { PairingHub } from './pairing';
export interface Env { PAIR_ROOM: DurableObjectNamespace; PAIRING_HUB: DurableObjectNamespace }
type Pet = "siamese" | "westie";
type Device = { pet: Pet; token_hash: string; generation: number };
type Session = { pet: Pet; hash: string; generation: number; name: string; count: number; window: number };
const pets: Pet[] = ["siamese", "westie"];
const other = (pet: Pet): Pet => pet === "siamese" ? "westie" : "siamese";
const validPet = (value: unknown): value is Pet => pets.includes(value as Pet);
const json = (value: unknown, status = 200) => Response.json(value, { status, headers: { "Cache-Control": "no-store" } });
const error = (code: string, status = 400) => json({ error: code }, status);
const hash = async (value: string) => Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value))), x => x.toString(16).padStart(2, "0")).join("");
const randomCode = () => crypto.randomUUID().replaceAll("-", "").toUpperCase();

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    if (["/", "/health"].includes(url.pathname)) return json({ ok: true, service: "diandian-youyou-sync", version: "1.2.0", protocol: 2, shortPairing: true });
    if (/^\/v3\/pairing\/(create|claim|status|approve|result|cancel)$/.test(url.pathname)) {
      return env.PAIRING_HUB.get(env.PAIRING_HUB.idFromName('short-codes')).fetch(request);
    }
    const match = /^\/v2\/rooms\/([a-fA-F0-9]{32})\/(bind|transfer|socket)$/.exec(url.pathname);
    if (!match) return error(url.pathname.startsWith("/room/") ? "upgrade_required" : "not_found", url.pathname.startsWith("/room/") ? 426 : 404);
    // Never log the room path, Authorization header, bodies, or paper notes.
    const id = env.PAIR_ROOM.idFromName(match[1].toUpperCase());
    return env.PAIR_ROOM.get(id).fetch(request);
  }
};

export class PairRoom {
  private state: DurableObjectState;
  constructor(state: DurableObjectState) {
    this.state = state;
    state.storage.sql.exec(`CREATE TABLE IF NOT EXISTS devices (pet TEXT PRIMARY KEY, token_hash TEXT NOT NULL, generation INTEGER NOT NULL)`);
    state.storage.sql.exec(`CREATE TABLE IF NOT EXISTS revoked (token_hash TEXT PRIMARY KEY)`);
    state.storage.sql.exec(`CREATE TABLE IF NOT EXISTS transfers (pet TEXT PRIMARY KEY, code_hash TEXT NOT NULL, expires INTEGER NOT NULL, generation INTEGER NOT NULL)`);
    state.storage.sql.exec(`CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)`);
    state.storage.sql.exec(`CREATE TABLE IF NOT EXISTS notes (id TEXT PRIMARY KEY, target TEXT NOT NULL, value TEXT NOT NULL, created INTEGER NOT NULL)`);
    state.storage.sql.exec(`CREATE TABLE IF NOT EXISTS rate (key TEXT PRIMARY KEY, window INTEGER NOT NULL, count INTEGER NOT NULL)`);
    state.storage.sql.exec(`CREATE TABLE IF NOT EXISTS short_commits (id TEXT PRIMARY KEY, candidate_hash TEXT NOT NULL, created INTEGER NOT NULL)`);
  }
  private device(pet: Pet): Device | undefined {
    return this.state.storage.sql.exec<Device>("SELECT * FROM devices WHERE pet = ?", pet).toArray()[0];
  }
  private active(session: Session): boolean {
    const current = this.device(session.pet);
    return current?.token_hash === session.hash && current?.generation === session.generation;
  }
  private sockets(pet: Pet): WebSocket[] {
    return this.state.getWebSockets(pet).filter(ws => {
      const session = ws.deserializeAttachment() as Session | null;
      return ws.readyState === 1 && !!session && this.active(session);
    });
  }
  private send(ws: WebSocket, value: unknown) {
    try { ws.send(JSON.stringify(value)); } catch { /* close handler handles presence */ }
  }
  private revokeSockets(pet: Pet, except?: WebSocket) {
    for (const ws of this.state.getWebSockets(pet)) {
      if (ws === except) continue;
      this.send(ws, { type: "device_revoked" });
      try { ws.close(4001, "device_revoked"); } catch {}
    }
  }
  private limited(): boolean {
    const window = Math.floor(Date.now() / 60000);
    const row = this.state.storage.sql.exec<{ window: number; count: number }>("SELECT window, count FROM rate WHERE key = 'auth'").toArray()[0];
    const count = row?.window === window ? row.count + 1 : 1;
    this.state.storage.sql.exec("INSERT OR REPLACE INTO rate VALUES ('auth', ?, ?)", window, count);
    return count > 40;
  }
  async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);
    // Only reachable through a DO binding; the public Worker rejects /_pairing paths.
    if (url.pathname.startsWith('/_pairing/')) return this.pairing(request);
    const action = url.pathname.split("/").pop();
    if (action === "socket") {
      if (this.limited()) return error("rate_limited", 429);
      const pet = url.searchParams.get("pet");
      const secret = request.headers.get("Authorization")?.replace(/^Bearer /, "") || "";
      if (!validPet(pet) || !/^[a-fA-F0-9]{64}$/.test(secret)) return error("device_revoked", 401);
      const tokenHash = await hash(secret);
      const current = this.device(pet);
      if (!current || current.token_hash !== tokenHash) return error("device_revoked", 401);
      if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") return error("upgrade_required", 426);
      const [client, server] = Object.values(new WebSocketPair());
      const session: Session = { pet, hash: tokenHash, generation: current.generation, name: (url.searchParams.get("name") || pet).slice(0, 40), count: 0, window: Date.now() };
      // Duplicate sessions of the SAME credential may reconnect, but the old session cannot mutate state.
      for (const ws of this.state.getWebSockets(pet)) {
        this.send(ws, { type: "session_replaced" });
        try { ws.close(4002, "session_replaced"); } catch {}
      }
      this.state.acceptWebSocket(server, [pet]);
      server.serializeAttachment(session);
      this.roomState(server, session);
      this.presence();
      return new Response(null, { status: 101, webSocket: client });
    }
    if (request.method !== "POST") return error("method_not_allowed", 405);
    if (Number(request.headers.get("Content-Length") || 0) > 2048) return error("too_large", 413);
    const raw = await request.text();
    if (raw.length > 2048) return error("too_large", 413);
    if (this.limited()) return error("rate_limited", 429);
    let body: Record<string, unknown>;
    try { body = JSON.parse(raw); } catch { return error("bad_request"); }
    if (!body || typeof body !== "object" || !validPet(body.pet)) return error("bad_request");
    const pet = body.pet;
    if (action === "bind") {
      if (typeof body.deviceToken !== "string" || !/^[a-fA-F0-9]{64}$/.test(body.deviceToken)) return error("bad_request");
      const tokenHash = await hash(body.deviceToken);
      const codeHash = typeof body.transferCode === "string" && body.transferCode ? await hash(body.transferCode.toUpperCase()) : "";
      let changed = false;
      const response = this.state.storage.transactionSync(() => {
        if (this.state.storage.sql.exec("SELECT 1 FROM revoked WHERE token_hash = ?", tokenHash).toArray().length) return error("device_revoked", 401);
        const existing = this.device(pet);
        if (existing?.token_hash === tokenHash) return json({ ok: true, generation: existing.generation });
        if (existing) {
          const transfer = this.state.storage.sql.exec<{ code_hash: string; expires: number; generation: number }>("SELECT * FROM transfers WHERE pet = ?", pet).toArray()[0];
          if (!codeHash) return error("takeover_required", 409);
          if (!transfer || transfer.code_hash !== codeHash || transfer.expires < Date.now() || transfer.generation !== existing.generation) return error("invalid_transfer", 403);
          this.state.storage.sql.exec("INSERT OR IGNORE INTO revoked VALUES (?)", existing.token_hash);
        }
        const generation = (existing?.generation || 0) + 1;
        this.state.storage.sql.exec("INSERT OR REPLACE INTO devices VALUES (?, ?, ?)", pet, tokenHash, generation);
        this.state.storage.sql.exec("DELETE FROM transfers WHERE pet = ?", pet);
        changed = true;
        return json({ ok: true, generation });
      });
      if (changed) { this.revokeSockets(pet); this.presence(); }
      return response;
    }
    if (action === "transfer") {
      const secret = request.headers.get("Authorization")?.replace(/^Bearer /, "") || "";
      if (!/^[a-fA-F0-9]{64}$/.test(secret) || !validPet(body.targetPet)) return error("device_revoked", 401);
      const tokenHash = await hash(secret);
      const code = randomCode();
      const codeHash = await hash(code);
      // No await between authorization, generation capture and write.
      const issuer = this.device(pet);
      if (issuer?.token_hash !== tokenHash) return error("device_revoked", 401);
      const target = this.device(body.targetPet);
      if (!target) return error("not_bound", 409);
      const expiresAt = Date.now() + 10 * 60 * 1000;
      this.state.storage.sql.exec("INSERT OR REPLACE INTO transfers VALUES (?, ?, ?, ?)", body.targetPet, codeHash, expiresAt, target.generation);
      return json({ code, expiresAt });
    }
    return error("not_found", 404);
  }
  private async pairing(request: Request): Promise<Response> {
    const body = await request.json() as any;
    const action = new URL(request.url).pathname.split('/').pop();
    if (action === 'receipt') {
      const receipt = this.state.storage.sql.exec<{candidate_hash:string}>('SELECT candidate_hash FROM short_commits WHERE id=?',body.id).toArray()[0];
      return json({committed:!!receipt && receipt.candidate_hash === body.candidateHash});
    }
    // A successful self-transfer revokes its issuer. Its exact internal retry must still succeed.
    if (action === 'commit' && typeof body.id === 'string') {
      const done = this.state.storage.sql.exec<{candidate_hash:string}>('SELECT candidate_hash FROM short_commits WHERE id=?',body.id).toArray()[0];
      if (done) return done.candidate_hash === body.candidateHash ? json({ok:true}) : error('invalid_code');
    }
    const issuer = validPet(body.issuer) ? this.device(body.issuer) : undefined;
    if (!issuer || issuer.token_hash !== body.issuerHash || (body.issuerGeneration != null && issuer.generation !== body.issuerGeneration)) return error('device_revoked', 401);
    if (action === 'check') return json({ok:true});
    if (!validPet(body.target) || !['join','transfer'].includes(body.mode)) return error('bad_request');
    const target = this.device(body.target);
    if (action === 'authorize') {
      if (body.mode === 'join' && (target || body.target === body.issuer)) return error('already_paired',409);
      if (body.mode === 'transfer' && !target) return error('not_bound',409);
      return json({issuerGeneration:issuer.generation,targetGeneration:target?.generation || 0});
    }
    if (action !== 'commit' || typeof body.candidateHash !== 'string' || !/^[a-f0-9]{64}$/.test(body.candidateHash) || typeof body.id !== 'string') return error('bad_request');
    if ((target?.generation || 0) !== body.targetGeneration || (body.mode === 'join' && target) || (body.mode === 'transfer' && !target)) return error('stale_invitation',409);
    if (this.state.storage.sql.exec('SELECT 1 FROM revoked WHERE token_hash=?',body.candidateHash).toArray().length) return error('device_revoked',401);
    if (body.candidateHash === issuer.token_hash) return error('bad_request');
    this.state.storage.transactionSync(() => {
      if (target) this.state.storage.sql.exec('INSERT OR IGNORE INTO revoked VALUES (?)',target.token_hash);
      this.state.storage.sql.exec('INSERT OR REPLACE INTO devices VALUES (?,?,?)',body.target,body.candidateHash,(target?.generation || 0)+1);
      this.state.storage.sql.exec('DELETE FROM transfers WHERE pet=?',body.target);
      this.state.storage.sql.exec('INSERT INTO short_commits VALUES (?,?,?)',body.id,body.candidateHash,Date.now());
      this.state.storage.sql.exec('DELETE FROM short_commits WHERE created<?',Date.now()-86400000);
    });
    this.revokeSockets(body.target);
    this.presence();
    return json({ok:true});
  }
  private roomState(ws: WebSocket, session: Session) {
    const peer = this.sockets(other(session.pet))[0]?.deserializeAttachment() as Session | undefined;
    const visit = this.state.storage.sql.exec<{ value: string }>("SELECT value FROM meta WHERE key = 'visit'").toArray()[0];
    const notes = this.state.storage.sql.exec<{ value: string }>("SELECT value FROM notes WHERE target = ? ORDER BY created", session.pet).toArray().map(row => JSON.parse(row.value));
    this.send(ws, { type: "room_state", payload: { partnerOnline: !!peer, partnerName: peer?.name, ...(visit ? JSON.parse(visit.value) : {}), pendingNotes: notes } });
  }
  private presence() {
    for (const pet of pets) {
      const peer = this.sockets(other(pet))[0]?.deserializeAttachment() as Session | undefined;
      for (const ws of this.sockets(pet)) this.send(ws, { type: "presence", payload: { partnerOnline: !!peer, partnerName: peer?.name } });
    }
  }
  webSocketMessage(ws: WebSocket, message: string | ArrayBuffer) {
    const session = ws.deserializeAttachment() as Session | null;
    if (!session || !this.active(session)) { this.send(ws, { type: "device_revoked" }); ws.close(4001, "device_revoked"); return; }
    if (ws.readyState !== 1) return;
    if (typeof message !== "string" || message.length > 4096) { ws.close(1009, "too_large"); return; }
    if (Date.now() - session.window >= 10000) { session.count = 0; session.window = Date.now(); }
    if (++session.count > 40) { ws.close(1008, "rate_limited"); return; }
    ws.serializeAttachment(session);
    let env: any;
    try { env = JSON.parse(message); } catch { return; }
    if (!env || typeof env !== "object") return;
    const payload = env.payload && typeof env.payload === "object" ? env.payload : {};
    if (env.type === "hello") { this.presence(); return; }
    if (env.type === "note_ack" && typeof payload.noteId === "string") {
      this.state.storage.sql.exec("DELETE FROM notes WHERE id = ? AND target = ?", payload.noteId, session.pet); return;
    }
    if (!["poke", "feed", "ball", "nuzzle", "note_send", "note_react", "visit_start", "visit_return"].includes(env.type)) return;
    const target = other(session.pet);
    const clean: Record<string, string> = {};
    for (const field of ["text", "tag", "reaction", "noteId"]) if (typeof payload[field] === "string") clean[field] = payload[field].slice(0, field === "text" ? 1000 : 80);
    if (env.type === "visit_start") this.state.storage.sql.exec("INSERT OR REPLACE INTO meta VALUES ('visit', ?)", JSON.stringify({ visitorPet: session.pet, hostPet: target }));
    if (env.type === "visit_return") this.state.storage.sql.exec("DELETE FROM meta WHERE key = 'visit'");
    if (env.type === "note_send" && clean.text) {
      clean.noteId = clean.noteId || crypto.randomUUID();
      const note = { id: clean.noteId, fromPet: session.pet, fromName: session.name, text: clean.text, tag: clean.tag || "💕", timestamp: Date.now() / 1000 };
      this.state.storage.sql.exec("INSERT OR IGNORE INTO notes VALUES (?, ?, ?, ?)", clean.noteId, target, JSON.stringify(note), Date.now());
      this.state.storage.sql.exec("DELETE FROM notes WHERE target = ? AND id NOT IN (SELECT id FROM notes WHERE target = ? ORDER BY created DESC LIMIT 10)", target, target);
    }
    const envelope = { type: env.type, pet: session.pet, senderName: session.name, payload: clean, timestamp: Date.now() / 1000 };
    for (const peer of this.sockets(target)) this.send(peer, envelope);
  }
  webSocketClose(ws: WebSocket, code: number) { try { ws.close(code, "closed"); } catch {} this.presence(); }
  webSocketError(ws: WebSocket) { try { ws.close(1011, "connection_error"); } catch {} this.presence(); }
}
