import asyncio
import fcntl
import hashlib
import hmac
import json
import logging
import os
import re
import secrets
import sqlite3
import sys
import time
from contextlib import asynccontextmanager, contextmanager
from dataclasses import dataclass
from pathlib import Path

from fastapi import FastAPI, Request, WebSocket, WebSocketDisconnect
from fastapi.responses import JSONResponse

# PocketBay may launch the ASGI app directly rather than invoking main.py.
# Apply privacy defaults at import so both supported entry paths honor them.
logging.getLogger("uvicorn.access").disabled = True

class ProtocolDiagnostic(logging.Filter):
    def filter(self, record):
        if record.getMessage() == "Invalid HTTP request received.":
            exc = sys.exc_info()[1]
            reason = str(exc).lower() if exc else ""
            # Classify framing failures without emitting headers, paths or credentials.
            category = "unclassified_framing"
            for marker, label in (("multiple host", "duplicate_host_header"),
                                  ("missing mandatory host", "missing_host_header"),
                                  ("illegal request line", "invalid_request_line"),
                                  ("illegal header", "invalid_header")):
                if marker in reason: category = label; break
            record.msg = "Invalid HTTP request received (" + category + ")."
            record.args = ()
        return True

logging.getLogger("uvicorn.error").addFilter(ProtocolDiagnostic())

PETS = ("siamese", "westie")
def now(): return int(time.time() * 1000)
def digest(value): return hashlib.sha256(value.encode()).hexdigest()
def peer(pet): return "westie" if pet == "siamese" else "siamese"
def valid_room(room): return bool(re.fullmatch(r"[a-fA-F0-9]{32}", room))
def valid_token(token): return isinstance(token, str) and bool(re.fullmatch(r"[a-fA-F0-9]{64}", token))
def response(value, status=200): return JSONResponse(value, status_code=status, headers={"Cache-Control": "no-store"})
def failure(code, status=400): return response({"error": code}, status)


