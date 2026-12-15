'use strict';
(() => {
  const api=window.omux?.updates;
  if(!api)return;
  const el=id=>document.getElementById(id);
  const panel=el('updates');
  let current={}, polling=false;
  function show(){
    if(!el('local-preview').hidden)el('close-preview').click();
    if(!panel.open)panel.showModal();
    refresh();
  }
  function paint(state) {
    if(!state){el('update-menu').hidden=true;return;}
    current=state;
    const {available,ready,busy,automatic,configured,version,message}=state;
    const label=ready?'Install and relaunch':'Download '+available;
    el('update-banner').hidden=!available;
    el('update-banner').disabled=busy;
    el('update-banner').textContent=busy&&available?message:label;
    el('update-heading').textContent=available?'Omux '+available+(ready?' is ready':' is available'):'Omux '+version;
    el('update-info').textContent=configured?message:'Install an update-enabled release to check for updates.';
    el('update-auto').checked=automatic;
    el('update-auto').disabled=el('update-check').disabled=busy||!configured;
    el('update-action').hidden=!available;
    el('update-action').disabled=busy;
    el('update-action').textContent=label;
    el('update-menu').textContent=available?'● Updates':'Updates';
  }
  async function refresh(op='state',arg) {
    if(op==='state'&&polling)return;
    if(op==='state')polling=true;
    try {paint(await api(op,arg));}
    catch {el('update-info').textContent='Unable to check. Try again.';}
    finally {if(op==='state')polling=false;}
  }
  el('update-menu').onclick=show;
  el('update-close').onclick=()=>panel.close();
  el('update-check').onclick=()=>refresh('check');
  el('update-auto').onchange=e=>refresh('auto',e.target.checked);
  el('update-banner').onclick=el('update-action').onclick=()=>{
    show();
    refresh(current.ready?'install':'download');
  };
  refresh();
  setInterval(()=>refresh(),1500);
})();
