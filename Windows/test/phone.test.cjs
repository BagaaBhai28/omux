const {test} = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const tls = require('node:tls');
const {once} = require('node:events');
const {start, cipher, identity, exporter} = require('../src/phone-transport.cjs');
const host = '127.0.0.1';
async function connect(port, key) {
  const s = tls.connect({host, port, ciphers: cipher, maxVersion:'TLSv1.2', minVersion:'TLSv1.2',
    pskCallback: () => ({identity, psk: key}), checkServerIdentity: () => undefined});
  s.on('error', () => {});
  await once(s,'secureConnect');
  return s;
}
async function send(socket, operation, bytes) {
  socket.write(JSON.stringify({id:'1', operation, bytes:bytes?.toString('base64')}) + '\n');
  return JSON.parse((await once(socket, 'data'))[0]);
}
test('pair, verify proof, restrict view-only, revoke', {timeout:8000}, async t => {
  let pin;
  const service = await start(host, async msg => {
    if (msg.type === 'approve') pin = msg.code;
    if (msg.type === 'request') return {sessions:[]};
    return {ok:true,viewOnly:true};
  }, () => {});
  t.after(service.stop);
  const {publicKey, privateKey} = crypto.generateKeyPairSync('ec',{namedCurve:'prime256v1'});
  const invite = await connect(service.port,Buffer.from(service.key,'base64url'));
  const expected = exporter(invite,'pairing-confirmation',4).readUInt32BE() % 1000000;
  const result = await send(invite,'redeem', publicKey.export({type:'spki',format:'der'}).subarray(-65));
  assert.equal(Number(pin),expected);
  const device = await connect(result.pairingPort,Buffer.from(result.pairingKey,'base64'));
  const proof = crypto.sign('sha256',exporter(device,'device-proof',32),privateKey);
  assert.equal((await send(device,'authenticate',proof)).accepted,true);
  assert.deepEqual((await send(device,'list')).sessions,[]);
  assert.ok((await send(device,'input', Buffer.from('x'))).error);
  const closed = once(device,'close');
  service.stop();
  await closed;
});

const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const {account} = require('../src/account.cjs');
const {uploads, quote} = require('../src/phone-files.cjs');

function fixture(t) {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(),'omux-test-')));
  t.after(() => fs.rmSync(dir,{recursive:true,force:true}));
  return dir;
}

test('only a matching browser callback signs in, quit retains the session and logout removes it', async t => {
  const dir = fixture(t);
  let url;
  const storage = { isEncryptionAvailable:()=>true,
    encryptString:s=>Buffer.from(s).reverse(), decryptString:b=>b.reverse().toString() };
  const open = () => account(dir,storage,{openExternal:value=>{url=new URL(value);}},
    {url:'https://example.invalid',publicKey:'test'},async () => ({ok:true,json:async()=>({
      refresh_token:'refresh',access_token:'access',expires_in:3600,user:{id:'test-user'}
    })}));
  const first=open();
  await first.login();
  await first.callback('app.omux.desktop://auth/callback/wrong?code=ignored');
  assert.equal(first.state().name,undefined);
  await first.callback(url.searchParams.get('redirect_to')+'?code=ok');
  await first.finish();
  first.stop();
  const second=open();
  assert.equal(second.state().name,'test-user');
  await second.logout();
  second.stop();
  const third=open();
  assert.equal(third.state().name,undefined);
  third.stop();
});

