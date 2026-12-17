const test=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const os=require('node:os');
const path=require('node:path');
const {execFileSync}=require('node:child_process');
const {randomUUID}=require('node:crypto');
const {setTimeout:delay}=require('node:timers/promises');
const {persistentSessions}=require('../src/session-client.cjs');
const {endpoint,proof}=require('../src/session-host.cjs');

async function client(mode,dir,id){
  const windows=process.platform==='win32';
  const profile=windows?'cmd':'bash';
  let output='';
  const host=persistentSessions({isDestroyed:()=>false,send(event,_,data){
    if(event==='terminal:output')output+=data;
  }},{node:process.execPath,userData:dir,safeStorage:{
    isEncryptionAvailable:()=>true, encryptString:s=>Buffer.from(s),decryptString:b=>b.toString()
  }});
  const ids=await host.list();
  const request={id,profile,cols:100,rows:32};
  try{
    if(mode==='first'){
      assert.deepEqual(ids,[]);
      await assert.rejects(host.start({...request,resumeOnly:true},dir),/previous shell is no longer running/);
      assert.deepEqual(await host.list(),[]);
    }else assert.deepEqual(ids,[id]);
    const shell=await host.start({...request,resumeOnly:mode==='second'},dir);
    if(mode==='first'){
      host.write(id,windows?'set OMUX_KEEP=kept\rnode job.cjs\r':'export OMUX_KEEP=kept; echo $$ > shell.pid; node job.cjs\r');
      for(let i=0;i<100&&!fs.existsSync(path.join(dir,'job.pid'));i++)await delay(50);
      assert.ok(fs.existsSync(path.join(dir,'job.pid')),output);
      await host.detach();
    }else{
      assert.ok(shell.resumed);
      assert.match(shell.history,/BACKGROUND_TICK/);
      host.resize(id,110,40);
      host.write(id,'finish\r');
      await delay(400);
      host.write(id,windows?'echo %OMUX_KEEP%\r':'echo $OMUX_KEEP; echo $$ > after.pid\r');
      for(let i=0;i<100&&!output.includes('kept');i++)await delay(50);
      assert.match(output,/kept/);
      assert.ok(output.includes('JOB_'+fs.readFileSync(path.join(dir,'job.pid'),'utf8')));
      if(!windows)assert.equal(fs.readFileSync(path.join(dir,'shell.pid'),'utf8'),fs.readFileSync(path.join(dir,'after.pid'),'utf8'));
      await host.closeAll();
      assert.deepEqual(await host.list(),[]);
      await host.shutdown();
    }
  }catch(e){await host.closeAll().catch(()=>{});throw e;}
}
if(process.argv[2]==='client'){
  client(...process.argv.slice(3)).catch(e=>{console.error(e);process.exit(1);});
}else{
  test('only local endpoints and distinct peer proofs',()=>{
    const key=randomUUID();
    assert.match(endpoint(key,'win32'),/^\\\\\.\\pipe\\omux-/);
    assert.match(endpoint(key,'linux'),/^\/tmp\/omux-/);
    assert.notEqual(proof(key,'host','a'),proof(key,'desktop','a'));
    assert.notEqual(proof(key,'host','a'),proof(key,'host','b'));
  });
  test('interactive job and shell survive full client exit, then stop explicitly',
    {skip:!['linux','win32'].includes(process.platform)},async t=>{
      const dir=fs.mkdtempSync(path.join(os.tmpdir(),'omux-persist-'));
      t.after(()=>fs.rmSync(dir,{recursive:true,force:true}));
      fs.writeFileSync(path.join(dir,'job.cjs'),"require('fs').writeFileSync('job.pid',String(process.pid));setInterval(()=>console.log('BACKGROUND_TICK'),100);process.stdin.on('data',()=>{console.log('JOB_'+process.pid);process.exit()});");
      const id=randomUUID();
      const run=mode=>execFileSync(process.execPath,[__filename,'client',mode,dir,id],{timeout:15000,stdio:'inherit'});
      run('first');
      await delay(650);
      process.kill(Number(fs.readFileSync(path.join(dir,'job.pid'))),0);
      run('second');
    });
}
