// Run on the macOS release runner after building Sparkle, never in the app.
const fs=require('node:fs');
const path=require('node:path');
const crypto=require('node:crypto');
const {execFileSync}=require('node:child_process');
const {readRelease}=require('../src/updates.cjs');

async function sign(folder,version){
  if(!/^\d+\.\d+\.\d+$/.test(version))throw Error('Use a stable version such as 0.2.0');
  const artifacts={};
  for(const [platform,file] of Object.entries({
    win32:'omux-windows-x64-'+version+'-setup.exe',
    linux:'omux-linux-x64-'+version+'.run'
  })){
    const hash=crypto.createHash('sha256');
    let size=0;
    for await (const chunk of fs.createReadStream(path.join(folder,file))) {
      hash.update(chunk);
      size+=chunk.length;
    }
    artifacts[platform]={file,size,sha256:hash.digest('hex')};
  }
  const payload=JSON.stringify({version,artifacts});
  const tmp=path.join(folder,'desktop-manifest.bin');
  fs.writeFileSync(tmp,payload,{flag:'wx'});
  try {
    const signer=path.resolve(__dirname,'../../.build/artifacts/sparkle/Sparkle/bin/sign_update');
    const signature=execFileSync(signer,['--ed-key-file','-','-p',tmp],{
      input:process.env.OMUX_UPDATE_PRIVATE_KEY+'\n',encoding:'utf8'
    }).trim();
    const envelope=JSON.stringify({payload,signature});
    for (const platform of Object.keys(artifacts))readRelease(envelope,process.env.OMUX_UPDATE_PUBLIC_KEY,platform);
    fs.writeFileSync(path.join(folder,'desktop-updates.json'),envelope);
  } finally {fs.unlinkSync(tmp);}
}
sign(process.argv[2],process.argv[3]).catch(e=>{console.error(e.message);process.exitCode=1;});
