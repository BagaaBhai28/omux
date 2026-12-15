'use strict';

// Terminal input is a byte stream. Even an innocuous fragment can execute
// previous input, so never treat a command prefix as authorization.
function reviewText(req, session) {
  let text;
  switch (req.operation) {
    case 'input': {
      if(typeof req.bytes!=='string'||req.bytes.length>2048)return null;
      const raw=Buffer.from(req.bytes,'base64');
      if(!raw.length || raw.toString('base64')!==req.bytes) return null;
      try { text=new TextDecoder('utf-8',{fatal:true,ignoreBOM:true}).decode(raw); } catch { return null; }
      break;
    }
    case 'pasteReceived': text=req.uploadedPath; break;
    case 'attachmentStart':
      if(req.uploadConflict==='replace' || typeof req.attachmentName!=='string') return null;
      text=(req.uploadFolder ?? '[temporary]')+'/'+req.attachmentName+
        (req.uploadFolder==null || req.pasteUpload===true?' (paste path)':'');
      break;
    default: return null;
  }
  if(typeof text!=='string' || !text || text.length>512 ||
     /[\p{Cf}\p{Zl}\p{Zp}\x00-\x08\x0b\x0c\x0e-\x1a\x1c-\x1f\x7f-\x9f]/u.test(text)) return null;
  if(text.includes('\x1b') && !/^\x1b(\[[ABCD])?$/.test(text)) return null;
  if(/[\r\n]/.test(text.slice(0,-1))) return null;
  return 'Terminal '+session.id+'\nFolder '+JSON.stringify(session.directory)+'\nAction '+req.operation+'\n'+JSON.stringify(text);
}
module.exports={reviewText};

// One authenticated pairing per desktop worker. Never persist grants.
function timedAccess(now=Date.now, ticks=()=>performance.now()) {
  let grant;
  function active() {
    if (grant && (now() >= grant.until || ticks() >= grant.deadline)) grant=null;
    return grant;
  }
  return {
    start(minutes) {
      if (![15,60,480].includes(minutes)) throw Error('Invalid duration');
      const ms=minutes*60000;
      grant={id:require('node:crypto').randomUUID(),until:now()+ms,deadline:ticks()+ms};
    },
    end(){grant=null;},
    active,
    permits(req,session) {
      return req.operation==='input' && !!req.trustedSession && req.trustedSession===active()?.id &&
        !req.attentionID && !session.attentionID && !session.requiresMacReview &&
        !session.codexAction && session.activity!=='blocked';
    }
  };
}
module.exports.timedAccess=timedAccess;

// One pending decision per host. A disconnected caller cannot consume a later approval.
function approvalGate(window, dialog, timeout = 90000) {
  let pending;
  function cancel(connection) {
    if (pending && (connection === undefined || pending.connection === connection)) pending.controller.abort();
  }
  async function ask(connection, detail) {
    if (pending || window.isDestroyed()) return false;
    const controller = new AbortController();
    pending = {connection, controller};
    const deadline = performance.now() + timeout;
    const timer = setTimeout(() => controller.abort(), timeout);
    try {
      if (window.isMinimized()) window.restore();
      if (!window.isVisible()) window.show();
      if (!window.isFocused()) window.flashFrame(true);
      const choice = await dialog.showMessageBox(window, {
        type:'warning', message:'Allow this phone action once?',
        detail:detail+'\nCheck the active prompt and pending input. This can run code as you.',
        buttons:['Deny','Allow once'], defaultId:0, cancelId:0, signal:controller.signal
      });
      return choice.response === 1 && !controller.signal.aborted && performance.now() < deadline;
    } catch { return false; }
    finally {
      clearTimeout(timer);
      pending = null;
      if (!window.isDestroyed()) window.flashFrame(false);
    }
  }
  return {ask,cancel};
}
module.exports.approvalGate = approvalGate;
