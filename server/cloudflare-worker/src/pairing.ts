import type { Env } from './index';
type Pet = 'siamese' | 'westie';
type Ticket = { id: string; code: string; room: string; issuer: Pet; target: Pet; mode: string; issuer_hash: string; issuer_generation: number; target_generation: number; expires: number; candidate_hash: string | null; device_name: string | null; status: string };
const json = (body: unknown, status = 200) => Response.json(body, {status, headers: {'Cache-Control':'no-store'}});
const error = (code: string, status=400) => json({error:code},status);
const hash = async (value: string) => [...new Uint8Array(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(value)))].map(x=>x.toString(16).padStart(2,'0')).join('');
const pet = (v: unknown): v is Pet => v==='siamese'||v==='westie';
const token = (v: unknown): v is string => typeof v==='string' && /^[a-f0-9]{64}$/i.test(v);

// A small, bounded invitation directory only. Long-lived rooms and sockets stay sharded by room.
// Four digits are a discovery code, never permission to join: the issuer must approve the candidate.
export class PairingHub {
  constructor(private state: DurableObjectState, private env: Env) {
    state.storage.sql.exec(`CREATE TABLE IF NOT EXISTS tickets(id TEXT PRIMARY KEY,code TEXT UNIQUE,room TEXT,issuer TEXT,target TEXT,mode TEXT,issuer_hash TEXT,issuer_generation INTEGER,target_generation INTEGER,expires INTEGER,candidate_hash TEXT,device_name TEXT,status TEXT)`);
    state.storage.sql.exec(`CREATE TABLE IF NOT EXISTS attempts(key TEXT PRIMARY KEY, window INTEGER, count INTEGER)`);
  }
  private ticket(id: unknown): Ticket | undefined {
    if (typeof id!=='string') return;
    return this.state.storage.sql.exec<Ticket>('SELECT * FROM tickets WHERE id=?',id).toArray()[0];
  }
  private limit(key: string, max: number, period=600_000): boolean {
    const window=Math.floor(Date.now()/period);
    const row=this.state.storage.sql.exec<{window:number;count:number}>('SELECT * FROM attempts WHERE key=?',key).toArray()[0];
    const count=row?.window===window?row.count+1:1;
    this.state.storage.sql.exec('INSERT OR REPLACE INTO attempts VALUES (?,?,?)',key,window,count);
    return count>max;
  }
  private async room(room: string, action: string, body: unknown): Promise<Response> {
    const stub=this.env.PAIR_ROOM.get(this.env.PAIR_ROOM.idFromName(room));
    return stub.fetch(new Request('https://internal/_pairing/'+action,{method:'POST',body:JSON.stringify(body)}));
  }
  async fetch(request: Request): Promise<Response> {
    if(request.method!=='POST') return error('method_not_allowed',405);
    const raw=await request.text();if(raw.length>2048)return error('too_large',413);
    let body: any;try{body=JSON.parse(raw);}catch{return error('bad_request');}
    if(!body||typeof body!=='object')return error('bad_request');
    const action=new URL(request.url).pathname.split('/').pop();
    const secret=request.headers.get('Authorization')?.replace(/^Bearer /,'')||'';
    if(!token(secret))return error('unauthorized',401);
    const who=await hash(secret);
    const ip=await hash(request.headers.get('CF-Connecting-IP')||'local');
    // No request logging. Old attempts and completed/expired invitations are bounded and pruned.
    this.state.storage.sql.exec('DELETE FROM tickets WHERE expires<?',Date.now());
    this.state.storage.sql.exec('DELETE FROM attempts WHERE window<?',Math.floor(Date.now()/600_000)-2);
    if(this.limit('requests:'+ip,1500))return error('rate_limited',429);
    if(action==='create'){
      if(this.limit('create:'+ip,10)||this.limit('create-all',100))return error('rate_limited',429);
      if(typeof body.room!=='string'||!/^[a-f0-9]{32}$/i.test(body.room)||!pet(body.pet)||!pet(body.targetPet)||!['join','transfer'].includes(body.mode))return error('bad_request');
      const room=body.room.toUpperCase();
      const authority=await this.room(room,'authorize',{issuer:body.pet,target:body.targetPet,mode:body.mode,issuerHash:who});
      if(authority.status!==200)return authority;
      const permission=await authority.json() as {issuerGeneration:number;targetGeneration:number};
      const id=crypto.randomUUID().replaceAll('-','');const expires=Date.now()+600_000;
      // Old code for this target is invalidated; each active code is unique in this service.
      if(this.state.storage.sql.exec("SELECT 1 FROM tickets WHERE room=? AND target=? AND status='approving'",room,body.targetPet).toArray().length)return error('busy',409);
      this.state.storage.sql.exec('DELETE FROM tickets WHERE room=? AND target=?',room,body.targetPet);
      let code='';
      for(let i=0;i<100;i++){
        const n=crypto.getRandomValues(new Uint32Array(1))[0];
        if(n>=4294960000)continue; // rejection sampling, no modulo bias
        const value=String(n%10000).padStart(4,'0');
        if(!this.state.storage.sql.exec('SELECT 1 FROM tickets WHERE code=?',value).toArray().length){code=value;break;}
      }
      if(!code)return error('busy',503);
      this.state.storage.sql.exec('INSERT INTO tickets VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)',id,code,room,body.pet,body.targetPet,body.mode,who,permission.issuerGeneration,permission.targetGeneration,expires,null,null,'waiting');
      return json({id,code,expiresAt:expires,status:'waiting'});
    }
    if(action==='claim'){
      if(typeof body.code!=='string'||!/^\d{4}$/.test(body.code))return error('invalid_code');
      const ticket=this.state.storage.sql.exec<Ticket>('SELECT * FROM tickets WHERE code=?',body.code).toArray()[0];
      if(ticket?.candidate_hash===who)return json({id:ticket.id,status:ticket.status}); // safe retry
      if(this.limit('guess:'+ip,5)||this.limit('guess-all',100))return error('rate_limited',429);
      if(!ticket||ticket.status!=='waiting'||ticket.issuer_hash===who)return error('invalid_code');
      this.state.storage.sql.exec('UPDATE tickets SET candidate_hash=?,device_name=?,status=? WHERE id=?',who,typeof body.deviceName==='string'?body.deviceName.slice(0,40):'新电脑','pending',ticket.id);
      return json({id:ticket.id,status:'pending'}); // DO NOT return room or device authority yet
    }
    const ticket=this.ticket(body.id);
    if(!ticket)return error('expired_code',410);
    if(ticket.status==='approving' && (ticket.issuer_hash===who||ticket.candidate_hash===who)) {
      // Recover a commit whose response was lost, including a self-transfer that revoked the issuer.
      const response=await this.room(ticket.room,'receipt',{id:ticket.id,candidateHash:ticket.candidate_hash});
      const receipt=await response.json() as {committed:boolean};
      if(receipt.committed){
        ticket.status='approved';
        this.state.storage.sql.exec("UPDATE tickets SET status='approved' WHERE id=?",ticket.id);
      }
    }
    if(action==='result'){
      if(ticket.candidate_hash!==who)return error('unauthorized',401);
      if(ticket.status==='approved')return json({status:'approved',room:ticket.room,pet:ticket.target,mode:ticket.mode});
      return json({status:ticket.status});
    }
    if(action==='cancel' && ticket.candidate_hash===who) {
      if(ticket.status==='approving')return error('busy',409);
      if(ticket.status==='approved')return json({status:'approved'});
      this.state.storage.sql.exec('DELETE FROM tickets WHERE id=?',ticket.id);
      return json({ok:true});
    }
    if(ticket.issuer_hash!==who)return error('unauthorized',401);
    if(ticket.status==='approved')return json({status:'approved'});
    // Poll and approval both require the original issuer still be an authorized device.
    const auth=await this.room(ticket.room,'check',{issuer:ticket.issuer,issuerHash:who,issuerGeneration:ticket.issuer_generation});
    if(auth.status!==200)return auth;
    // External await: reload before acting; a newer create/cancel/claim may have changed state.
    const live=this.ticket(ticket.id);if(!live)return error('expired_code',410);
    if(action==='status')return json({status:live.status,deviceName:live.device_name,pet:live.target,mode:live.mode});
    if(action==='cancel'){
      if(live.status==='approving')return error('busy',409);
      this.state.storage.sql.exec('DELETE FROM tickets WHERE id=?',live.id);return json({ok:true});
    }
    if(action==='approve'){
      if(live.status==='approved')return json({status:'approved'});
      if(!['pending','approving'].includes(live.status)||!live.candidate_hash)return error('no_request',409);
      this.state.storage.sql.exec("UPDATE tickets SET status='approving' WHERE id=?",live.id);
      try {
        const committed=await this.room(live.room,'commit',{id:live.id,issuer:live.issuer,issuerHash:who,issuerGeneration:live.issuer_generation,target:live.target,targetGeneration:live.target_generation,mode:live.mode,candidateHash:live.candidate_hash});
        if(committed.status!==200){this.state.storage.sql.exec("UPDATE tickets SET status='failed' WHERE id=?",live.id);return committed;}
        this.state.storage.sql.exec("UPDATE tickets SET status='approved' WHERE id=?",live.id);
        return json({status:'approved'});
      }catch{
        // Retrying approval is safe: room commits are durable and idempotent by ticket id.
        // Leave the durable intent for status/result to reconcile with the room receipt.
        return error('temporarily_unavailable',503);
      }
    }
    return error('not_found',404);
  }
}