test('uploads reject Windows device names and traversal, preserve duplicates and restore only permanent receipts',t=>{
  const dir=fixture(t);
  const session={id:'pane',profile:'cmd',directory:dir};
  let input;
  const files=uploads(dir,(_,text)=>{input=text;return true;});
  const start={operation:'attachmentStart',attachmentName:'image 1.png',uploadFolder:'',uploadConflict:'keepBoth',pasteUpload:true};
  const send=req=>files.receive('phone',req,session);
  for(const attachmentName of ['NUL.txt','a:ads','../escape','trailing.'])assert.ok(send({...start,attachmentName}).error);
  assert.ok(send({...start,uploadFolder:'..'}).error);
  function upload(req) {
    assert.deepEqual(send(req),{});
    assert.deepEqual(send({operation:'attachmentChunk',bytes:'YWJj'}),{});
    return send({operation:'attachmentFinish'});
  }
  const one=upload(start);
  assert.equal(input,'"'+one.uploadedPath+'" ');
  assert.equal(fs.readFileSync(one.uploadedPath,'utf8'),'abc');
  assert.equal(upload(start).uploadedName,'image 1 (1).png');
  const temp=upload({...start,uploadFolder:null});
  assert.ok(fs.existsSync(temp.uploadedPath));
  files.stop();
  assert.ok(!fs.existsSync(temp.uploadedPath));
  const restored=uploads(dir,()=>false);
  assert.equal(restored.list().length,2);
  restored.clear();
  assert.ok(fs.existsSync(one.uploadedPath));
  assert.equal(quote("it's.png",'powershell'),"'it''s.png' ");
  assert.equal(quote('%PATH%','cmd'),null);
});

test('receipt preview, rename and trash are scoped to a saved file and survive reopening',async t=>{
  const dir=fixture(t);
  const files=uploads(dir,()=>true);
  const session={id:'id',profile:'cmd',directory:dir};
  const send=req=>files.receive('transfer',req,session);
  function upload(uploadFolder){
    send({operation:'attachmentStart',attachmentName:'file.png',uploadFolder});
    send({operation:'attachmentChunk',bytes:'YWJj'});
    return send({operation:'attachmentFinish'}).uploadedPath;
  }
  const file=upload('');
  assert.equal((await files.preview(file)).bytes.toString(),'abc');
  await assert.rejects(files.preview(path.join(dir,'received.json')));
  for(const name of ['../escape','NUL','received.json'])assert.throws(()=>files.rename(file,name));
  files.rename(file,'new name.png');
  const reopened=uploads(dir,()=>false);
  const renamed=path.join(dir,'new name.png');
  assert.equal(reopened.list()[0].file,renamed);
  await assert.rejects(reopened.remove(renamed,async()=>{throw Error('cancelled');}));
  assert.equal(reopened.list().length,1);
  await reopened.remove(renamed,async f=>fs.renameSync(f,file));
  assert.equal(uploads(dir,()=>false).list().length,0);
  fs.unlinkSync(file);
  upload('');
  fs.renameSync(file,renamed);
  fs.writeFileSync(file,'replacement');
  await assert.rejects(files.remove(file,async()=>assert.fail('must refuse replacement')));
  assert.equal(fs.readFileSync(file,'utf8'),'replacement');
  const temp=upload(null);
  files.rename(temp,'short.png');
  const temporary=files.list()[0].file;
  assert.ok(fs.existsSync(temporary));
  files.stop();
  assert.ok(!fs.existsSync(temporary));
});

test('a receipt stays on disk until the user explicitly approves the trash dialog', async t=>{
  const dir=fixture(t);
  const file=path.join(dir,'image.png');
  fs.writeFileSync(file,'abc');
  fs.writeFileSync(path.join(dir,'received.json'),JSON.stringify([{file,time:Date.now()}]));
  let response=0;
  const {phoneHost}=require('../src/phone-host.cjs');
  const host=phoneHost({userData:dir,dialog:{showMessageBox:async(_,opts)=>{
    assert.equal(opts.detail,file);
    assert.equal(opts.defaultId,0);
    assert.equal(opts.cancelId,0);
    return {response};
  }}},{app:{},powerMonitor:new (require('node:events').EventEmitter)(),
    shell:{trashItem:async f=>fs.renameSync(f,path.join(dir,'trash'))}});
  t.after(()=>host.stop());
  assert.equal(await host.action('delete',file),false);
  assert.ok(fs.existsSync(file));
  response=1;
  assert.equal(await host.action('delete',file),true);
  assert.ok(!fs.existsSync(file));
  assert.equal(uploads(dir,()=>false).list().length,0);
});

