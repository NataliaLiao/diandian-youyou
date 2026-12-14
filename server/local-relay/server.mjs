#!/usr/bin/env node
/**
 * Zero-dependency 1v1 WebSocket Sync Relay for PetDuo (Node 18+).
 * Matches the exact /room/:code?pet=siamese|westie&name=... protocol of SyncClient.swift.
 *
 * Usage:
 *   PORT=8787 node server/local-relay/server.mjs
 */
import http from "node:http";
import crypto from "node:crypto";

const PORT = Number(process.env.PORT || 8787);
const HOST = process.env.HOST || "0.0.0.0";
const WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";

/** @type {Map<string, { sockets: Map<string, { socket: import('node:net').Socket, name: string }>, pendingNotes: Map<string, any[]>, visitState: { visitorPet: string, hostPet: string } | null }>} */
const rooms = new Map();

function getRoom(code) {
  let room = rooms.get(code);
  if (!room) {
    room = { sockets: new Map(), pendingNotes: new Map(), visitState: null };
    rooms.set(code, room);
  }
  return room;
}

function partnerOf(pet) {
  return pet === "siamese" ? "westie" : "siamese";
}

function defaultName(pet) {
  return pet === "siamese" ? "小满" : "阿屿";
}

function sendFrame(socket, text) {
  if (socket.destroyed || !socket.writable) return;
  const payload = Buffer.from(text, "utf8");
  const len = payload.length;
  let header;
  if (len < 126) {
    header = Buffer.alloc(2);
    header[0] = 0x81;
    header[1] = len;
  } else if (len < 65536) {
    header = Buffer.alloc(4);
    header[0] = 0x81;
    header[1] = 126;
    header.writeUInt16BE(len, 2);
  } else {
    header = Buffer.alloc(10);
    header[0] = 0x81;
    header[1] = 127;
    header.writeBigUInt64BE(BigInt(len), 2);
  }
  socket.write(Buffer.concat([header, payload]));
}

function sendPong(socket, data) {
  if (socket.destroyed || !socket.writable) return;
  const payload = data || Buffer.alloc(0);
  const header = Buffer.from([0x8a, payload.length]);
  socket.write(Buffer.concat([header, payload]));
}

function sendRoomState(room, pet, socket) {
  const partner = partnerOf(pet);
  const partnerEntry = room.sockets.get(partner);
  const pending = room.pendingNotes.get(pet) || [];
  const env = {
    type: "room_state",
    timestamp: Date.now() / 1000,
    payload: {
      partnerOnline: Boolean(partnerEntry),
      partnerName: partnerEntry?.name,
      visitorPet: room.visitState?.visitorPet,
      hostPet: room.visitState?.hostPet,
      pendingNotes: pending.length > 0 ? pending : undefined,
    },
  };
  sendFrame(socket, JSON.stringify(env));
  if (pending.length > 0) {
    room.pendingNotes.delete(pet);
  }
}

function broadcastPresence(room) {
  for (const pet of ["siamese", "westie"]) {
    const entry = room.sockets.get(pet);
    if (!entry) continue;
    const partner = partnerOf(pet);
    const partnerEntry = room.sockets.get(partner);
    const env = {
      type: "presence",
      timestamp: Date.now() / 1000,
      payload: {
        partnerOnline: Boolean(partnerEntry),
        partnerName: partnerEntry?.name,
      },
    };
    sendFrame(entry.socket, JSON.stringify(env));
  }
}

function handleTextMessage(room, senderPet, fallbackName, rawText) {
  let env;
  try {
    env = JSON.parse(rawText);
  } catch {
    return;
  }

  const senderName = (env.senderName || "").trim() || fallbackName;
  if (env.type === "hello") {
    const entry = room.sockets.get(senderPet);
    if (entry && senderName) {
      entry.name = senderName;
    }
    broadcastPresence(room);
    return;
  }

  const targetPet = partnerOf(senderPet);
  if (env.type === "visit_start") {
    room.visitState = { visitorPet: senderPet, hostPet: targetPet };
  } else if (env.type === "visit_return") {
    room.visitState = null;
  }

  const targetEntry = room.sockets.get(targetPet);
  if (targetEntry && !targetEntry.socket.destroyed) {
    sendFrame(targetEntry.socket, rawText);
    return;
  }

  if (env.type === "note_send" && env.payload?.text) {
    const list = room.pendingNotes.get(targetPet) || [];
    list.push({
      id: env.payload.noteId || crypto.randomUUID(),
      fromPet: senderPet,
      fromName: senderName,
      text: env.payload.text,
      tag: env.payload.tag || "💕",
      timestamp: env.timestamp || Date.now() / 1000,
    });
    room.pendingNotes.set(targetPet, list.slice(-10));
  }
}

