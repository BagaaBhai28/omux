const {test} = require('node:test');
const assert = require('node:assert/strict');
const {reviewText} = require('../src/mobile-review.cjs');
const {account} = require('../src/account.cjs');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const { EventEmitter } = require('node:events');
const { phoneHost } = require('../src/phone-host.cjs');

test('mobile review rejects ambiguous bytes, hidden directives and overwrite requests',()=>{
  const input = s => reviewText({operation:'input',bytes:Buffer.from(s).toString('base64')},{id:'abc'});
  for (const value of ['', 'one\ntwo', 'a\u202eb', 'a\x1bb', 'a'.repeat(513), Buffer.from([255])])
    assert.equal(input(value),null);
  assert.equal(reviewText({operation:'attachmentStart',attachmentName:'a',uploadConflict:'replace'},{}),null);
  assert.match(input('pwd\r'),/abc\nFolder .*\nAction input\n"pwd\\r"/);
  assert.match(input('\r'),/\\r/);
});

test('email sign-in never provisions a new account and only accepts a verified session',async t=>{
  const dir=fs.mkdtempSync(path.join(os.tmpdir(),'omux-auth-'));
  const calls=[];
  const auth=account(dir,{isEncryptionAvailable:()=>true,getSelectedStorageBackend:()=> 'gnome_libsecret',
    encryptString:text=>Buffer.from(text)}, {},{url:'https://example.invalid',publicKey:'test'},async (url,opt)=>{
    const body=JSON.parse(opt.body);
    calls.push({url,body});
    assert.equal(opt.redirect,'error');
    return Response.json(body.token==='123456'?{access_token:'access',refresh_token:'refresh',expires_in:3600,
      user:{id:'user',email:body.email}}:{});
  });
  t.after(()=>{auth.stop();fs.rmSync(dir,{recursive:true,force:true});});
  await auth.email('user@example.org');
  assert.deepEqual(calls[0].body,{email:'user@example.org',create_user:false});
  assert.equal(auth.state().name,undefined);
  await assert.rejects(auth.email('user@example.org','000000'));
  assert.equal(auth.state().name,undefined);
  await auth.email('user@example.org','123456');
  assert.match(calls[2].url,/\/verify$/);
  assert.equal(auth.state().name,'user@example.org');
  assert.equal(auth.authorized(),true);
});

test('trusted input expires on either clock and never implicitly approves a sensitive action',()=>{
  let wall=0, mono=0;
  const trust=require('../src/mobile-review.cjs').timedAccess(()=>wall,()=>mono);
  assert.throws(()=>trust.start(0));
  for(const minutes of [15,60,480]){
    trust.start(minutes);
    const req={operation:'input',trustedSession:trust.active().id};
    assert.equal(trust.permits(req,{}),true);
    for(const operation of ['attachmentStart','pasteReceived','commandPermission','reply'])
      assert.equal(trust.permits({...req,operation},{}),false);
    for(const session of [{attentionID:'id'},{activity:'blocked'},{requiresMacReview:true},{codexAction:'auth'}])
      assert.equal(trust.permits(req,session),false);
    assert.equal(trust.permits({operation:'input'},{}),false);
    mono+=minutes*60000;
    assert.equal(trust.permits(req,{}),false);
    trust.start(minutes);
    assert.equal(trust.permits(req,{}),false);
    wall+=minutes*60000;
    assert.equal(trust.active(),null);
    trust.start(minutes);
    trust.end();
    assert.equal(trust.active(),null);
  }
});

test('Received preserves both files and their history when a rename collides', async t => {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'omux-received-')));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  t.mock.method(os, 'networkInterfaces', () => ({}));

  const source = path.join(dir, 'source.txt');
  const occupied = path.join(dir, 'occupied.txt');
  const renamed = path.join(dir, 'renamed.txt');
  const history = path.join(dir, 'received.json');
  const sourceContents = 'Source contents';
  const occupiedContents = 'Occupied contents';
  fs.writeFileSync(source, sourceContents);
  fs.writeFileSync(occupied, occupiedContents);
  const receipts = [source, occupied].map(file => ({ file, time: Date.now() }));
  fs.writeFileSync(history, JSON.stringify(receipts));

  const host = phoneHost({ userData: dir }, { app: {}, powerMonitor: new EventEmitter() });
  t.after(() => host.stop());
  const receivedPaths = async () => (await host.action('state', true)).files.map(item => item.file);
  const persistedPaths = () => JSON.parse(fs.readFileSync(history, 'utf8')).map(item => item.file);

  await assert.rejects(host.action('rename', { file: source, name: 'occupied.txt' }), { code: 'EEXIST' });
  assert.equal(fs.readFileSync(source, 'utf8'), sourceContents);
  assert.equal(fs.readFileSync(occupied, 'utf8'), occupiedContents);
  assert.deepEqual(await receivedPaths(), [source, occupied]);
  assert.deepEqual(persistedPaths(), [source, occupied]);

  await host.action('rename', { file: source, name: 'renamed.txt' });
  assert.equal(fs.existsSync(source), false);
  assert.equal(fs.readFileSync(renamed, 'utf8'), sourceContents);
  assert.equal(fs.readFileSync(occupied, 'utf8'), occupiedContents);
  assert.deepEqual(await receivedPaths(), [renamed, occupied]);
  assert.deepEqual(persistedPaths(), [renamed, occupied]);
});

