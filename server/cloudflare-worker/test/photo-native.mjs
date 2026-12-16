import {build} from 'esbuild';
import {Miniflare} from 'miniflare';
import {spawn} from 'node:child_process';
import path from 'node:path';
const script=(await build({entryPoints:['src/index.ts'],bundle:true,format:'esm',write:false,target:'es2022'})).outputFiles[0].text;
const mf=new Miniflare({host:'127.0.0.1',modules:true,script,compatibilityDate:'2024-11-01',durableObjects:{PAIR_ROOM:{className:'PairRoom',useSQLite:true},PAIRING_HUB:{className:'PairingHub',useSQLite:true}}});
try {
 const url=await mf.ready;
 if(url.hostname!=='127.0.0.1') throw Error('local relay only');
 const child=spawn(path.resolve('../../.build/checks/PhotoTests'),[url.origin],{stdio:'inherit'});
 const timer=setTimeout(()=>child.kill('SIGTERM'),90000);
 const code=await new Promise(resolve=>child.on('exit',resolve));clearTimeout(timer);
 if(code!==0) process.exitCode=1;
}finally{await mf.dispose();}
