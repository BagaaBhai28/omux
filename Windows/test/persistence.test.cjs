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
  const request={id,profile,cols:mode==='first'?100:70,rows:32};
  try{
    if(mode==='first'||mode==='profile-start'){
      assert.deepEqual(ids,[]);
      await assert.rejects(host.start({...request,resumeOnly:true},dir),/previous shell is no longer running/);
      assert.deepEqual(await host.list(),[]);
    }else assert.deepEqual(ids,[id]);
    const shell=await host.start({...request,resumeOnly:mode==='second'},dir);
    if(mode==='profile-start')await host.detach();
    else if(mode==='first'){
      host.write(id,windows?'set OMUX_KEEP=kept\rnode job.cjs\r':'export OMUX_KEEP=kept; echo $$ > shell.pid; node job.cjs\r');
      for(let i=0;i<100&&!fs.existsSync(path.join(dir,'job.pid'));i++)await delay(50);
      assert.ok(fs.existsSync(path.join(dir,'job.pid')),output);
      await host.detach();
    }else{
      assert.ok(shell.resumed);
      assert.match(shell.history,/BACKGROUND_TICK/);
      assert.deepEqual(shell.historySizes,[{offset:0,cols:100,rows:32}]);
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
  test('shutdown confirms cleanup even with a trailing resize after failed startup', {timeout:15000},async t=>{
    const dir=fs.mkdtempSync(path.join(os.tmpdir(),'omux-shutdown-'));
    const key=nonce();
    fs.writeFileSync(path.join(dir,'terminal-host-v1.key'),key,{mode:0o600});
    const worker=fork(require.resolve('../src/session-host.cjs'),[],{
      execArgv:[],stdio:['ignore','ignore','inherit','ipc'],windowsHide:true
    });
    const exited=once(worker,'exit');
    let socket;
    t.after(async()=>{
      socket?.destroy();
      if(worker.exitCode===null && worker.signalCode===null)worker.kill();
      await exited;
      fs.rmSync(dir,{recursive:true,force:true});
    });
    const ready=once(worker,'message',{signal:AbortSignal.timeout(5000)});
    worker.send(key);
    assert.equal((await ready)[0],'ready');

    const net=require('node:net');
    const connect=t.mock.method(net,'connect');
    const host=desktopClient(dir);
    assert.deepEqual(await host.list(),[]);
    socket=connect.mock.calls[0].result;
    connect.mock.restore();
    const id=randomUUID();
    if(process.platform==='win32'){
      await host.start({id,profile:'powershell',cols:80,rows:24},dir);
    }
    await assert.rejects(host.start({id:randomUUID(),profile:'invalid',cols:80,rows:24},dir),
      /Invalid terminal session request/);
    // Deliver both frames together while the host is waiting for terminal exits.
    socket.cork();
    const stopped=host.shutdown();
    await Promise.resolve();
    host.resize(id,100,30);
    socket.uncork();
    await stopped;
    assert.deepEqual(await exited,[0,null]);
  });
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

if (process.argv[2] !== 'client') {
  test('50 busy shells share bounded replay across full and partial helpers', () => {
    const {MAX_PANES} = require('../src/workspace.cjs');
    const {trimReplay, REPLAY_UNITS} = require('../src/session-host.cjs');
    let total = 0;
    for (let offset = 0; offset < 50; offset += MAX_PANES) {
      const count = Math.min(MAX_PANES, 50 - offset);
      const {terminalHistory} = require('../src/terminal-replay.js');
      const panes = Array.from({length:count}, (_,i) => {
        const history = terminalHistory(80, 24);
        history.append('x'.repeat(300000) + ':' + (offset+i));
        return {history};
      });
      const group = new Set(panes);
      trimReplay(group);
      const quiet = panes.slice(1).map(p => p.history.snapshot());
      panes[0].history.append('y'.repeat(300000) + ':' + offset);
      trimReplay(group);
      assert.deepEqual(panes.slice(1).map(p => p.history.snapshot()), quiet);
      const limit = Math.min(262144, Math.floor(REPLAY_UNITS / count));
      panes.forEach((pane,i) => {
        assert.equal(pane.history.length, limit);
        assert.ok(pane.history.snapshot().history.endsWith(':' + (offset+i)));
      });
      const units = panes.reduce((sum,p) => sum + p.history.length, 0);
      assert.ok(units <= 2097152);
      total += units;
    }
    assert.ok(total <= Math.ceil(50 / MAX_PANES) * 2097152);
  });
}

// A file written by the foreground job distinguishes input from PTY echo.
async function waitForFile(dir, name, lines = 0) {
  const file = path.join(dir, name);
  for (let i = 0; i < 200; i++) {
    if (fs.existsSync(file)) {
      const value = fs.readFileSync(file, 'utf8');
      if (value && value.split('\n').length > lines) return value;
    }
    await delay(25);
  }
  assert.fail('Timed out waiting for ' + file);
}

async function retainedJob(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'omux-profile-'));
  const id = randomUUID();
  const desktop = () => persistentSessions({isDestroyed:()=>false, send(){}}, {
    userData:dir, node:process.execPath, safeStorage:{
      isEncryptionAvailable:()=>true, encryptString:s=>Buffer.from(s), decryptString:b=>b.toString()
    }
  });
  const request = {id, profile:process.platform === 'win32' ? 'cmd' : 'bash', cols:80, rows:24};
  let owner = desktop();
  async function shutdown() {
    if (!owner) return;
    await owner.shutdown();
    owner = null;
  }
  t.after(async () => {
    try { await shutdown(); }
    finally { fs.rmSync(dir, {recursive:true, force:true}); }
  });
  fs.writeFileSync(path.join(dir, 'reader.cjs'), `
    const fs = require('node:fs');
    require('node:readline').createInterface({input:process.stdin}).on('line', line => {
      fs.appendFileSync('lines', process.pid + ':' + line + '\\n');
    });
    fs.writeFileSync('pid', String(process.pid));
  `);
  await owner.start(request, dir);
  owner.write(id, 'node reader.cjs\r');
  const pid = await waitForFile(dir, 'pid');
  async function transfer(next) {
    await owner.detach();
    owner = next;
    assert.deepEqual(await next.list(), [id]);
    assert.ok((await next.start(request, dir)).resumed);
  }
  await transfer(desktop());
  async function race() {
    await owner.detach();
    const clients = [desktop(), desktop()];
    const results = await Promise.allSettled(clients.map(client => client.start(request, dir)));
    const winner = results.findIndex(result => result.status === 'fulfilled');
    owner = clients[winner] ?? desktop();
    if (winner < 0) await owner.list(); // Retain a cleanup connection on failure.
    assert.notEqual(winner, -1);
    assert.ok(results[winner].value.resumed);
    const other = results[1 - winner];
    assert.equal(other.status, 'rejected');
    assert.match(other.reason.message, /Another desktop controls/);
    return clients[1 - winner];
  }
  return {id, desktop, transfer, race, shutdown, current:()=>owner, pid, dir};
}