class Store:
    def __init__(self, path):
        Path(path).parent.mkdir(parents=True, exist_ok=True)
        # One live process per volume: never silently split WebSocket ownership.
        self.lock = open(str(path) + '.lock', 'a')
        fcntl.flock(self.lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        self.db = sqlite3.connect(path, isolation_level=None, timeout=10)
        os.chmod(path, 0o600)
        self.db.row_factory = sqlite3.Row
        self.db.execute("PRAGMA journal_mode=WAL")
        self.db.execute("PRAGMA synchronous=FULL")
        # CREATE IF NOT EXISTS is the initial schema migration, owned by the application.
        self.db.executescript('''
          CREATE TABLE IF NOT EXISTS devices(room TEXT,pet TEXT,token_hash TEXT,generation INTEGER,PRIMARY KEY(room,pet));
          CREATE TABLE IF NOT EXISTS revoked(room TEXT,token_hash TEXT,PRIMARY KEY(room,token_hash));
          CREATE TABLE IF NOT EXISTS transfers(room TEXT,pet TEXT,code_hash TEXT,expires INTEGER,generation INTEGER,PRIMARY KEY(room,pet));
          CREATE TABLE IF NOT EXISTS visits(room TEXT PRIMARY KEY,value TEXT);
          CREATE TABLE IF NOT EXISTS notes(room TEXT,id TEXT,target TEXT,value TEXT,created INTEGER,PRIMARY KEY(room,id));
        ''')
    def one(self, sql, *args): return self.db.execute(sql, args).fetchone()
    def execute(self, sql, *args): return self.db.execute(sql, args)
    @contextmanager
    def transaction(self):
        self.db.execute("BEGIN IMMEDIATE")
        try:
            yield
            self.db.execute("COMMIT")
        except BaseException:
            self.db.execute("ROLLBACK")
            raise
    def device(self, room, pet): return self.one("SELECT * FROM devices WHERE room=? AND pet=?", room, pet)
    def authorized(self, room, pet, token_hash):
        device = self.device(room, pet)
        return device if device and hmac.compare_digest(device["token_hash"], token_hash) else None
    def bind(self, room, pet, token, code):
        hashed = digest(token)
        with self.transaction():
            if self.one("SELECT 1 FROM revoked WHERE room=? AND token_hash=?", room, hashed):
                return "device_revoked", 401, False
            previous = self.device(room, pet)
            if previous and hmac.compare_digest(previous["token_hash"], hashed):
                return {"ok": True, "generation": previous["generation"]}, 200, False
            if previous:
                if not code: return "takeover_required", 409, False
                transfer = self.one("SELECT * FROM transfers WHERE room=? AND pet=?", room, pet)
                if not transfer or transfer["expires"] < now() or transfer["generation"] != previous["generation"] or not hmac.compare_digest(transfer["code_hash"], digest(code.upper())):
                    return "invalid_transfer", 403, False
                self.execute("INSERT OR IGNORE INTO revoked VALUES (?,?)", room, previous["token_hash"])
            generation = (previous["generation"] if previous else 0) + 1
            self.execute("INSERT OR REPLACE INTO devices VALUES (?,?,?,?)", room, pet, hashed, generation)
            self.execute("DELETE FROM transfers WHERE room=? AND pet=?", room, pet)
        return {"ok": True, "generation": generation}, 200, True
    def transfer(self, room, pet, token, target):
        with self.transaction():
            if not self.authorized(room, pet, digest(token)): return "device_revoked", 401
            target_device = self.device(room, target)
            if not target_device: return "not_bound", 409
            code, expires = secrets.token_hex(16).upper(), now() + 600_000
            self.execute("INSERT OR REPLACE INTO transfers VALUES (?,?,?,?,?)", room, target, digest(code), expires, target_device["generation"])
        return {"code": code, "expiresAt": expires}, 200


@dataclass(eq=False)
class Session:
    ws: WebSocket
    room: str
    pet: str
    token_hash: str
    generation: int
    name: str
    count: int = 0
    window: int = 0


store = None
sockets = {}
rate = {}

def limited(key, limit=40):
    window = now() // 60_000
    previous = rate.get(key, (window, 0))
    count = previous[1] + 1 if previous[0] == window else 1
    rate[key] = (window, count)
    if len(rate) > 10000:
        for old in list(rate):
            if rate[old][0] != window: del rate[old]
        if len(rate) > 20000: return True
    return count > limit

def active(session):
    device = store.authorized(session.room, session.pet, session.token_hash)
    return bool(device and device["generation"] == session.generation and sockets.get((session.room, session.pet)) is session)

async def send(session, env):
    try:
        await asyncio.wait_for(session.ws.send_json(env), timeout=5)
        return True
    except (RuntimeError, OSError, asyncio.TimeoutError, WebSocketDisconnect): return False

async def close(session, kind, code):
    if sockets.get((session.room, session.pet)) is session: sockets.pop((session.room, session.pet), None)
    await send(session, {"type": kind})
    try: await asyncio.wait_for(session.ws.close(code=code, reason=kind), timeout=1)
    except (RuntimeError, OSError, asyncio.TimeoutError, WebSocketDisconnect): pass

async def presence(room):
    for pet in PETS:
        current, partner = sockets.get((room, pet)), sockets.get((room, peer(pet)))
        if partner and not active(partner): partner = None
        if current and active(current):
            await send(current, {"type": "presence", "payload": {"partnerOnline": bool(partner), "partnerName": partner.name if partner else None}})

@asynccontextmanager
async def lifespan(app):
    global store
    root = os.environ.get("POCKETBAY_DATA_DIR", str(Path(__file__).parent / ".data"))
    store = Store(str(Path(root) / "petduo.sqlite"))
    yield
    for session in list(sockets.values()): await close(session, "server_restarting", 1012)
    sockets.clear(); store.db.close(); store.lock.close()

app = FastAPI(lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)

@app.middleware("http")
async def no_request_logs(request, call_next):
    # No body, URL, Authorization header, or paper-note logging.
    try: return await call_next(request)
    except sqlite3.Error: return failure("storage_unavailable", 503)

@app.get("/")
@app.get("/health")
async def health():
    store.one("SELECT 1")
    return response({"ok": True, "service": "diandian-youyou-sync", "version": "1.1.0", "protocol": 2, "storage": "sqlite"})

@app.post("/v2/rooms/{room}/{action}")
async def api(room: str, action: str, request: Request):
    if not valid_room(room) or action not in ("bind", "transfer"): return failure("not_found", 404)
    room = room.upper()
    try:
        if int(request.headers.get("content-length", "0")) > 2048: return failure("too_large", 413)
    except ValueError: return failure("bad_request")
    raw = bytearray()
    async for chunk in request.stream():
        raw.extend(chunk)
        if len(raw) > 2048: return failure("too_large", 413)
    if limited(room): return failure("rate_limited", 429)
    try: body = json.loads(raw)
    except (ValueError, UnicodeDecodeError): return failure("bad_request")
    if not isinstance(body, dict) or body.get("pet") not in PETS: return failure("bad_request")
    pet = body["pet"]
    if action == "bind":
        token, code = body.get("deviceToken"), body.get("transferCode")
        if not valid_token(token) or (code is not None and not isinstance(code, str)): return failure("bad_request")
        result, status, changed = store.bind(room, pet, token, code)
        if changed:
            old = sockets.get((room, pet))
            if old: await close(old, "device_revoked", 4001)
            await presence(room)
    else:
        auth = request.headers.get("authorization", "")
        token = auth[7:] if auth.startswith("Bearer ") else ""
        if not valid_token(token) or body.get("targetPet") not in PETS: return failure("device_revoked", 401)
        result, status = store.transfer(room, pet, token, body["targetPet"])
    return response(result, status) if isinstance(result, dict) else failure(result, status)

@app.websocket("/v2/rooms/{room}/socket")
async def websocket(room: str, ws: WebSocket):
    pet = ws.query_params.get("pet")
    auth = ws.headers.get("authorization", "")
    token = auth[7:] if auth.startswith("Bearer ") else ""
    if not valid_room(room) or pet not in PETS or not valid_token(token):
        await ws.close(code=1008); return
    room = room.upper()
    if limited(room): await ws.close(code=1008); return
    hashed = digest(token)
    device = store.authorized(room, pet, hashed)
    if not device: await ws.close(code=1008); return
    await ws.accept()
    # Handshake is an await point: recheck authority afterwards.
    device = store.authorized(room, pet, hashed)
    if not device: await ws.close(code=4001, reason="device_revoked"); return
    session = Session(ws, room, pet, hashed, device["generation"], (ws.query_params.get("name") or pet)[:40], window=now())
    old = sockets.get((room, pet))
    sockets[(room, pet)] = session
    if old: await close(old, "session_replaced", 4002)
    if not active(session): await close(session, "device_revoked", 4001); return
    partner = sockets.get((room, peer(pet)))
    visit = store.one("SELECT value FROM visits WHERE room=?", room)
    notes = [json.loads(row["value"]) for row in store.execute("SELECT value FROM notes WHERE room=? AND target=? ORDER BY created", room, pet)]
    await send(session, {"type": "room_state", "payload": {"partnerOnline": bool(partner and active(partner)), "partnerName": partner.name if partner else None, "pendingNotes": notes, **(json.loads(visit["value"]) if visit else {})}})
    await presence(room)
    try:
        while True:
            event = await ws.receive()
            if event['type'] == 'websocket.disconnect': break
            message = event.get('text')
            if not isinstance(message, str): await ws.close(code=1003); break
            if not active(session): await close(session, "device_revoked", 4001); break
            if len(message.encode()) > 4096: await ws.close(code=1009); break
            if now() - session.window >= 10000: session.count = 0; session.window = now()
            session.count += 1
            if session.count > 40: await ws.close(code=1008); break
            try: env = json.loads(message)
            except ValueError: continue
            if not isinstance(env, dict): continue
            kind = env.get("type")
            payload = env.get("payload") if isinstance(env.get("payload"), dict) else {}
            if kind == "hello": await presence(room); continue
            if kind == "note_ack" and isinstance(payload.get("noteId"), str):
                store.execute("DELETE FROM notes WHERE room=? AND id=? AND target=?", room, payload["noteId"], pet); continue
            if kind not in ("poke", "feed", "ball", "nuzzle", "note_send", "note_react", "visit_start", "visit_return"): continue
            clean = {key: payload[key][:1000 if key == "text" else 80] for key in ("text", "tag", "reaction", "noteId") if isinstance(payload.get(key), str)}
            target = peer(pet)
            if kind == "visit_start": store.execute("INSERT OR REPLACE INTO visits VALUES (?,?)", room, json.dumps({"visitorPet": pet, "hostPet": target}))
            if kind == "visit_return": store.execute("DELETE FROM visits WHERE room=?", room)
            if kind == "note_send" and clean.get("text"):
                clean["noteId"] = clean.get("noteId") or secrets.token_hex(16)
                note = {"id": clean["noteId"], "fromPet": pet, "fromName": session.name, "text": clean["text"], "tag": clean.get("tag", "💕"), "timestamp": time.time()}
                with store.transaction():
                    store.execute("INSERT OR IGNORE INTO notes VALUES (?,?,?,?,?)", room, clean["noteId"], target, json.dumps(note), now())
                    store.execute("DELETE FROM notes WHERE room=? AND target=? AND id NOT IN (SELECT id FROM notes WHERE room=? AND target=? ORDER BY created DESC LIMIT 10)", room, target, room, target)
            partner = sockets.get((room, target))
            if partner and active(partner): await send(partner, {"type": kind, "pet": pet, "senderName": session.name, "payload": clean, "timestamp": time.time()})
    except (WebSocketDisconnect, RuntimeError, OSError): pass
    finally:
        if sockets.get((room, pet)) is session: sockets.pop((room, pet), None)
        await presence(room)

@app.api_route("/room/{legacy:path}", methods=["GET", "POST"])
async def legacy(legacy): return failure("upgrade_required", 426)
