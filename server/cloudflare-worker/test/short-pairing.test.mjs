import {test,before,after} from 'node:test';
import assert from 'node:assert/strict';
import {randomBytes} from 'node:crypto';
import {build} from 'esbuild';
import {Miniflare} from 'miniflare';
let mf,script;
const token=()=>randomBytes(32).toString('hex');const room=()=>randomBytes(16).toString('hex');
const create=()=>new Miniflare({modules:true,script,compatibilityDate:'2024-11-01',durableObjects:{PAIR_ROOM:{className:'PairRoom',useSQLite:true},PAIRING_HUB:{className:'PairingHub',useSQLite:true}}});
let ipIndex=0;
async function post(path,body,secret,ip='127.0.0.1'){
 const res=await mf.dispatchFetch('https://sync.test'+path,{method:'POST',headers:{'Content-Type':'application/json','CF-Connecting-IP':ip,...(secret?{Authorization:'Bearer '+secret}:{})},body:JSON.stringify(body)});
 return {status:res.status,data:await res.json()};
}
const pairing=(action,body,secret,ip)=>post('/v3/pairing/'+action,body,secret,ip);
async function setup(){const r=room(),a=token(),ip='10.0.0.'+(++ipIndex);await post(`/v2/rooms/${r}/bind`,{pet:'siamese',deviceToken:a});return {r,a,ip};}
async function issue({r,a,ip},target='westie',mode='join'){
 const result=await pairing('create',{room:r,pet:'siamese',targetPet:target,mode},a,ip);assert.equal(result.status,200);assert.match(result.data.code,/^\d{4}$/);return result.data;
}
before(async()=>{script=(await build({entryPoints:['src/index.ts'],bundle:true,format:'esm',write:false,target:'es2022'})).outputFiles[0].text;mf=create();await mf.ready;});
after(async()=>{await mf.dispose();});
test('4-digit join is approval-gated; only candidate receives room after confirmation',async()=>{
 const s=await setup(),b=token(),attack=token(),invite=await issue(s);
 let r=await pairing('claim',{code:invite.code,deviceName:'New Mac'},b,s.ip);assert.equal(r.status,200);assert.equal(r.data.room,undefined);
 assert.equal((await pairing('claim',{code:invite.code},attack,s.ip)).status,400);
 r=await pairing('result',{id:invite.id},b,s.ip);assert.equal(r.data.status,'pending');assert.equal(r.data.room,undefined);
 assert.equal((await pairing('approve',{id:invite.id},attack,s.ip)).status,401);
 r=await pairing('status',{id:invite.id},s.a,s.ip);assert.equal(r.data.deviceName,'New Mac');
 assert.equal((await pairing('approve',{id:invite.id},s.a,s.ip)).status,200);
 r=await pairing('result',{id:invite.id},b,s.ip);assert.equal(r.data.room,s.r.toUpperCase());assert.equal(r.data.pet,'westie');
 assert.equal((await post(`/v2/rooms/${s.r}/bind`,{pet:'westie',deviceToken:b})).status,200);
 assert.equal((await pairing('result',{id:invite.id},attack,s.ip)).status,401);
 assert.equal((await pairing('claim',{code:invite.code},attack,s.ip)).status,400);
});
test('short self-transfer revokes old token; approval and candidate retry remain idempotent',async()=>{
 const s=await setup(),b=token(),invite=await issue(s,'siamese','transfer');
 await pairing('claim',{code:invite.code},b,s.ip);
 assert.equal((await pairing('approve',{id:invite.id},s.a,s.ip)).status,200);
 assert.equal((await pairing('approve',{id:invite.id},s.a,s.ip)).status,200);
 assert.equal((await post(`/v2/rooms/${s.r}/bind`,{pet:'siamese',deviceToken:s.a})).status,401);
 assert.equal((await post(`/v2/rooms/${s.r}/bind`,{pet:'siamese',deviceToken:b})).status,200);
 assert.equal((await pairing('claim',{code:invite.code},b,s.ip)).data.status,'approved');
});
test('revoked issuer cannot approve a pending invitation',async()=>{
 const s=await setup(),invite=await issue(s),candidate=token();await pairing('claim',{code:invite.code},candidate,s.ip);
 const transfer=await post(`/v2/rooms/${s.r}/transfer`,{pet:'siamese',targetPet:'siamese'},s.a);
 await post(`/v2/rooms/${s.r}/bind`,{pet:'siamese',deviceToken:token(),transferCode:transfer.data.code});
 assert.equal((await pairing('approve',{id:invite.id},s.a,s.ip)).status,401);
 assert.notEqual((await pairing('result',{id:invite.id},candidate,s.ip)).data.status,'approved');
});
test('reissue invalidates previous request and internal endpoints are unreachable publicly',async()=>{
 const s=await setup(),first=await issue(s),b=token();await pairing('claim',{code:first.code},b,s.ip);
 const second=await issue(s);assert.notEqual(first.id,second.id);
 assert.equal((await pairing('result',{id:first.id},b,s.ip)).status,410);
 assert.equal((await post('/_pairing/commit',{})).status,404);
});
test('five guess attempts per network; candidates cannot bypass issuer approval',async()=>{
 const s=await setup(),invite=await issue(s),b=token(),ip='192.0.2.55';
 for(let n=0;n<5;n++)assert.equal((await pairing('claim',{code:'xxxx'},b,ip)).status,400);
 // Valid shape but unknown codes consume the network budget, malformed input never reveals state.
 for(let n=0;n<5;n++){let bad=String((Number(invite.code)+n+1)%10000).padStart(4,'0');assert.equal((await pairing('claim',{code:bad},b,ip)).status,400);}
 assert.equal((await pairing('claim',{code:invite.code},b,ip)).status,429);
});

