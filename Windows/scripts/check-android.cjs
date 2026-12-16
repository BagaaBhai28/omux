// Run against an isolated Android emulator with the companion instrumentation APK installed.
const {phoneHost} = require('../src/phone-host.cjs');
const fs = require('node:fs');
const os = require('node:os');
const {EventEmitter} = require('node:events');
const {execFile} = require('node:child_process');
const run = require('node:util').promisify(execFile);
const assert = require('node:assert/strict');
const delay = require('node:timers/promises').setTimeout;
async function verify(){
  const userData=fs.realpathSync(fs.mkdtempSync(os.tmpdir()+'/omux-e2e-'));
  const server=require('node:http').createServer((req,res)=>res.end('Windows preview OK'));
  await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
  const writes=[], ports=[];
  async function route(port){
    await run('adb',['reverse','tcp:'+port,'tcp:'+port]);
    ports.push(port);
    return true;
  }
  const host=phoneHost({userData,folder:()=>userData,terminals:{instance:()=>userData,running:id=>id==='demo',write:(_,value)=>writes.push(value)},
    dialog:{showMessageBox:async()=>({response:1})}}, {app:{},powerMonitor:new EventEmitter()},
    {node:process.execPath,loopback:true,route});
  try {
    await host.action('start',{address:'127.0.0.1',mode:'control'});
    await host.action('frames',[{id:'demo',workspaceID:'demo',workspaceName:'Demo',isRunning:true,
      lines:['Windows terminal'],scrollback:[],profile:'powershell'}]);
    let link;
    for(let i=0;i<60&&!link;i++){await delay(50);link=(await host.action('state')).link;}
    assert.ok(link);
    await route(new URL(link).searchParams.get('port'));
    const grant=(async()=>{
      for(let i=0;i<300;i++){
        if((await host.action('state')).paired) {
          await host.action('share',server.address().port);
          return;
        }
        await delay(50);
      }
    })();
    const encoded=link;
    const {stdout}=await run('adb',['shell',"am instrument -w -e windowsPairing '"+encoded+"' in.co.omnix.workspace.preview.test/androidx.test.runner.AndroidJUnitRunner"],{timeout:40000});
    console.log(stdout.replaceAll(encoded,'[invitation]'));
    await grant;
    assert.match(stdout,/OK \(/);
    assert.equal(writes[0],'demo');
    assert.equal(writes[1],require('../src/phone-files.cjs').quote(require('node:path').join(userData,'photo.jpg'),'powershell'));
    assert.deepEqual(fs.readFileSync(userData+'/photo.jpg'),Buffer.from([1,2,3]));
  }finally{
    host.stop();
    server.close();
    for(const port of ports) {
      try { await run('adb',['reverse','--remove','tcp:'+port]); }
      catch(e){ if (!e.stderr.includes('not found')) throw e; }
    }
    fs.rmSync(userData,{recursive:true,force:true});
  }
}
verify().catch(error=>{console.error(error.message.split('omux-remote:')[0]);process.exitCode=1;});
