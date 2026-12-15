const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');

function account(userData, safeStorage, shell, project, http = fetch) {
  const file = path.join(userData,'account.bin');
  const url = project.url + '/auth/v1/';
  let pending, session, busy, issue = '', dirty = false;
  function secure() {
    return safeStorage.isEncryptionAvailable() && (process.platform !== 'linux' || safeStorage.getSelectedStorageBackend?.() !== 'basic_text');
  }
  function save() {
    if (!session) return;
    dirty = true;
    if (!secure()) throw Error();
    fs.writeFileSync(file+'.tmp',safeStorage.encryptString(JSON.stringify(session)), {mode:0o600});
    fs.renameSync(file+'.tmp',file);
    dirty = false;
    issue = '';
  }
  if (fs.existsSync(file)) {
    try { session = JSON.parse(safeStorage.decryptString(fs.readFileSync(file))); }
    catch { issue = 'Cannot unlock this sign-in. Retry under the original desktop profile.'; }
  }
  async function token(grant, fields) {
    if (busy) return busy;
    busy = (async () => {
      const response = await http(grant==='email' ? url+'verify' : url+'token?grant_type='+grant, {
        method:'POST', redirect:'error', signal:AbortSignal.timeout(10000),
        headers:{apikey:project.publicKey,'Content-Type':'application/json'}, body:JSON.stringify(fields)
      });
      const data = await response.json();
      if (!response.ok || !data.refresh_token || !data.access_token || !data.user?.id || !(data.expires_in > 0)) {
        issue = response.status === 400 ? 'Verify your account again.' : 'Unable to connect. Retry later.';
        return;
      }
      session = {user:data.user.id,refresh:data.refresh_token, access:data.access_token, expires:Date.now()+data.expires_in*1000,
        name:data.user.email || data.user.id};
      save();
    })().catch(() => { issue = dirty ? 'Unable to save sign-in. Retry before quitting.' : 'Unable to connect. Retry later.'; })
      .finally(() => { busy = null; });
    return busy;
  }
  function maintain() {
    if (dirty) { try { save(); } catch { return; } }
    if (session && session.expires <= Date.now()+60000 && issue !== 'Verify your account again.') {
      return token('refresh_token',{refresh_token:session.refresh});
    }
  }
  const interval = setInterval(maintain, 60000);
  interval.unref();
  maintain();
  return {
    authorized: () => !!session?.access && session.expires > Date.now() && !issue,
    state: () => ({ name:session?.name, issue, waiting:!!busy || !!pending && pending.until > Date.now() }),
    async work({kind,id}) {
      await maintain();
      const owner = session;
      if (!owner?.access || owner.expires <= Date.now() || issue) throw Error('Sign in through Account first.');
      const spaces = kind === 'Workspaces';
      const suffix = spaces ? '' : '/' + id + '/' + workPath(kind,id);
      const res = await http('https://api.omni-x.co.in/workspaces'+suffix, {
        redirect:'error',signal:AbortSignal.timeout(15000),cache:'no-store',
        headers:{Authorization:'Bearer '+owner.access}
      });
      if (!res.ok) throw Error('Unable to read Omnix. Check your account and retry.');
      const rows = await res.json();
      if(owner!==session || !Array.isArray(rows))throw Error('Refresh Omnix.');
      return rows.filter(r=>uuid.test(r.id) && (spaces || r.workspace_id===id)).map(r=>spaces ?
        {id:r.id,name:r.name,parent:r.parent_workspace_id} :
        {id:r.id,title:r.title,status:r.status,owner:r.owner_name,mine:!!owner.user && r.owner_user_id===owner.user,
          url:workLink({kind,id:r.id})});
    },
    async email(address, code) {
      const email=String(address).trim();
      if(!secure() || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) || email.length>254)
        throw Error('Check the email and desktop credential protection.');
      if(code) {
        if(!/^\d{6,10}$/.test(code)) throw Error('Enter the emailed verification code.');
        await token('email',{email,token:code,type:'email'});
        if(!session || issue) throw Error('Could not verify that code.');
        return;
      }
      const res=await http(url+'otp',{method:'POST',redirect:'error',signal:AbortSignal.timeout(10000),
        headers:{apikey:project.publicKey,'Content-Type':'application/json'},
        body:JSON.stringify({email,create_user:false})});
      if(!res.ok) throw Error('Could not send a code. Retry or create an Omnix account.');
    },
    login() {
      if (!secure()) throw Error('Desktop credential protection is unavailable.');
      const verifier = crypto.randomBytes(32).toString('base64url');
      const callback = 'app.omux.desktop://auth/callback/'+crypto.randomUUID();
      pending = {callback, verifier, until:Date.now()+600000};
      const fields = new URLSearchParams({provider:'google',redirect_to:callback,code_challenge_method:'s256',
        code_challenge:crypto.createHash('sha256').update(verifier).digest('base64url')});
      return shell.openExternal(url+'authorize?'+fields);
    },
    callback(raw) {
      if (!pending || pending.until < Date.now() || !raw.startsWith(pending.callback+'?')) return;
      const code = new URL(raw).searchParams.get('code');
      const attempt = pending;
      pending = null;
      if (!code) { issue = 'Sign-in cancelled.'; return; }
      return token('pkce',{auth_code:code,code_verifier:attempt.verifier});
    },
    async logout() {
      pending = null;
      await busy;
      fs.rmSync(file,{force:true});
      const previous = session;
      session = null; dirty = false; issue = '';
      if (previous) await http(url+'logout?scope=local',{method:'POST',redirect:'error',signal:AbortSignal.timeout(5000),
        headers:{apikey:project.publicKey,Authorization:'Bearer '+previous.access}}).catch(()=>{});
    },
    async finish() { await busy; if (dirty) save(); },
    stop() { clearInterval(interval); pending = null; }
  };
}
module.exports = {account};

const uuid = /^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i;
function workPath(kind,id) {
  if (!['Tasks','Decisions','Initiatives'].includes(kind) || typeof id !== 'string' || !uuid.test(id))
    throw Error('Select an Omnix workspace.');
  return kind.toLowerCase();
}
function workLink({kind,id}) {
  if(kind==='GitHub' && typeof id==='string' && /^https:\/\/github\.com\/[\w.-]+\/[\w.-]+\/issues\/\d+$/.test(id))return id;
  return 'https://www.omni-x.co.in/'+workPath(kind,id)+'?id='+id.toLowerCase();
}
module.exports.workLink = workLink;