const server = http.createServer((req, res) => {
  res.writeHead(200, { "content-type": "application/json; charset=utf-8" });
  res.end(JSON.stringify({ ok: true, service: "pet-duo-local-relay", rooms: rooms.size }));
});

server.on("upgrade", (req, socket) => {
  const url = new URL(req.url || "/", `http://${req.headers.host || "localhost"}`);
  const match = url.pathname.match(/^\/room\/([A-Za-z0-9_-]{4,32})$/);
  const pet = url.searchParams.get("pet");
  const wsKey = req.headers["sec-websocket-key"];

  if (!match || (pet !== "siamese" && pet !== "westie") || !wsKey) {
    socket.write("HTTP/1.1 400 Bad Request\r\n\r\n");
    socket.destroy();
    return;
  }

  const roomCode = match[1].toUpperCase();
  const name = (url.searchParams.get("name") || "").trim() || defaultName(pet);

  const accept = crypto
    .createHash("sha1")
    .update(wsKey + WS_GUID)
    .digest("base64");

  socket.write(
    [
      "HTTP/1.1 101 Switching Protocols",
      "Upgrade: websocket",
      "Connection: Upgrade",
      `Sec-WebSocket-Accept: ${accept}`,
      "\r\n",
    ].join("\r\n")
  );

  const room = getRoom(roomCode);
  const prev = room.sockets.get(pet);
  if (prev && prev.socket !== socket) {
    prev.socket.destroy();
  }
  room.sockets.set(pet, { socket, name });
  console.log(`[Room ${roomCode}] ${pet} (${name}) connected`);

  sendRoomState(room, pet, socket);
  broadcastPresence(room);

  let buffer = Buffer.alloc(0);
  socket.on("data", (chunk) => {
    buffer = Buffer.concat([buffer, chunk]);
    while (buffer.length >= 2) {
      const b0 = buffer[0];
      const b1 = buffer[1];
      const opcode = b0 & 0x0f;
      const masked = (b1 & 0x80) !== 0;
      let payloadLen = b1 & 0x7f;
      let offset = 2;

      if (payloadLen === 126) {
        if (buffer.length < 4) return;
        payloadLen = buffer.readUInt16BE(2);
        offset = 4;
      } else if (payloadLen === 127) {
        if (buffer.length < 10) return;
        payloadLen = Number(buffer.readBigUInt64BE(2));
        offset = 10;
      }

      const maskSize = masked ? 4 : 0;
      if (buffer.length < offset + maskSize + payloadLen) return;

      const maskKey = masked ? buffer.subarray(offset, offset + 4) : null;
      offset += maskSize;
      const payload = Buffer.from(buffer.subarray(offset, offset + payloadLen));
      buffer = buffer.subarray(offset + payloadLen);

      if (maskKey) {
        for (let i = 0; i < payload.length; i++) {
          payload[i] ^= maskKey[i % 4];
        }
      }

      if (opcode === 0x8) {
        socket.end();
        return;
      } else if (opcode === 0x9) {
        sendPong(socket, payload);
      } else if (opcode === 0x1) {
        handleTextMessage(room, pet, name, payload.toString("utf8"));
      }
    }
  });

  const cleanup = () => {
    if (room.sockets.get(pet)?.socket === socket) {
      room.sockets.delete(pet);
      console.log(`[Room ${roomCode}] ${pet} (${name}) disconnected`);
      broadcastPresence(room);
      if (room.sockets.size === 0 && room.pendingNotes.size === 0 && !room.visitState) {
        rooms.delete(roomCode);
      }
    }
  };

  socket.on("close", cleanup);
  socket.on("error", cleanup);
});

server.listen(PORT, HOST, () => {
  console.log(`🐾 PetDuo Local Sync Relay listening on ws://${HOST}:${PORT}/room/<ROOM_CODE>`);
});
