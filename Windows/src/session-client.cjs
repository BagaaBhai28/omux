'use strict';
const fs=require('node:fs');
const net=require('node:net');
const path=require('node:path');
const {fork}=require('node:child_process');
const {nonce,endpoint,proof,send,read,MISSING_SESSION}=require('./session-host.cjs');
const {createWSLProfiles}=require('./wsl.cjs');

function sessionKey(file,safeStorage){
  const windows=process.platform==='win32';
  if(windows && !safeStorage?.isEncryptionAvailable())throw Error('Windows credential protection unavailable.');
  if(!fs.existsSync(file)){
    const key=nonce();
    fs.writeFileSync(file,windows?safeStorage.encryptString(key):key,{flag:'wx',mode:0o600});
  }
  const stat=fs.lstatSync(file);
  if(!stat.isFile() || (!windows && (stat.uid!==process.getuid() || stat.mode & 0o077)))
    throw Error('Unsafe session key permissions.');
  const data=fs.readFileSync(file);
  const key=windows?safeStorage.decryptString(data):data.toString();
  if(!/^[a-f0-9]{64}$/.test(key))throw Error('Invalid session key.');
  return key;
}

function launch(secret,node){
  return new Promise((resolve,reject)=>{
    const child=fork(path.join(__dirname,'session-host.cjs'),[],{
      execPath:node,execArgv:[],detached:true,windowsHide:true,stdio:['ignore','ignore','ignore','ipc']
    });
    const timer=setTimeout(()=>{
      child.kill();
      reject(Error('Session host startup timed out.'));
    },10000);
    child.once('error',error=>{clearTimeout(timer);reject(error);});
    child.once('exit',()=>{clearTimeout(timer);reject(Error('Session host exited during startup.'));});
    child.once('message',()=>{clearTimeout(timer);child.unref();resolve();});
    child.send(secret);
  });
}
function persistentSessions(owner,{userData,node,safeStorage}){
  const pending=new Map(), live=new Map();
  let sequence=0, ready, connection;
  function connect(secret){
    return new Promise((resolve,reject)=>{
      const socket=net.connect(endpoint(secret));
      const hello=nonce();
      let verified=false;
      socket.setTimeout(5000,()=>socket.destroy());
      socket.once('error',reject);
      socket.once('connect',()=>send(socket,{hello}));
      socket.once('close',()=>{
        const error=Error('Session host disconnected. Reopen Omux to reconnect.');
        reject(error);
        if(connection!==socket)return;
        connection=null;ready=null;
        for(const task of pending.values())task.reject(error);
        pending.clear();
        for(const id of live.keys())if(!owner.isDestroyed())owner.send('terminal:exit',id,-1);
        live.clear();
      });
      read(socket,msg=>{
        if(!verified){
          if(msg.proof!==proof(secret,'host',hello))return socket.destroy();
          verified=true;
          return send(socket,{proof:proof(secret,'desktop',msg.challenge)});
        }
        if(msg.busy){
          reject(Error('Another desktop controls these sessions. Disconnect it and retry.'));
          return socket.destroy();
        }
        if(msg.ready){
          connection=socket;socket.setTimeout(0);resolve(socket);return;
        }
        if(socket!==connection)return socket.destroy();
        if(msg.event){
          if(!live.has(msg.id))return;
          if(msg.event==='terminal:exit')live.delete(msg.id);
          if(!owner.isDestroyed())owner.send(msg.event,msg.id,msg.data);
          return;
        }
        const task=pending.get(msg.seq);
        if(!task)return;
        pending.delete(msg.seq);
        if(msg.error)task.reject(Error(msg.error));else task.resolve(msg.value);
      });
    });
  }
  async function open(){
    const secret=sessionKey(path.join(userData,'terminal-host-v1.key'),safeStorage);
    try{return await connect(secret);}
    catch(error){
      if(!['ENOENT','ECONNREFUSED'].includes(error.code))throw error;
      if(process.platform!=='win32' && error.code==='ECONNREFUSED'){
        const file=endpoint(secret), stat=fs.lstatSync(file);
        if(!stat.isSocket() || stat.uid!==process.getuid())throw error;
        fs.unlinkSync(file);
      }
      await launch(secret,node);
      return connect(secret);
    }
  }
  async function call(op,fields={}){
    const socket=await (ready??=open().catch(error=>{ready=null;throw error;}));
    const seq=++sequence;
    const task=Promise.withResolvers();
    pending.set(seq,task);
    send(socket,{seq,op,...fields});
    const timer=setTimeout(()=>socket.destroy(),20000);
    try{return await task.promise;}finally{clearTimeout(timer);}
  }
  return {
    wslProfiles:createWSLProfiles().profiles,
    async list(){
      const ids=await call('list');
      for(const id of ids)if(!live.has(id))live.set(id,null);
      return ids;
    },
    async start(request,folder){
      const {id}=request;
      if(live.get(id))throw Error('Pane already attached.');
      live.set(id,{directory:folder||require('node:os').homedir()});
      try{
        const shell=await call('start',{id,request,folder});
        if(request.resumeOnly && !shell?.resumed){
          // An already running helper may predate the resume-only request.
          send(connection,{op:'close',id});
          throw Error(MISSING_SESSION);
        }
        return shell;
      }
      catch(error){live.delete(id);throw error;}
    },
    knownIDs:()=>[...live.keys()],
    directory:id=>live.get(id)?.directory,
    instance:id=>live.get(id),
    running:id=>!!live.get(id),
    hasLive:()=>live.size>0,
    write(id,data){send(connection,{op:'write',id,data});},
    resize(id,cols,rows){send(connection,{op:'resize',id,cols,rows});},
    close(id){live.delete(id);send(connection,{op:'close',id});},
    async shutdown(){
      if(ready){
        await call('shutdown');
        connection?.destroy();
      }
      live.clear();
    },
    async closeAll(){if(ready)await call('end');live.clear();},
    async detach(){if(ready){live.clear();await call('detach');}}
  };
}
module.exports={persistentSessions};