if (process.argv[2] !== 'client') {
  test('only one desktop can send input until it detaches', {
    skip:!['linux','win32'].includes(process.platform)
  }, async t => {
    const job = await retainedJob(t);
    const second = await job.race();
    second.write(job.id, 'rejected\r');
    job.current().write(job.id, 'first\r');
    assert.equal(await waitForFile(job.dir, 'lines', 1), job.pid + ':first\n');
    await job.transfer(second);
    second.write(job.id, 'retry\r');
    const expected = job.pid + ':first\n' + job.pid + ':retry\n';
    assert.equal(await waitForFile(job.dir, 'lines', 2), expected);
  });

  test('Linux profiles retain independent jobs across relaunch and shutdown', {
    skip:process.platform !== 'linux'
  }, async t => {
    const a = await retainedJob(t);
    const b = await retainedJob(t);
    await a.transfer(a.desktop());
    await b.transfer(b.desktop());
    assert.deepEqual(await a.current().list(), [a.id]);
    assert.deepEqual(await b.current().list(), [b.id]);
    await a.shutdown();
    assert.deepEqual(await b.current().list(), [b.id]);
    b.current().write(b.id, 'alive\r');
    assert.equal(await waitForFile(b.dir, 'lines'), b.pid + ':alive\n');
  });
  test('the Windows helper exits when the final detached shell ends',
    {skip:process.platform!=='win32',timeout:25000},async t=>{
      const dir=fs.mkdtempSync(path.join(os.tmpdir(),'omux-idle-'));
      const key=nonce();
      fs.writeFileSync(path.join(dir,'terminal-host-v1.key'),key);
      fs.writeFileSync(path.join(dir,'job.cjs'),`
        const fs = require('node:fs');
        fs.writeFileSync('ready', '');
        const poll = setInterval(() => {
          if (!fs.existsSync('finish')) return;
          fs.writeFileSync('completed', '');
          clearInterval(poll);
        }, 30);
        setTimeout(() => process.exit(2), 15000).unref();
      `);
      const worker=fork(path.join(__dirname,'../src/session-host.cjs'),[],{
        execArgv:[],stdio:['ignore','ignore','ignore','ipc'],windowsHide:true
      });
      const exited=once(worker,'exit');
      t.after(async()=>{
        fs.writeFileSync(path.join(dir,'finish'),'');
        if(worker.exitCode===null && worker.signalCode===null)worker.kill();
        await exited;
        fs.rmSync(dir,{recursive:true,force:true});
      });
      const ready=once(worker,'message',{signal:AbortSignal.timeout(5000)});
      worker.send(key);
      const [message]=await ready;
      assert.equal(message,'ready');

      const host=persistentSessions({isDestroyed:()=>false,send(){}},{
        node:process.execPath,userData:dir,safeStorage:{
          isEncryptionAvailable:()=>true,decryptString:data=>data.toString()
        }
      });
      const id=randomUUID();
      await host.start({id,profile:'cmd',cols:80,rows:24},dir);
      host.write(id,`"${process.execPath}" job.cjs & exit\r`);
      for(let attempt=0;attempt<100&&!fs.existsSync(path.join(dir,'ready'));attempt++)await delay(50);
      assert.ok(fs.existsSync(path.join(dir,'ready')),'The terminal job did not start');

      await host.detach();
      assert.equal(worker.exitCode,null,'The helper exited while the retained shell was active');
      const stopped=once(worker,'exit',{signal:AbortSignal.timeout(8000)});
      fs.writeFileSync(path.join(dir,'finish'),'');
      assert.deepEqual(await stopped,[0,null]);
      assert.ok(fs.existsSync(path.join(dir,'completed')),'The detached terminal job did not finish');
    });
}