test('paired phone opens only the current Codex question during trusted access', {timeout:15000}, async t => {
  const dir=fixture(t), writes=[];
  fs.writeFileSync(path.join(dir,'account.bin'), JSON.stringify({user:'fixture',access:'fixture',expires:Date.now()+3600000}));
  const {phoneHost}=require('../src/phone-host.cjs');
  const desktop=phoneHost({
    userData:dir, folder:()=>dir, terminals:{instance:id=>id==='pane'?id:null,running:id=>id==='pane',write:(_,text)=>writes.push(text)},
    window:{isFocused:()=>true,isDestroyed:()=>false,isMinimized:()=>false,isVisible:()=>true,flashFrame(){}},
    dialog:{showMessageBox:async(_,opts)=>({response:opts.message.startsWith('Does your phone') || opts.detail.includes('Action attachmentStart') ? 1 : 0}),
      showMessageBoxSync:()=>1}
  },{app:{},powerMonitor:new (require('node:events').EventEmitter)(),
    safeStorage:{decryptString:b=>b.toString(),isEncryptionAvailable:()=>true}},
  {node:process.execPath,loopback:true});
  t.after(()=>desktop.stop());
  await desktop.action('start',{address:host,mode:'control'});
  let link;
  for(let i=0;i<200 && !link;i++){
    await new Promise(resolve=>setTimeout(resolve,20));
    link=(await desktop.action('state')).link;
  }
  const url=new URL(link);
  const invite=await connect(Number(url.searchParams.get('port')),Buffer.from(url.hash.slice(1),'base64url'));
  t.after(()=>invite.destroy());
  const {publicKey,privateKey}=crypto.generateKeyPairSync('ec',{namedCurve:'prime256v1'});
  const result=await send(invite,'redeem',publicKey.export({type:'spki',format:'der'}).subarray(-65));
  const device=await connect(result.pairingPort,Buffer.from(result.pairingKey,'base64'));
  t.after(()=>device.destroy());
  await send(device,'authenticate',crypto.sign('sha256',exporter(device,'device-proof',32),privateKey));
  await desktop.action('frames',[{id:'pane',workspaceID:'workspace',isRunning:true,lines:[]}]);
  const status=async value=>{
    await desktop.observeOutput('pane','\x1b]7501;'+value+'\x07');
  };
  await desktop.observeOutput('pane','\x1b]7501;state=working:app=codex\x07');
  await desktop.observeOutput('pane','\x1b]0;[!] Action Required | Codex\x07');
  const attentionID=(await send(device,'list')).sessions[0].attentionID;
  assert.ok(attentionID);
  const input=async (text,trustedSession)=>{
    device.write(JSON.stringify({id:'2',operation:'input',sessionID:'pane',attentionID,trustedSession,
      bytes:Buffer.from(text).toString('base64')})+'\n');
    return JSON.parse((await once(device,'data'))[0]);
  };
  const open='\x1b[1;2D';
  assert.match((await input(open)).error,/approval denied/);
  await desktop.action('trust',15);
  const grant=(await send(device,'list')).trustedSession;
  for(const key of [open,'\x1b[B','\r']) assert.ok((await input(key,grant)).accepted);
  assert.ok((await input('Green',grant.toUpperCase())).accepted);
  const upload=async operation=>{
    device.write(JSON.stringify({id:'3',operation,sessionID:'pane',attachmentName:'a.txt',uploadFolder:''})+'\n');
    return JSON.parse((await once(device,'data'))[0]);
  };
  const staged=()=>fs.readdirSync(dir).filter(name=>name.startsWith('.omux-'));
  assert.equal((await upload('attachmentStart')).error,undefined);
  assert.equal(staged().length,1);
  // No renderer flush or selection release occurs before this request.
  const changed=status('state=blocked:app=codex:kind=permission');
  assert.ok((await input(open,grant)).error);
  await changed;
  assert.equal((await upload('attachmentCancel')).error,undefined);
  assert.equal(staged().length,0);
  assert.ok((await input('\r',grant)).error);
  await status('state=clear');
  assert.ok((await input(open,grant)).error);
  assert.deepEqual(writes,[open,'\x1b[B','\r','Green']);
});
