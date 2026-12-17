'use strict';
// Independent of Electron and mobile access. Never expose a TCP listener.
const net = require('node:net');
const crypto = require('node:crypto');
const {createInterface} = require('node:readline');
const {terminalSessions} = require('./terminal.cjs');
const {terminalHistory} = require('./terminal-replay.js');

const MISSING_SESSION = 'The previous shell is no longer running. Use Restart Shell to start a new one.';

const nonce = () => crypto.randomBytes(32).toString('hex');
function endpoint(secret, platform=process.platform) {
  const name = 'omux-' + crypto.createHash('sha256').update(secret).digest('hex').slice(0,40);
  return platform === 'win32' ? '\\\\.\\pipe\\' + name : '/tmp/' + name + '.sock';
}
function proof(secret, role, challenge) {
  return crypto.createHmac('sha256',secret).update(role+':'+challenge).digest('hex');
}
function send(socket, value) {
  if (!socket || socket.destroyed) return;
  if (socket.writableLength > 8388608) return socket.destroy();
  socket.write(JSON.stringify(value)+'\n');
}
function read(socket, callback) {
  socket.on('error',()=>socket.destroy());
  const lines=createInterface({input:socket,crlfDelay:Infinity});
  lines.on('error',()=>socket.destroy());
  lines.on('line',line=>{
    try { callback(JSON.parse(line)); } catch { socket.destroy(); }
  });
}
// Divide the replay budget equally. Copy trimmed tails so a short slice
// cannot keep an entire, potentially very large, output chunk alive.
const REPLAY_UNITS = 2 * 1024 * 1024;
function trimReplay(panes) {
  const limit = Math.min(262144, Math.floor(REPLAY_UNITS / panes.size));
  for (const pane of panes.values()) pane.history.trimTo(limit);

}

function serve(secret) {
  let client, idle;
  let hasAttached = false, closing = false;
  const panes = new Map();
  function stopIdleHost(){
    closing = true;
    server.close(async ()=>{
      await terminals.closeAll();
      // ConPTY can keep native handles alive after the last terminal exits.
      process.exit(0);
    });
  }
  function checkIdle(){
    clearTimeout(idle);
    if (closing || client || panes.size) return;
    // Give a newly launched helper time to receive its first connection.
    if (hasAttached && process.platform === 'win32') stopIdleHost();
    else idle=setTimeout(()=>server.close(),10000);
  }
  const terminals=terminalSessions({
    isDestroyed:()=>false,
    send(event,id,data){
      const pane=panes.get(id);
      if(!pane)return;
      if(event==='terminal:output'){
        pane.history.append(data);
        trimReplay(panes);
      }else{
        panes.delete(id);
        checkIdle();
      }
      if(client && pane.client===client)send(client,{event,id,data});
    }
  });
  async function handle(socket,msg){
    if(closing || socket!==client || socket.destroyed)return;
    const {op,id,request,folder,seq}=msg;
    const done=value=>send(socket,{seq,value});
    try {
      switch(op){
        case 'list': return done([...panes.keys()]);
        case 'start': {
          let pane=panes.get(id);
          if(pane){
            if(pane.folder!==folder || pane.profile!==request.profile)
              throw Error('This pane belongs to a different project or shell.');
            await pane.started;
            if(!terminals.running(id))throw Error(MISSING_SESSION);
            pane.client=socket;
            const snapshot=pane.history.snapshot();
            if(terminals.resize(id,request.cols,request.rows))pane.history.resize(request.cols,request.rows);
            return done({...pane.shell,...snapshot,resumed:true});
          }
          if(request.resumeOnly)throw Error(MISSING_SESSION);
          pane={folder,profile:request.profile,client:socket,history:terminalHistory(request.cols,request.rows)};
          panes.set(id,pane);
          try {
            pane.started=terminals.start({...request,id},folder);
            pane.shell=await pane.started;
            if(!pane.shell)throw Error('Terminal closed.');
            trimReplay(panes);
            return done(pane.shell);
          } catch(error){
            if(panes.get(id)===pane)panes.delete(id);
            checkIdle();
            throw error;
          }
        }
        case 'write': if(panes.get(id)?.client===socket)terminals.write(id,msg.data);return;
        case 'resize': {
          const pane=panes.get(id);
          if(pane?.client===socket && terminals.resize(id,msg.cols,msg.rows))pane.history.resize(msg.cols,msg.rows);
          return;
        }
        case 'close': panes.delete(id);terminals.close(id);return;
        case 'shutdown': {
          // A full quit is distinct from resetting the panes for another folder.
          closing=true;
          server.close();
          panes.clear();
          await terminals.closeAll();
          // A completed pipe write does not guarantee the desktop read the reply.
          // Let it close first, with a bound for unresponsive or older clients.
          if(socket.destroyed)process.exit(0);
          socket.once('close',()=>process.exit(0));
          setTimeout(()=>process.exit(0),5000).unref();
          return done(true);
        }
        case 'end': panes.clear();await terminals.closeAll();return done(true);
        case 'detach':
          client=null;
          for(const pane of panes.values())pane.client=null;
          checkIdle(true);
          done(true);
          socket.end();
          return;
        default: socket.destroy();
      }
    } catch(error){send(socket,{seq,error:error.message});}
  }
  const server=net.createServer(socket=>{
    const challenge=nonce();
    let authorized=false, hello;
    const deadline=setTimeout(()=>socket.destroy(),5000);
    let handshakeBytes=0;
    socket.on('data',chunk=>{
      if(!authorized && (handshakeBytes+=chunk.length)>2048)socket.destroy();
    });
    socket.on('close',()=>{
      clearTimeout(deadline);
      if(client===socket){
        client=null;
        for(const pane of panes.values())pane.client=null;
        checkIdle();
      }
    });
    read(socket,msg=>{
      // handle ignores late pane events without dropping the shutdown reply.
      if(authorized)return void handle(socket,msg);
      if(closing)return socket.destroy();
      if(!hello && /^[a-f0-9]{64}$/.test(msg.hello)){
        hello=msg.hello;
        return send(socket,{challenge,proof:proof(secret,'host',hello)});
      }
      if(!hello || msg.proof!==proof(secret,'desktop',challenge))
        return socket.destroy();
      if(client && !client.destroyed) {
        return socket.end(JSON.stringify({busy:true})+'\n');
      }
      authorized=true;
      hasAttached=true;
      client=socket;
      clearTimeout(deadline);
      checkIdle();
      send(socket,{ready:true});
    });
  });
  server.maxConnections=8;
  server.listen(endpoint(secret),()=>{
    checkIdle();
    process.send?.('ready',()=>process.disconnect());
  });
}
if(require.main===module)process.once('message',serve);
module.exports={nonce,endpoint,proof,send,read,trimReplay,REPLAY_UNITS,MISSING_SESSION};