test('cancelled candidate and unknown ticket cannot acquire authority',async()=>{
 const s=await setup(),b=token(),invite=await issue(s);
 await pairing('claim',{code:invite.code},b,s.ip);
 assert.equal((await pairing('cancel',{id:invite.id},b,s.ip)).status,200);
 assert.equal((await pairing('approve',{id:invite.id},s.a,s.ip)).status,410);
 assert.equal((await pairing('result',{id:invite.id},b,s.ip)).status,410);
});

test('pending short code expires and cannot be approved or redeemed',async()=>{
 const {mkdtemp,rm}=await import('node:fs/promises');
 const {tmpdir}=await import('node:os');const {join}=await import('node:path');const {spawnSync}=await import('node:child_process');
 const dir=await mkdtemp(join(tmpdir(),'petduo-code-expiry-'));
 const saved=mf;
 try {
  mf=new Miniflare({modules:true,script,compatibilityDate:'2024-11-01',durableObjects:{PAIR_ROOM:{className:'PairRoom',useSQLite:true},PAIRING_HUB:{className:'PairingHub',useSQLite:true}},durableObjectsPersist:dir});await mf.ready;
  const s=await setup(),b=token(),invite=await issue(s);await pairing('claim',{code:invite.code},b,s.ip);
  const result=spawnSync('python3',['-c',`import pathlib,sqlite3,sys
for p in pathlib.Path(sys.argv[1]).rglob('*.sqlite'):
 db=sqlite3.connect(p)
 try: db.execute('UPDATE tickets SET expires=0');db.commit()
 except sqlite3.OperationalError: pass
 finally: db.close()
`,dir],{encoding:'utf8'});assert.equal(result.status,0,result.stderr);
  assert.equal((await pairing('approve',{id:invite.id},s.a,s.ip)).status,410);
  assert.equal((await pairing('result',{id:invite.id},b,s.ip)).status,410);
 }finally{await mf.dispose();mf=saved;await rm(dir,{recursive:true,force:true});}
});

test('approved short pairing survives directory and room restart without code reuse',async()=>{
 const {mkdtemp,rm}=await import('node:fs/promises');const {tmpdir}=await import('node:os');const {join}=await import('node:path');
 const dir=await mkdtemp(join(tmpdir(),'petduo-code-restart-'));const saved=mf;
 const persistent=()=>new Miniflare({modules:true,script,compatibilityDate:'2024-11-01',durableObjects:{PAIR_ROOM:{className:'PairRoom',useSQLite:true},PAIRING_HUB:{className:'PairingHub',useSQLite:true}},durableObjectsPersist:dir});
 try {
  mf=persistent();await mf.ready;
  const s=await setup(),b=token(),invite=await issue(s,'siamese','transfer');await pairing('claim',{code:invite.code},b,s.ip);
  assert.equal((await pairing('approve',{id:invite.id},s.a,s.ip)).status,200);
  await mf.dispose();mf=persistent();await mf.ready;
  const r=await pairing('result',{id:invite.id},b,s.ip);assert.equal(r.data.status,'approved');assert.equal(r.data.room,s.r.toUpperCase());
  assert.equal((await post(`/v2/rooms/${s.r}/bind`,{pet:'siamese',deviceToken:s.a})).status,401);
  assert.equal((await post(`/v2/rooms/${s.r}/bind`,{pet:'siamese',deviceToken:b})).status,200);
  assert.equal((await pairing('claim',{code:invite.code},token(),s.ip)).status,400);
 }finally{await mf.dispose();mf=saved;await rm(dir,{recursive:true,force:true});}
});
