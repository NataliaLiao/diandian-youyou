#!/usr/bin/env python3
"""Real HTTP/WebSocket and persistent-store checks for the portable sync service."""
import asyncio
import contextlib
import json
import os
from pathlib import Path
import secrets
import socket
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.request
import urllib.error
from websockets.asyncio.client import connect

ROOT = Path(__file__).resolve().parents[1]

class RelayTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='petduo-pocketbay-')
        self.data = Path(self.temp.name)
        with socket.socket() as s:
            s.bind(('127.0.0.1', 0)); self.port = s.getsockname()[1]
        self.base = f'http://127.0.0.1:{self.port}'
        self.room = secrets.token_hex(16)
        self.log = (self.data/'server.log').open('w')
        self.start()
    def start(self):
        self.process = subprocess.Popen([sys.executable, 'main.py'], cwd=ROOT,
            env={**os.environ, 'POCKETBAY_DATA_DIR': str(self.data), 'PORT': str(self.port)}, stdout=self.log, stderr=self.log)
        for _ in range(100):
            try:
                with urllib.request.urlopen(self.base+'/health', timeout=.3) as r:
                    self.assertEqual(json.load(r)['protocol'], 2); return
            except (OSError, ValueError): time.sleep(.05)
        self.fail('Server failed to start: '+(self.data/'server.log').read_text())
    def stop(self):
        self.process.terminate();self.process.wait(timeout=10)
    def tearDown(self):
        self.stop();self.log.close();self.temp.cleanup()
    def api(self, action, body, token=None):
        headers = {'Content-Type': 'application/json'}
        if token: headers['Authorization'] = 'Bearer '+token
        req = urllib.request.Request(f'{self.base}/v2/rooms/{self.room}/{action}', data=json.dumps(body).encode(), headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=5) as r:return r.status,json.load(r)
        except urllib.error.HTTPError as e:
            try:return e.code,json.load(e)
            finally:e.close()
    def bind(self, pet, token, code=None): return self.api('bind', {'pet':pet,'deviceToken':token,'transferCode':code})
    def transfer(self, pet, token, target=None):
        status,data=self.api('transfer',{'pet':pet,'targetPet':target or pet},token)
        self.assertEqual(status,200,data);return data['code']
    async def ws(self, pet, token):
        return await connect(f'ws://127.0.0.1:{self.port}/v2/rooms/{self.room}/socket?pet={pet}&name=Tester',additional_headers={'Authorization':'Bearer '+token})
    async def recv(self, ws, kind):
        async with asyncio.timeout(4):
            while True:
                value=json.loads(await ws.recv())
                if value['type']==kind:return value
    def test_takeover_live_offline_restart_and_single_use(self):
        old,new,partner=[secrets.token_hex(32) for _ in range(3)]
        self.assertEqual(self.bind('siamese',old)[0],200)
        self.bind('westie',partner)
        self.assertEqual(self.bind('siamese',new)[0],409)
        async def exchange():
            ws=await self.ws('siamese',old)
            code=self.transfer('westie',partner,'siamese')
            self.assertEqual((await asyncio.to_thread(self.bind,'siamese',new,code))[0],200)
            await self.recv(ws,'device_revoked');await ws.close()
            self.assertEqual(self.bind('siamese',old)[0],401)
            self.assertEqual(self.bind('siamese',secrets.token_hex(32),code)[0],403)
            self.assertEqual(self.bind('siamese',new,code)[0],200)
        asyncio.run(exchange())
        self.stop();self.start()
        self.assertEqual(self.bind('siamese',old)[0],401)
        self.assertEqual(self.bind('siamese',new)[0],200)
    def test_concurrent_takeover_only_one_wins(self):
        old=secrets.token_hex(32);self.bind('siamese',old);code=self.transfer('siamese',old)
        from concurrent.futures import ThreadPoolExecutor
        with ThreadPoolExecutor() as pool:
            statuses=list(pool.map(lambda _: self.bind('siamese',secrets.token_hex(32),code)[0],range(2)))
        self.assertEqual(sorted(statuses),[200,403])
    def test_expired_code_and_room_isolation(self):
        token=secrets.token_hex(32);self.bind('siamese',token);code=self.transfer('siamese',token)
        with sqlite3.connect(self.data/'petduo.sqlite') as db:db.execute('UPDATE transfers SET expires=0')
        self.assertEqual(self.bind('siamese',secrets.token_hex(32),code)[0],403)
        original=self.room;self.room=secrets.token_hex(16)
        self.assertEqual(self.bind('siamese',token)[0],200)
        self.room=original;self.assertEqual(self.bind('siamese',token)[0],200)
    def test_notes_identity_ack_and_persistence(self):
        a,b=secrets.token_hex(32),secrets.token_hex(32)
        self.bind('siamese',a);self.bind('westie',b)
        async def exchange():
            wa=await self.ws('siamese',a);wb=await self.ws('westie',b)
            await self.recv(wa,'room_state');await self.recv(wb,'room_state')
            await wa.send(json.dumps({'type':'note_send','pet':'westie','senderName':'FORGED','payload':{'text':'hello','noteId':'sample'}}))
            got=await self.recv(wb,'note_send');self.assertEqual(got['pet'],'siamese');self.assertEqual(got['senderName'],'Tester')
            await wa.close();await wb.close()
        asyncio.run(exchange());self.stop();self.start()
        async def restore():
            wb=await self.ws('westie',b);state=await self.recv(wb,'room_state')
            self.assertEqual(state['payload']['pendingNotes'][0]['id'],'sample')
            await wb.send(json.dumps({'type':'note_ack','payload':{'noteId':'sample'}}));await asyncio.sleep(.1);await wb.close()
        asyncio.run(restore())
        with sqlite3.connect(self.data/'petduo.sqlite') as db:self.assertEqual(db.execute('SELECT count(*) FROM notes').fetchone()[0],0)
    def test_size_auth_rate_and_secret_log_hygiene(self):
        token=secrets.token_hex(32)
        self.assertEqual(self.bind('siamese','bad')[0],400)
        self.assertEqual(self.api('bind',{'pet':'siamese','deviceToken':token,'padding':'a'*3000})[0],413)
        for _ in range(40):result=self.bind('siamese',token)
        self.assertEqual(result[0],429)
        log=(self.data/'server.log').read_text();self.assertNotIn(token,log);self.assertNotIn(self.room,log)
    def test_real_swift_client_contract(self):
        exe=ROOT/'.build/checks/SyncIntegration'
        if not exe.exists():self.skipTest('Run scripts/test-sync.sh once to compile native integration executable')
        result=subprocess.run([str(exe),self.base],capture_output=True,text=True,timeout=45)
        self.assertEqual(result.returncode,0,result.stdout+result.stderr)
        self.assertIn('7 real Swift/Worker integration checks passed',result.stdout)
        print(result.stdout)

if __name__=='__main__':unittest.main(verbosity=2)
