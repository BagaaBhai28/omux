'use strict';
(() => {
  const api = window.omux?.phone;
  if (!api) return;
  const el = id => document.getElementById(id);
  const panel = el('connection');
  let previous = {}, polling = false, lastFiles = '';
  function error(e) { el('phone-error').textContent = e.message; }
  function qr(link) {
    const canvas = el('qr');
    canvas.hidden = !link;
    if (!link) { canvas.width = 0; return; }
    const code = window.qrcode(0, 'M');
    code.addData(link);
    code.make();
    const n = code.getModuleCount();
    const size = 5;
    canvas.width = canvas.height = (n+8)*size;
    const ctx = canvas.getContext('2d');
    ctx.fillStyle = 'white';
    ctx.fillRect(0,0,canvas.width,canvas.height);
    ctx.fillStyle = 'black';
    for (let y=0; y<n; y++) for(let x=0; x<n; x++) {
      if(code.isDark(y,x)) ctx.fillRect((x+4)*size,(y+4)*size,size,size);
    }
  }
  let url, opened;
  function closePreview() {
    el('received-preview').hidden=true;
    el('received-content').replaceChildren();
    if(url) URL.revokeObjectURL(url);
    url=opened=null;
  }
  el('close-received').onclick=closePreview;
  el('show-preview').addEventListener('click',closePreview);
  async function openFile(file,title) {
    const {bytes,type}=await api('open',file);
    if(!panel.open)return;
    closePreview();
    opened=file;
    const content=el('received-content');
    if(type==='text/plain') content.textContent=new TextDecoder().decode(bytes);
    else {
      const media=document.createElement(type.startsWith('video/')?'video':'img');
      media.alt=title;
      media.controls=true;
      media.onerror=()=>{if(opened===file) content.textContent='Preview unavailable. Use Show in folder.';};
      url=URL.createObjectURL(new Blob([bytes],{type}));
      media.src=url;
      content.append(media);
    }
    el('received-title').textContent=title;
    el('received-preview').hidden=false;
    panel.close();
    el('close-received').focus();
  }
  function history(files) {
    const records = el('records');
    records.replaceChildren();
    el('clear').hidden = !files.length;
    if (!files.length) records.textContent = 'Files uploaded from your phone will appear here.';
    for (const { file, time, temporary } of files) {
      const row = document.createElement('article');
      const title = document.createElement('strong');
      title.textContent = file.split(/[\\/]/).pop();
      const detail = document.createElement('p');
      detail.textContent = (temporary ? 'Temporary · ' : '') + new Date(time).toLocaleString();
      const path = document.createElement('code');
      path.textContent = file;
      row.append(title,detail,path);
      title.title='Double-click to rename';
      title.tabIndex=0;
      function rename() {
        const input=document.createElement('input');
        input.setAttribute('aria-label','File name');
        input.value=title.textContent;
        const save=document.createElement('button'),cancel=document.createElement('button');
        save.textContent='Save';
        cancel.textContent='Cancel';
        const editor=document.createElement('div');
        editor.append(input,save,cancel);
        title.replaceWith(editor);
        cancel.onclick=()=>{editor.replaceWith(title);title.focus();};
        save.onclick=async()=>{
          save.disabled=true;
          try {
            await api('rename',{file,name:input.value});
            if(opened===file)closePreview();
            el('phone-error').textContent='';
            cancel.click();
            await refresh();
          } catch(e){error(e);save.disabled=false;input.focus();}
        };
        input.onkeydown=e=>{
          if(e.key==='Enter')save.click();
          if(e.key==='Escape'){e.preventDefault();cancel.click();}
        };
        input.focus();
        input.select();
      }
      title.ondblclick=rename;
      title.onkeydown=e=>{if(e.key==='F2'||e.key==='Enter')rename();};
      for(const [op,label] of [['open','Open'],['copy','Copy path'],['reveal','Show in folder'],['delete','Delete']]) {
        const button = document.createElement('button');
        button.textContent = label;
        button.onclick = async () => {
          try {
            el('phone-error').textContent='';
            if(op==='open')return await openFile(file,title.textContent);
            const result=await api(op,file);
            if(op==='delete' && result){if(opened===file)closePreview();await refresh();}
            if(op==='copy')button.textContent='Copied';
          } catch(e) {error(e);}
        };
        row.append(button);
      }
      records.append(row);
    }
  }
  async function refresh() {
    if (polling) return;
    polling = true;
    try {
      const state = await api('state', panel.open && !el('history').hidden);
      if (!state) return;
      if (state.streaming) window.dispatchEvent(new Event('omux-snapshot'));
      el('mobile').textContent = state.paired ? 'Phone connected' : 'Mobile access';
      if (JSON.stringify(state.addresses)!==JSON.stringify(previous.addresses)) {
        el('network').replaceChildren(...state.addresses.map(ip=>new Option('Private network · '+ip,ip)),
          new Option('Built-in Tailscale','embedded'));
      }
      el('phone-status').textContent = state.status || 'Connect your phone to this PC.';
      el('trust-panel').hidden = !state.paired || state.viewOnly;
      el('trust-time').disabled = !!state.trustedUntil;
      el('trust-toggle').textContent = state.trustedUntil ? 'End trust now' : 'Start Trusted Session';
      if (state.trustedUntil) {
        el('phone-status').textContent='Trusted Session until '+new Date(state.trustedUntil).toLocaleTimeString();
        el('mobile').textContent='Phone trusted';
      }
      el('configure').hidden = state.active;
      el('pair-stop').hidden = !state.active;
      el('network-login').hidden = !state.login;
      el('sharing').hidden = !state.paired || state.viewOnly;
      el('share').textContent = state.preview ? 'Stop sharing port '+state.preview : 'Share with phone';
      if (state.link !== previous.link) qr(state.link);
      const {name, issue, waiting} = state.account;
      el('pair-start').disabled = !name || !!issue;
      if (!name && !state.active) el('phone-status').textContent='Sign in from Account before connecting your phone.';
      el('login-state').textContent = issue || (waiting ? 'Verifying your account…' : name || 'Sign in with your Omnix account on this PC.');
      el('login').hidden = !!name && !issue;
      el('logout').hidden = !name;
      if (!el('history').hidden && panel.open) {
        const key = JSON.stringify(state.files);
        if (key!==lastFiles) {history(state.files);lastFiles=key;}
      }
      previous = state;
    } catch(e) {error(e);} finally {polling=false;}
  }
  for (const [id,section,title] of [['mobile','pair','Mobile access'],['received','history','Received from mobile'],['account','identity','Account']]) {
    el(id).onclick = async () => {
      if (!el('local-preview').hidden) el('close-preview').click();
      el('phone-error').textContent = '';
      for (const name of ['pair','history','identity']) el(name).hidden = name !== section;
      el('heading').textContent = title;
      panel.showModal();
      await refresh();
    };
  }
  el('dismiss').onclick = () => panel.close();
  function action(id, operation, arg) {
    el(id).onclick = async () => {
      el(id).disabled = true;
      el('phone-error').textContent = '';
      try { await api(operation(),arg?.()); await refresh(); }
      catch(e) {error(e);}
      finally { el(id).disabled = false; }
    };
  }
  action('pair-start',()=> 'start',()=>({address:el('network').value,mode:el('access').value}));
  action('trust-toggle',()=>previous.trustedUntil?'endTrust':'trust',()=>Number(el('trust-time').value));
  action('pair-stop',()=> 'stop');
  action('network-login',()=> 'networkLogin');
  action('share',()=>previous.preview?'unshare':'share',()=>Number(el('port').value));
  el('account-register').onclick=()=>api('register').catch(error);
  el('account-email').oninput=()=>{el('email-confirm').hidden=true;el('account-code').value='';};
  for(const id of ['email-send','email-verify']) el(id).onclick=async()=>{
    const email=el('account-email').value.trim();
    el(id).disabled=true;
    el('phone-error').textContent='';
    try {
      if(id==='email-send'){
        await api('emailCode',email);
        el('email-confirm').hidden=false;
        el('account-code').focus();
      } else {
        await api('emailVerify',{email,code:el('account-code').value.trim()});
        el('account-code').value='';
        el('email-confirm').hidden=true;
      }
    } catch(e){error(e);} finally{el(id).disabled=false;}
  };
  for (const op of ['logout','clear']) action(op,()=>op);
  setInterval(()=>{if(panel.open || previous.active) refresh();},450);
  refresh();
})();
