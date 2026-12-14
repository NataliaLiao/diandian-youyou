export interface Env {
  PAIR_ROOM: DurableObjectNamespace;
}

type PetId = "siamese" | "westie";

interface PaperNote {
  id: string;
  fromPet: PetId;
  fromName: string;
  text: string;
  tag: string;
  timestamp: number;
}

interface SyncPayload {
  text?: string;
  tag?: string;
  noteId?: string;
  reaction?: string;
  partnerOnline?: boolean;
  partnerName?: string;
  visitorPet?: PetId;
  hostPet?: PetId;
  pendingNotes?: PaperNote[];
}

interface SyncEnvelope {
  type: string;
  pet?: PetId;
  senderName?: string;
  payload?: SyncPayload;
  timestamp?: number;
}

function isValidPet(v: string | null): v is PetId {
  return v === "siamese" || v === "westie";
}

function partnerOf(pet: PetId): PetId {
  return pet === "siamese" ? "westie" : "siamese";
}

function defaultName(pet: PetId): string {
  return pet === "siamese" ? "小满" : "阿屿";
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);

    if (url.pathname === "/" || url.pathname === "/health") {
      return new Response(
        JSON.stringify({ ok: true, service: "pet-duo-sync", version: "1.0.0" }),
        { headers: { "content-type": "application/json; charset=utf-8" } }
      );
    }

    const match = url.pathname.match(/^\/room\/([A-Za-z0-9_-]{4,32})$/);
    if (match) {
      const roomCode = match[1].toUpperCase();
      const pet = url.searchParams.get("pet");
      if (!isValidPet(pet)) {
        return new Response("Missing valid pet query param (siamese|westie)", { status: 400 });
      }
      const id = env.PAIR_ROOM.idFromName(roomCode);
      const stub = env.PAIR_ROOM.get(id);
      return stub.fetch(request);
    }

    return new Response("Not Found", { status: 404 });
  },
};

export class PairRoom {
  private state: DurableObjectState;
  private sockets: Map<PetId, { ws: WebSocket; name: string }> = new Map();

  constructor(state: DurableObjectState) {
    this.state = state;
  }

  async fetch(request: Request): Promise<Response> {
    if (request.headers.get("Upgrade") !== "websocket") {
      return new Response("Expected WebSocket upgrade", { status: 426 });
    }

    const url = new URL(request.url);
    const petParam = url.searchParams.get("pet");
    if (!isValidPet(petParam)) {
      return new Response("Invalid pet", { status: 400 });
    }
    const pet: PetId = petParam;
    const name = (url.searchParams.get("name") || "").trim() || defaultName(pet);

    const pair = new WebSocketPair();
    const [client, server] = Object.values(pair);
    server.accept();

    const prev = this.sockets.get(pet);
    if (prev) {
      try {
        prev.ws.close(1000, "replaced");
      } catch {}
    }

    this.sockets.set(pet, { ws: server, name });

    server.addEventListener("message", async (evt) => {
      if (typeof evt.data !== "string") return;
      await this.handleMessage(pet, name, evt.data);
    });

    server.addEventListener("close", () => {
      if (this.sockets.get(pet)?.ws === server) {
        this.sockets.delete(pet);
        this.broadcastPresence();
      }
    });

    server.addEventListener("error", () => {
      if (this.sockets.get(pet)?.ws === server) {
        this.sockets.delete(pet);
        this.broadcastPresence();
      }
    });

    await this.sendRoomState(pet, server);
    this.broadcastPresence();

    return new Response(null, { status: 101, webSocket: client });
  }

  private async sendRoomState(pet: PetId, ws: WebSocket) {
    const partner = partnerOf(pet);
    const partnerEntry = this.sockets.get(partner);
    const notesKey = `pending_notes_${pet}`;
    const pendingNotes = (await this.state.storage.get<PaperNote[]>(notesKey)) || [];
    const visit = await this.state.storage.get<{ visitorPet: PetId; hostPet: PetId }>("visit_state");

    const envelope: SyncEnvelope = {
      type: "room_state",
      timestamp: Date.now() / 1000,
      payload: {
        partnerOnline: Boolean(partnerEntry),
        partnerName: partnerEntry?.name,
        visitorPet: visit?.visitorPet,
        hostPet: visit?.hostPet,
        pendingNotes: pendingNotes.length > 0 ? pendingNotes : undefined,
      },
    };

    try {
      ws.send(JSON.stringify(envelope));
      if (pendingNotes.length > 0) {
        await this.state.storage.delete(notesKey);
      }
    } catch {}
  }

  private broadcastPresence() {
    for (const pet of ["siamese", "westie"] as const) {
      const entry = this.sockets.get(pet);
      if (!entry) continue;
      const partner = partnerOf(pet);
      const partnerEntry = this.sockets.get(partner);
      const envelope: SyncEnvelope = {
        type: "presence",
        timestamp: Date.now() / 1000,
        payload: {
          partnerOnline: Boolean(partnerEntry),
          partnerName: partnerEntry?.name,
        },
      };
      try {
        entry.ws.send(JSON.stringify(envelope));
      } catch {}
    }
  }

  private async handleMessage(senderPet: PetId, fallbackName: string, raw: string) {
    let env: SyncEnvelope;
    try {
      env = JSON.parse(raw);
    } catch {
      return;
    }

    const senderName = env.senderName?.trim() || fallbackName;
    if (env.type === "hello") {
      const entry = this.sockets.get(senderPet);
      if (entry && senderName) {
        entry.name = senderName;
      }
      this.broadcastPresence();
      return;
    }

    const targetPet = partnerOf(senderPet);

    if (env.type === "visit_start") {
      await this.state.storage.put("visit_state", {
        visitorPet: senderPet,
        hostPet: targetPet,
      });
    } else if (env.type === "visit_return") {
      await this.state.storage.delete("visit_state");
    }

    const targetEntry = this.sockets.get(targetPet);
    if (targetEntry) {
      try {
        targetEntry.ws.send(raw);
        return;
      } catch {
        this.sockets.delete(targetPet);
        this.broadcastPresence();
      }
    }

    // Partner offline -> persist paper note so it pops up when partner wakes their Mac
    if (env.type === "note_send" && env.payload?.text) {
      const notesKey = `pending_notes_${targetPet}`;
      const existing = (await this.state.storage.get<PaperNote[]>(notesKey)) || [];
      existing.push({
        id: env.payload.noteId || crypto.randomUUID(),
        fromPet: senderPet,
        fromName: senderName,
        text: env.payload.text,
        tag: env.payload.tag || "💕",
        timestamp: env.timestamp || Date.now() / 1000,
      });
      await this.state.storage.put(notesKey, existing.slice(-10));
    }
  }
}
