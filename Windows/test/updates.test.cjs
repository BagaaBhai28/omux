const {test}=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const os=require('node:os');
const path=require('node:path');
const crypto=require('node:crypto');
const {updater,newer}=require('../src/updates.cjs');

test('stable numeric releases only',()=>{
  assert.ok(newer('0.10.0','0.2.0'));
  assert.ok(!newer('0.2.0','0.2.0'));
  assert.throws(()=>newer('0.3.0-rc','0.2.0'));
});
for(const platform of ['win32','linux']) test(platform+' manual, background, restart and tampering',async t=>{
  const folder=fs.mkdtempSync(path.join(os.tmpdir(),'omux-check-'));
  t.after(()=>fs.rmSync(folder,{recursive:true,force:true}));
  const {privateKey,publicKey}=crypto.generateKeyPairSync('ed25519');
  const key=publicKey.export({format:'der',type:'spki'}).subarray(-32).toString('base64');
  let notices=0,installs=0,downloads=0,broken=true;
  const file=platform==='linux'?'omux-linux-x64-0.3.0.run':'omux-windows-x64-0.3.0-setup.exe';
  const payload=JSON.stringify({version:'0.3.0',artifacts:{[platform]:{file,size:3,sha256:crypto.createHash('sha256').update('abc').digest('hex')}}});
  const signature=crypto.sign(null,Buffer.from(payload),privateKey).toString('base64');
  const make=()=>updater({folder,platform,key,version:'0.2.0',notify:()=>notices++,install:()=>installs++,
    request:async url=>{
      if(url.endsWith('json'))return new Response(JSON.stringify({payload,signature:broken?'x':signature}));
      downloads++;return new Response('abc');
    }});
  const api=make();
  await api.run('check');assert.match(api.state().message,/rejected/);
  broken=false;
  await api.run('check');await api.run('check');
  assert.equal(notices,1);assert.equal(downloads,0);
  await api.run('download');assert.ok(api.state().ready);
  await api.run('install');assert.equal(installs,1);
  fs.writeFileSync(path.join(folder,file),'xyz');
  await api.run('install');assert.equal(installs,1);assert.ok(!api.state().ready);
  await api.run('auto',true);
  assert.equal(downloads,2);
  const next=make();
  await next.run('check');
  assert.ok(next.state().automatic&&next.state().ready);
  assert.equal(notices,1);assert.equal(downloads,2);
  await next.run('auto',false);assert.ok(!make().state().automatic);
});
