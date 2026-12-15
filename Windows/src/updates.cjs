const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { pipeline } = require('node:stream/promises');
const { spawn } = require('node:child_process');

const releases = 'https://github.com/Omnix-hq/omux/releases/';
const versionPattern = /^(0|[1-9]\d{0,7})\.(0|[1-9]\d{0,7})\.(0|[1-9]\d{0,7})$/;

function newer(a,b) {
  if(!versionPattern.test(a) || !versionPattern.test(b)) throw Error('Invalid release version');
  const right=b.split('.');
  for(const [i,n] of a.split('.').entries()) if(n!==right[i])return Number(n)>Number(right[i]);
  return false;
}

function readRelease(envelope,publicKey,platform) {
  const {payload,signature}=JSON.parse(envelope);
  const key=crypto.createPublicKey({format:'der',type:'spki',key:Buffer.concat([
    Buffer.from('302a300506032b6570032100','hex'),Buffer.from(publicKey,'base64')])});
  if(typeof payload!=='string'||!crypto.verify(null,Buffer.from(payload),key,Buffer.from(signature,'base64')))
    throw Error('Update signature rejected');
  const {version,artifacts}=JSON.parse(payload);
  const item=artifacts[platform];
  const file=platform==='win32'?'omux-windows-x64-'+version+'-setup.exe':'omux-linux-x64-'+version+'.run';
  if(!versionPattern.test(version)||item?.file!==file||!/^[a-f0-9]{64}$/.test(item.sha256)
    ||!Number.isSafeInteger(item.size)||item.size<1||item.size>512*1024*1024)throw Error('Invalid update package');
  return {...item,version,url:releases+'download/v'+version+'/'+file};
}

async function valid(file,item) {
  try {
    const stat=await fs.promises.lstat(file);
    if(!stat.isFile()||stat.size!==item.size)return false;
    const hash=crypto.createHash('sha256');
    for await(const chunk of fs.createReadStream(file))hash.update(chunk);
    return hash.digest('hex')===item.sha256;
  } catch {return false;}
}

function updater({folder,platform,version,key,notify,install,request=fetch}) {
  fs.mkdirSync(folder,{recursive:true,mode:0o700});
  const prefs=path.join(folder,'settings.json');
  const saved=path.join(folder,'release.json');
  let automatic=false, announced='', item, busy=false, ready=false, message='';
  function write(file,value) {
    fs.writeFileSync(file+'.tmp',value,{mode:0o600});
    fs.renameSync(file+'.tmp',file);
  }
  const save=()=>write(prefs,JSON.stringify({automatic,announced}));
  try {
    const config=JSON.parse(fs.readFileSync(prefs));
    automatic=config.automatic===true;
    announced=config.announced;
  } catch {}
  try {
    const previous=readRelease(fs.readFileSync(saved,'utf8'),key,platform);
    if(newer(previous.version,version))item=previous;
  } catch {}
  function state(){return {automatic,version,available:item?.version,ready,busy,message,configured:!!key};}
  async function download() {
    const file=path.join(folder,item.file);
    if(await valid(file,item)){ready=true;message='Ready to install';return;}
    ready=false;
    message='Downloading…';
    const response=await request(item.url,{signal:AbortSignal.timeout(900000)});
    if(!response.ok)throw Error('Download unavailable');
    const partial=file+'.part';
    let bytes=0;
    try {
      await pipeline(response.body,async function*(stream){
        for await(const chunk of stream) {
          bytes+=chunk.length;
          if(bytes>item.size)throw Error('Invalid package size');
          message='Downloading '+Math.floor(bytes*100/item.size)+'%';
          yield chunk;
        }
      },fs.createWriteStream(partial,{mode:0o700}));
      if(!await valid(partial,item))throw Error('Download verification failed');
      await fs.promises.rename(partial,file);
      ready=true;
      message='Ready to install';
    } finally {await fs.promises.rm(partial,{force:true});}
  }
  async function run(op,value) {
    if(op==='state'||busy)return state();
    if(!key){message='Updates require an update-enabled build.';return state();}
    busy=true;
    try {
      if(op==='auto'){
        automatic=value===true;
        save();
        if(!automatic)return;
        op='check';
      }
      if(op==='check'){
        if(item&&!ready)ready=await valid(path.join(folder,item.file),item);
        message='Checking for updates…';
        const response=await request(releases+'latest/download/desktop-updates.json',{signal:AbortSignal.timeout(30000),cache:'no-store'});
        if(!response.ok)throw Error('Update feed unavailable. Try again later.');
        const raw=await response.text();
        const next=readRelease(raw,key,platform);
        if(newer(next.version,version)&&(!item||!newer(item.version,next.version))){
          write(saved,raw);
          item=next;
          ready=await valid(path.join(folder,item.file),item);
          if(announced!==item.version) {
            announced=item.version;
            save();
            notify(item.version);
          }
        }
        message=!item?'You’re up to date.':ready?'Ready to install':'Update available';
        if(automatic&&item&&!ready)await download();
      } else if(op==='download'&&item)await download();
      else if(op==='install'&&item&&ready) {
        const file=path.join(folder,item.file);
        if(!await valid(file,item)){ready=false;throw Error('Package changed. Download again.');}
        // Recheck after the user responds to the restart confirmation.
        await install(file,async()=>{
          if(!await valid(file,item)){ready=false;throw Error('Package changed. Download again.');}
        });
      }
    }catch(e){message=e.message||'Update failed. Try again.';}
    finally {busy=false;}
    return state();
  }
  return {run,state};
}

function launchInstaller(file) {
  return new Promise((resolve,reject)=>{
    const child=spawn(file,['/UPDATEPID='+process.pid],{detached:true,stdio:'ignore',windowsHide:false});
    child.once('error',reject);
    child.once('spawn',()=>{child.unref();resolve();});
  });
}
module.exports={readRelease,newer,updater,launchInstaller};
