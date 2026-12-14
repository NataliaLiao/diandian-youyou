import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, rm } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { randomBytes } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { build } from 'esbuild';
import { Miniflare } from 'miniflare';

let mf, script, dir;
const room = () => randomBytes(16).toString('hex');
const token = () => randomBytes(32).toString('hex');
const create = () => new Miniflare({ modules: true, script, compatibilityDate: '2024-11-01', durableObjects: { PAIR_ROOM: { className: 'PairRoom', useSQLite: true }, PAIRING_HUB: {className:'PairingHub',useSQLite:true} }, durableObjectsPersist: dir });
const request = async (r, action, body, auth) => { const response=await mf.dispatchFetch(`https://sync.test/v2/rooms/${r}/${action}`, {method: 'POST', headers: { 'content-type': 'application/json', ...(auth ? {Authorization: `Bearer ${auth}`} : {}) }, body: JSON.stringify(body)}); const data=await response.json(); return {status:response.status,json:async()=>data}; };
const bind = (r, pet, deviceToken, transferCode) => request(r, 'bind', {pet, deviceToken, transferCode});
const transfer = async (r, pet, auth, targetPet=pet) => {const response=await request(r,'transfer',{pet,targetPet},auth);assert.equal(response.status,200);return (await response.json()).code;};
const connect = async (r, pet, auth) => {
  const response=await mf.dispatchFetch(`https://sync.test/v2/rooms/${r}/socket?pet=${pet}&name=Tester`, {headers:{Upgrade:'websocket',Authorization:`Bearer ${auth}`}});
  assert.equal(response.status,101);
  const ws=response.webSocket;ws.accept();return ws;
};
const message = (ws,type) => new Promise((resolve,reject) => {const timer=setTimeout(()=>reject(new Error(`No ${type}`)),3000); const fn=e=>{const data=JSON.parse(e.data);if(data.type===type){clearTimeout(timer);ws.removeEventListener('message',fn);resolve(data);}};ws.addEventListener('message',fn);});

before(async()=>{dir=await mkdtemp(path.join(os.tmpdir(),'petduo-worker-'));script=(await build({entryPoints:['src/index.ts'],bundle:true,format:'esm',write:false,target:'es2022'})).outputFiles[0].text;mf=create();await mf.ready;});
after(async()=>{await mf?.dispose();await rm(dir,{recursive:true,force:true});});

test('unauthenticated, legacy and short rooms fail closed',async()=>{
 assert.equal((await mf.dispatchFetch('https://sync.test/room/123456?pet=siamese',{headers:{Upgrade:'websocket'}})).status,426);
 assert.equal((await mf.dispatchFetch('https://sync.test/v2/rooms/123456/socket')).status,404);
 assert.equal((await mf.dispatchFetch(`https://sync.test/v2/rooms/${room()}/socket?pet=siamese`,{headers:{Upgrade:'websocket'}})).status,401);
});
test('new device cannot steal bound role; valid one-time code revokes old credential permanently',async()=>{
 const r=room(), old=token(), fresh=token(), attacker=token();
 assert.equal((await bind(r,'siamese',old)).status,200);
 assert.equal((await bind(r,'siamese',fresh)).status,409);
 const oldWS=await connect(r,'siamese',old);
 const revoked=message(oldWS,'device_revoked');
 const code=await transfer(r,'siamese',old);
 assert.equal((await bind(r,'siamese',fresh,code)).status,200);
 await revoked;
 assert.equal((await bind(r,'siamese',old)).status,401);
 assert.equal((await bind(r,'siamese',old,code)).status,401);
 assert.equal((await bind(r,'siamese',attacker,code)).status,403);
 assert.equal((await request(r,'transfer',{pet:'siamese',targetPet:'siamese'},old)).status,401);
 assert.equal((await bind(r,'siamese',fresh,code)).status,200); // lost response is idempotent
 const ws=await connect(r,'siamese',fresh);ws.close();
});
test('partner can authorize recovery, invalid code cannot; concurrent takeover has a single winner',async()=>{
 const r=room(), a=token(), b=token();
 await bind(r,'siamese',a);await bind(r,'westie',b);
 assert.equal((await bind(r,'siamese',token(),'INVALID')).status,403);
 const code=await transfer(r,'westie',b,'siamese');
 const responses=await Promise.all([bind(r,'siamese',token(),code),bind(r,'siamese',token(),code)]);
 assert.deepEqual(responses.map(r=>r.status).sort(),[200,403]);
 assert.equal((await bind(r,'westie',b)).status,200);
});
test('identity is server-owned and pending notes survive until recipient acknowledgment',async()=>{
 const r=room(), a=token(), b=token();await bind(r,'siamese',a);await bind(r,'westie',b);
 const wsA=await connect(r,'siamese',a), wsB=await connect(r,'westie',b);
 const delivery=message(wsB,'note_send');
 wsA.send(JSON.stringify({type:'note_send',pet:'westie',senderName:'FORGED',payload:{text:'hello',noteId:'note-one'}}));
 const env=await delivery;assert.equal(env.pet,'siamese');assert.equal(env.senderName,'Tester');
 wsB.close();
 const response=await mf.dispatchFetch(`https://sync.test/v2/rooms/${r}/socket?pet=westie`,{headers:{Upgrade:'websocket',Authorization:`Bearer ${b}`}});
 const next=response.webSocket;const state=message(next,'room_state');next.accept();
 const data=await state;assert.equal(data.payload.pendingNotes[0].id,'note-one');
 next.send(JSON.stringify({type:'note_ack',payload:{noteId:'note-one'}}));
 await new Promise(r=>setTimeout(r,80));wsA.close();next.close();
});
test('revocation and active credential survive runtime restart (offline old device cannot reclaim)',async()=>{
 const r=room(), old=token(), fresh=token();await bind(r,'siamese',old);
 const code=await transfer(r,'siamese',old);await bind(r,'siamese',fresh,code);
 await mf.dispose();mf=create();await mf.ready;
 assert.equal((await bind(r,'siamese',old)).status,401);
 assert.equal((await bind(r,'siamese',fresh)).status,200);
});

test('expired code and replaced code are rejected without disturbing the active device',async()=>{
 const r=room(), active=token();await bind(r,'siamese',active);
 const stale=await transfer(r,'siamese',active);
 const current=await transfer(r,'siamese',active);
 assert.equal((await bind(r,'siamese',token(),stale)).status,403);
 // Manipulate only the isolated local test database, never production storage.
 const result=spawnSync('python3',['-c',`import pathlib,sqlite3,sys
for path in pathlib.Path(sys.argv[1]).rglob('*.sqlite'):
 db=sqlite3.connect(path)
 try:
  db.execute('UPDATE transfers SET expires=0'); db.commit()
 except sqlite3.OperationalError: pass
 finally: db.close()
`,dir],{encoding:'utf8'});
 assert.equal(result.status,0,result.stderr);
 assert.equal((await bind(r,'siamese',token(),current)).status,403);
 assert.equal((await bind(r,'siamese',active)).status,200);
});

test('authentication bursts are rate-limited',async()=>{
 const r=room();
 let last;
 for(let i=0;i<41;i++) last=await bind(r,'siamese',token());
 assert.equal(last.status,429);
});
