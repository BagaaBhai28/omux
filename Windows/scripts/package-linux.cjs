const fs=require('node:fs/promises');
const path=require('node:path');
const {execFileSync}=require('node:child_process');
const {createReadStream,createWriteStream}=require('node:fs');
const {pipeline}=require('node:stream/promises');
const {createHash}=require('node:crypto');
const {version,devDependencies}=require('../package.json');

async function x64(file) {
  const handle=await fs.open(file,'r');
  try{
    const buf=Buffer.alloc(20);
    await handle.read(buf);
    if(buf.toString('hex',0,6)!=='7f454c460201'||buf.readUInt16LE(18)!==62)throw Error('Expected Linux x64 binary '+file);
  }finally{await handle.close();}
}
async function pack(){
  const preview=path.resolve('preview');
  await fs.mkdir(preview,{recursive:true});
  const scratch=await fs.mkdtemp(path.join(preview,'.linux-'));
  const root=path.join(scratch,'payload');
  const resources=path.join(root,'resources');
  const app=path.join(resources,'app');
  try {
    const zip=await require('@electron/get').downloadArtifact({artifactName:'electron',platform:'linux',arch:'x64',
      version:devDependencies.electron,checksums:require('electron/checksums.json')});
    await fs.mkdir(root);
    await require('@electron-internal/extract-zip').extract(zip,{dir:root});
    await fs.rename(path.join(root,'electron'),path.join(root,'omux'));
    await fs.rm(path.join(resources,'default_app.asar'),{force:true});
    await fs.mkdir(app);
    await fs.writeFile(path.join(app,'package.json'),JSON.stringify({name:'omux',productName:'Omux',version,
      managed:!!process.env.OMUX_MANAGED_LAYOUT,updateKey:process.env.OMUX_UPDATE_PUBLIC_KEY||'',main:'dist/main.cjs'}));
    await fs.cp('dist',path.join(app,'dist'),{recursive:true});
    await fs.copyFile('../LICENSE',path.join(app,'LICENSE'));
    await fs.copyFile('../Sources/OmuxSessions/Resources/OmnixAccount.json',path.join(app,'dist/OmnixAccount.json'));
    await fs.copyFile(process.env.OMUX_LINUX_NODE||'node_modules/node-linux-x64/bin/node',path.join(resources,'omux-node'));
    execFileSync('go',['build','-trimpath','-ldflags=-s -w','-o',path.join(resources,'omux-network'),'.'],
      {cwd:'../NetworkHelper',env:{...process.env,GOOS:'linux',GOARCH:'amd64',CGO_ENABLED:'0'},stdio:'inherit'});
    for(const name of ['package.json','LICENSE','lib','prebuilds/linux-x64']){
      const src='node_modules/node-pty/'+name;
      await fs.cp(src,path.join(app,src),{recursive:true});
    }
    await x64(path.join(app,'node_modules/node-pty/prebuilds/linux-x64/pty.node'));
    for(const name of ['omux','chrome_crashpad_handler','resources/omux-node','resources/omux-network']){
      await x64(path.join(root,name));
      await fs.chmod(path.join(root,name),0o755);
    }
    if (process.env.OMUX_MANAGED_LAYOUT) {
      await fs.cp(root, process.env.OMUX_MANAGED_LAYOUT, {recursive:true,force:false,errorOnExist:true});
      return;
    }
    const archive=path.join(scratch,'app.tar.gz');
    execFileSync('tar',[...(process.platform==='darwin'?['--no-xattrs','--no-mac-metadata']:[]),'-czf',archive,'-C',root,'.'],{env:{...process.env,COPYFILE_DISABLE:'1'}});
    const name='omux-linux-x64-'+version+'.run';
    const target=path.join(scratch,name);
    await fs.copyFile('installer/linux.sh',target);
    await pipeline(createReadStream(archive),createWriteStream(target,{flags:'a'}));
    await fs.chmod(target,0o755);
    const hash=createHash('sha256');
    for await(const chunk of createReadStream(target))hash.update(chunk);
    await fs.rename(target,path.join(preview,name));
    await fs.writeFile(path.join(preview,'SHA256SUMS-linux.txt'),hash.digest('hex')+'  '+name+'\n');
    console.log('Built '+name);
  } finally {await fs.rm(scratch,{recursive:true,force:true});}
}
pack().catch(e=>{console.error(e);process.exitCode=1;});