test('Codex queued and explicit questions share a prompt until it changes', async t => {
  const {Terminal} = require('@xterm/xterm');
  const {codexStatus, timedAccess} = require('../src/mobile-review.cjs');
  const terminal = new Terminal();
  t.after(() => terminal.dispose());
  const state = codexStatus();
  terminal.parser.registerOscHandler(7501, value => { state.update('status', value); return true; });
  terminal.onTitleChange(value => state.update('title', value));
  const feed = data => new Promise(resolve => terminal.write(data, resolve));
  const status = value => feed('\x1b]7501;' + value + '\x07');
  await feed('\x1b]0;● [ ! ] Action Required | Codex\x07');
  await status('state=blocked:app=other:kind=question');
  assert.deepEqual(state.snapshot(), {});
  await feed('\x1b]7501;state=work');
  await feed('ing:app=codex\x1b\\');
  const session = {isRunning:true, ...state.snapshot()};
  assert.equal(session.codexAction, 'question');
  assert.ok(session.attentionID);
  const trust = timedAccess();
  trust.start(15);
  const input = text => ({operation:'input', attentionID:session.attentionID,
    trustedSession:trust.active().id, bytes:Buffer.from(text).toString('base64')});
  const open = input('\x1b[1;2D');
  for (const text of ['\x1b[1;2D','\x1b[Z','\x1b[B','\t','Green','\r']) {
    assert.ok(reviewText(input(text),session));
    assert.equal(trust.permits(input(text),session),true);
  }
  assert.equal(reviewText(input('\x1b[1;2D\r'),session),null);
  assert.equal(reviewText({...open,attentionID:undefined},{}),null);
  assert.equal(trust.permits({...open,trustedSession:undefined},session),false);
  await status('state=blocked:app=codex:kind=question');
  assert.equal(state.snapshot().attentionID,session.attentionID);
  for (const kind of ['permission','auth']) {
    await status('state=blocked:app=codex:kind='+kind);
    const next = {isRunning:true,...state.snapshot()};
    assert.ok(next.requiresMacReview);
    assert.equal(reviewText(open,next),null);
    assert.equal(trust.permits(open,next),false);
  }
  await status('state=clear');
  assert.deepEqual(state.snapshot(),{});
  await status('state=blocked:app=codex:kind=question');
  const fresh = {isRunning:true,...state.snapshot()};
  assert.notEqual(fresh.attentionID,session.attentionID);
  assert.equal(reviewText(open,fresh),null);
  assert.equal(trust.permits(open,fresh),false);
  trust.end();
  assert.equal(trust.permits(open,session),false);
});

test('an open approval cannot authorize a replacement terminal', {timeout:5000}, async t => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'omux-approval-'));
  const worker = new EventEmitter();
  const opened = Promise.withResolvers(), choice = Promise.withResolvers(), result = Promise.withResolvers();
  worker.send = result.resolve;
  worker.kill = () => {};
  const writes = [];
  let instance = {};
  const terminals = {
    instance: () => instance, running: () => !!instance,
    write: (...args) => writes.push(args)
  };
  const window = {
    isDestroyed: () => false, isMinimized: () => false, isVisible: () => true,
    isFocused: () => true, flashFrame() {}
  };
  const dialog = {showMessageBox() { opened.resolve(); return choice.promise; }};
  const host = phoneHost({userData:dir, folder:()=>dir, terminals, window, dialog},
    {app:{}, powerMonitor:new EventEmitter()},
    {auth:{authorized:()=>true, stop() {}}, fork:()=>worker, node:process.execPath, loopback:true});
  t.after(() => { host.stop(); fs.rmSync(dir, {recursive:true, force:true}); });
  await host.action('start', {address:'127.0.0.1', mode:'control'});
  worker.emit('message', {paired:true});
  const pane = {id:'pane', title:'Shell', workspaceID:'workspace'};
  await host.action('frames', [pane]);
  worker.emit('message', {id:'original', type:'request', connection:'phone',
    request:{operation:'input', sessionID:pane.id, bytes:Buffer.from('pwd\r').toString('base64')}});
  await opened.promise;
  instance = null;
  await host.action('frames', []);
  // Even restoring the same pane ID, title and folder starts a different shell.
  instance = {};
  await host.action('frames', [{...pane}]);
  choice.resolve({response:1});
  assert.deepEqual(await result.promise, {id:'original', response:{error:'Desktop approval denied or expired.'}});
  assert.deepEqual(writes, []);
});
