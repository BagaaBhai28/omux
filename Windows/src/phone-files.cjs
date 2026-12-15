const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const { randomUUID } = require('node:crypto');

function valid(value) {
  return typeof value === 'string' && value.length > 0 && value.length <= 240 &&
    !/[<>:"/\\|?*\x00-\x1f\x7f-\x9f]|[. ]$/.test(value) &&
    !/^(con|prn|aux|nul|com[1-9]|lpt[1-9]) *(\.|$)/i.test(value);
}

function quote(file, profile) {
  if (/[\x00-\x1f\x7f-\x9f]/.test(file)) return null;
  if (profile === 'sh' || profile === 'bash') return "'" + file.replaceAll("'","'\\''") + "' ";
  if (profile === 'cmd') return /[%!"]/.test(file) ? null : '"' + file + '" ';
  if (profile.startsWith('wsl:')) {
    if (!/^[a-z]:\\/i.test(file)) return null;
    file = '/mnt/' + file[0].toLowerCase() + file.slice(2).replaceAll('\\','/');
    return "'" + file.replaceAll("'", "'\\''") + "' ";
  }
  if (/[‘’‚‛]/.test(file)) return null;
  return "'" + file.replaceAll("'", "''") + "' ";
}

function uploads(userData, paste) {
  const history = path.join(userData, 'received.json');
  let saved = [];
  try {
    const entries = JSON.parse(fs.readFileSync(history, 'utf8'));
    saved = entries.filter(x => typeof x.file === 'string' && path.isAbsolute(x.file)).slice(0,200);
  } catch {}
  const active = new Map();
  const temporary = new Map();
  function identity(file) {
    const info = fs.lstatSync(file,{bigint:true});
    if (!info.isFile() || fs.realpathSync(file) !== file) throw Error('File unavailable.');
    return [info.dev,info.ino,info.birthtimeNs].join(':');
  }
  function checked(file) {
    const item = saved.find(x=>x.file===file);
    if (!item) throw Error('Unknown receipt.');
    const actual = identity(file);
    if (item.identity && item.identity !== actual) throw Error('This file has been replaced.');
    item.identity = actual;
    return item;
  }
  function rename(file,name) {
    const item = checked(file);
    if (!valid(name)) throw Error('Choose a valid file name without a folder.');
    const target = path.join(path.dirname(file),name);
    if (target === file) return;
    // A hard link atomically rejects an existing destination, unlike rename on Windows.
    fs.linkSync(file,target);
    try { fs.unlinkSync(file); }
    catch (e) { fs.unlinkSync(target); throw e; }
    if (item.temporary) {
      clearTimeout(temporary.get(file));
      temporary.delete(file);
      temporary.set(target,setTimeout(()=>expire(target),Math.max(0,item.time+900000-Date.now())).unref());
    }
    saved=saved.filter(x=>x.file!==target);
    item.file=target;
    remember();
  }
  async function remove(file,trash) {
    const item=checked(file);
    await trash(file);
    if(item.temporary) {
      clearTimeout(temporary.get(file));
      temporary.delete(file);
      try { fs.rmdirSync(path.dirname(file)); } catch {}
    }
    saved=saved.filter(x=>x!==item);
    remember();
  }
  async function preview(file) {
    checked(file);
    const type = new Map(Object.entries({png:'image/png',jpg:'image/jpeg',jpeg:'image/jpeg',webp:'image/webp',
      gif:'image/gif',bmp:'image/bmp',avif:'image/avif',mp4:'video/mp4',mov:'video/quicktime',webm:'video/webm',
      txt:'text/plain',md:'text/plain',log:'text/plain',json:'text/plain',csv:'text/plain'}))
      .get(path.extname(file).slice(1).toLowerCase());
    if(!type) throw Error('No inline preview for this file type. Use Show in folder.');
    const handle=await fs.promises.open(file,'r');
    try {
      const stat=await handle.stat({bigint:true});
      if(checked(file).identity!==[stat.dev,stat.ino,stat.birthtimeNs].join(':') ||
        stat.size > (type==='text/plain'?1048576:67108864)) throw Error('File changed or too large for preview.');
      return {type,bytes:await handle.readFile()};
    } finally {await handle.close();}
  }
  function remember() {
    const tmp = history + '.tmp';
    fs.writeFileSync(tmp, JSON.stringify(saved.filter(x => !x.temporary)), {mode:0o600});
    fs.renameSync(tmp, history);
  }
  function discard(id) {
    const item = active.get(id);
    if (!item) return;
    active.delete(id);
    if (item.fd !== null) fs.closeSync(item.fd);
    fs.rmSync(item.stage,{force:true});
    if (item.temporary) {
      try { fs.rmdirSync(item.directory); } catch {}
    }
  }
  function expire(file) {
    clearTimeout(temporary.get(file));
    temporary.delete(file);
    try { fs.unlinkSync(file); fs.rmdirSync(path.dirname(file)); } catch {}
    saved = saved.filter(x => x.file !== file);
  }
  function transfer(id, req, session) {
    if (req.operation === 'attachmentCancel') { discard(id); return {}; }
    if (req.operation === 'attachmentStart') {
      discard(id);
      const temp = req.uploadFolder == null;
      if (active.size >= 4 || (temp && temporary.size >= 4) || !valid(req.attachmentName)) throw Error();
      const parts = req.uploadFolder ? req.uploadFolder.split(/[\\/]/) : [];
      if (parts.length > 32 || !parts.every(valid)) throw Error();
      const base = fs.realpathSync(temp ? os.tmpdir() : session.directory);
      const directory = temp ? fs.mkdtempSync(path.join(base,'omux-mobile-')) : path.join(base,...parts);
      if (fs.realpathSync(directory) !== directory) throw Error();
      const stage = path.join(directory,'.omux-'+randomUUID());
      active.set(id, { temporary:temp, directory, stage, session:session.id, name:req.attachmentName,
        paste:temp || req.pasteUpload === true, conflict:req.uploadConflict, size:0, fd:fs.openSync(stage,'wx',0o600) });
      return {};
    }
    const item = active.get(id);
    if (!item || session.id !== item.session) throw Error();
    if (req.operation === 'attachmentChunk') {
      const chunk = Buffer.from(req.bytes,'base64');
      if (!chunk.length || chunk.length > 262144 || (item.size += chunk.length) > 67108864) throw Error();
      fs.writeFileSync(item.fd,chunk);
      return {};
    }
    if (req.operation !== 'attachmentFinish' || !item.size || fs.realpathSync(item.directory) !== item.directory) throw Error();
    fs.closeSync(item.fd);
    item.fd = null;
    const {name,ext} = path.parse(item.name);
    let file = path.join(item.directory,item.name);
    for (let n = 1; ; n++) {
      try {
        if (item.conflict === 'replace') fs.renameSync(item.stage,file);
        else fs.copyFileSync(item.stage,file,fs.constants.COPYFILE_EXCL);
        break;
      } catch (error) {
        if (error.code !== 'EEXIST' || n > 999) throw error;
        if (item.conflict !== 'keepBoth') { discard(id); return {uploadNameConflict:true}; }
        file = path.join(item.directory,name + ' (' + n + ')' + ext);
      }
    }
    discard(id);
    if (item.temporary) temporary.set(file,setTimeout(() => expire(file),900000).unref());
    saved = [{file,identity:identity(file),temporary:item.temporary,time:Date.now()},...saved.filter(x=>x.file !== file)].slice(0,200);
    remember();
    const text = quote(file,session.profile);
    const pastedUpload = !!(item.paste && text && paste(session.id,text));
    if (item.temporary && !pastedUpload) return {error:'Cannot paste this path. Use Upload instead.'};
    return {uploadedName:path.basename(file), uploadedPath:file, pastedUpload};
  }
  return {
    checked,rename,remove,preview,
    list: () => saved, clear() { saved = []; remember(); },
    discard, stop() { for (const key of active.keys()) discard(key); for (const file of temporary.keys()) expire(file); },
    receive(id, req, session) {
      try { return transfer(id,req,session); }
      catch { discard(id); return {error:'Upload failed. Check the file name, folder and size.'}; }
    }
  };
}
module.exports = {uploads, quote};
