const test=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const os=require('node:os');
const path=require('node:path');
const {execFileSync,fork}=require('node:child_process');
const {randomUUID}=require('node:crypto');
const {once}=require('node:events');
const {setTimeout:delay}=require('node:timers/promises');
const {persistentSessions}=require('../src/session-client.cjs');
const {endpoint,nonce,proof}=require('../src/session-host.cjs');

function desktopClient(dir,onOutput=()=>{}){
  return persistentSessions({isDestroyed:()=>false,send(event,id,data){
    if(event==='terminal:output')onOutput(id,data);
  }},{node:process.execPath,userData:dir,safeStorage:{
    isEncryptionAvailable:()=>true, encryptString:s=>Buffer.from(s),decryptString:b=>b.toString()
  }});
}

async function client(mode,dir,id){
  const windows=process.platform==='win32';
  const profile=windows?'cmd':'bash';
  let output='';
  const host=desktopClient(dir,(_,data)=>{output+=data;});
  const ids=await host.list();
  const request={id,profile,cols:100,rows:32};
  try{
    if(mode==='first'||mode==='profile-start')assert.deepEqual(ids,[]);
    else assert.deepEqual(ids,[id]);
    const shell=await host.start(request,dir);
    if(mode==='profile-start')await host.detach();
    else if(mode==='first'){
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

  test('Linux profiles resume only their own sessions and shut down independently',
    {skip:process.platform!=='linux',timeout:30000},async t=>{
      const root=fs.mkdtempSync(path.join(os.tmpdir(),'omux-profiles-'));
      const helpers=[];
      t.after(async()=>{
        try{
          await Promise.all(helpers.map(async ({helper,closed,socket})=>{
            if(helper.exitCode===null&&helper.signalCode===null)helper.kill('SIGKILL');
            await closed;
            fs.rmSync(socket,{force:true});
          }));
        }finally{fs.rmSync(root,{recursive:true,force:true});}
      });

      async function launchProfile(name){
        const dir=path.join(root,name);
        fs.mkdirSync(dir);
        const key=nonce();
        fs.writeFileSync(path.join(dir,'terminal-host-v1.key'),key,{mode:0o600});
        // Own both helper processes so cleanup can reap them even if a client assertion fails.
        const helper=fork(require.resolve('../src/session-host.cjs'),[],{stdio:['ignore','ignore','inherit','ipc']});
        const closed=new Promise(resolve=>helper.once('close',resolve));
        const socket=endpoint(key);
        helpers.push({helper,closed,socket});
        const ready=once(helper,'message',{signal:AbortSignal.timeout(5000)});
        helper.send(key);
        await Promise.race([ready,closed.then(()=>{throw Error('Profile helper exited during startup.');})]);
        const id=randomUUID();
        execFileSync(process.execPath,[__filename,'client','profile-start',dir,id],{timeout:10000,stdio:'inherit'});
        return {dir,id,closed};
      }

      const first=await launchProfile('first');
      const second=await launchProfile('second');
      const firstClient=desktopClient(first.dir);
      let secondOutput='';
      const secondClient=desktopClient(second.dir,(id,data)=>{if(id===second.id)secondOutput+=data;});
      assert.deepEqual(await firstClient.list(),[first.id]);
      assert.deepEqual(await secondClient.list(),[second.id]);

      const reattach=(desktop,{dir,id})=>desktop.start({id,profile:'bash',cols:100,rows:32},dir);
      assert.equal((await reattach(firstClient,first)).resumed,true);
      assert.equal((await reattach(secondClient,second)).resumed,true);
      await firstClient.shutdown();
      await first.closed;

      assert.deepEqual(await secondClient.list(),[second.id]);
      // The prompt echoes the command. Its expanded output proves Bash actually ran it.
      secondClient.write(second.id,"printf 'OMUX_PROFILE_%s\\n' STILL_RUNNING\r");
      for(let i=0;i<100&&!secondOutput.includes('OMUX_PROFILE_STILL_RUNNING');i++)await delay(50);
      assert.match(secondOutput,/OMUX_PROFILE_STILL_RUNNING/);
      await secondClient.shutdown();
      await second.closed;
    });
}
