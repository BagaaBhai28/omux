// The standalone Node runtime provides OpenSSL's ECDHE-PSK suite, unavailable in Electron's Chromium TLS.
const tls = require('node:tls');
const crypto = require('node:crypto');
const net = require('node:net');
const cipher = 'ECDHE-PSK-CHACHA20-POLY1305';
const tunnels = new Set();
const identity = 'omux-mobile-v2';
const exporter = (socket, label, size) => socket.exportKeyingMaterial(size, 'EXPORTER-omux-' + label + '-v2', Buffer.alloc(0));

function listener(host, key, accept) {
  const sockets = new Set();
  const server = tls.createServer({
    minVersion: 'TLSv1.2', maxVersion: 'TLSv1.2', ciphers: cipher, handshakeTimeout: 8000,
    secureOptions: crypto.constants.SSL_OP_NO_TICKET,
    pskCallback: (_, name) => name === identity ? key : null
  }, socket => {
    if (socket.getCipher().name !== cipher || socket.isSessionReused()) return socket.destroy();
    socket.on('error', () => socket.destroy());
    socket.setNoDelay(true);
    socket.setTimeout(10000, () => socket.destroy());
    accept(socket);
  });
  server.maxConnections = 24;
  server.on('connection', raw => {
    sockets.add(raw);
    raw.once('close', () => sockets.delete(raw));
  });
  return new Promise((resolve, reject) => {
    server.on('error', reject);
    server.listen(0, host, () => resolve({
      port: server.address().port,
      stop() { server.close(); for (const s of sockets) s.destroy(); }
    }));
  });
}

function frames(socket, handle) {
  let pending = Buffer.alloc(0);
  let busy = false;
  async function data(chunk) {
    if (busy || pending.length + chunk.length > 1048576) return socket.destroy();
    pending = Buffer.concat([pending, chunk]);
    const end = pending.indexOf(10);
    if (end < 0) return;
    if (end !== pending.length - 1) return socket.destroy();
    busy = true;
    socket.pause();
    try {
      const request = JSON.parse(pending.toString());
      pending = Buffer.alloc(0);
      if (typeof request.id !== 'string' || request.id.length > 64) throw Error();
      const { tunnel, ...reply } = await handle(request);
      if (socket.destroyed) return tunnel?.destroy();
      const body = JSON.stringify({ ...reply, id: request.id });
      if (Buffer.byteLength(body) >= 1048576) throw Error();
      socket.write(body + '\n');
      if (tunnel) {
        socket.off('data', data);
        socket.setTimeout(0);
        socket.once('close', () => tunnel.destroy());
        tunnel.once('close', () => socket.end());
        socket.pipe(tunnel).pipe(socket);
      }
      busy = false;
      socket.resume();
    } catch { socket.destroy(); }
  }
  socket.on('data', data);
}

async function start(host, ask, event) {
  const invitation = crypto.randomBytes(32);
  const secret = crypto.randomBytes(32);
  let stopped = false, claimed = false, paired = false, device, invite;
  const stop = () => {
    stopped = true;
    device?.stop();
    invite?.stop();
    clearTimeout(timer);
  };
  const timer = setTimeout(() => { stop(); event({ expired: true }); }, 120000);
  invite = await listener(host, invitation, socket => {
    socket.setTimeout(120000);
    frames(socket, async request => {
      if (claimed || request.operation !== 'redeem') throw Error();
      const point = Buffer.from(request.bytes, 'base64');
      if (point.length !== 65 || point[0] !== 4) throw Error();
      const pub = crypto.createPublicKey({ format: 'jwk', key: {
        kty: 'EC', crv: 'P-256', x: point.subarray(1,33).toString('base64url'), y: point.subarray(33).toString('base64url')
      } });
      claimed = true;
      const code = String(exporter(socket, 'pairing-confirmation', 4).readUInt32BE() % 1000000).padStart(6, '0');
      const approval = await ask({ type: 'approve', code });
      if (!approval.ok || stopped || socket.destroyed) {
        stop(); event({ expired: true }); throw Error();
      }
      device = await listener(host, secret, peer => {
        let verified = false;
        let count = 0, since = Date.now();
        const connection = crypto.randomUUID();
        peer.on('close', () => event({ closed: connection }));
        frames(peer, async req => {
          if (Date.now() - since >= 1000) { count = 0; since = Date.now(); }
          if (++count > 64 || stopped) throw Error();
          if (!verified) {
            if (req.operation !== 'authenticate' ||
                !crypto.verify('sha256', exporter(peer, 'device-proof', 32), pub, Buffer.from(req.bytes, 'base64'))) throw Error();
            verified = true;
            peer.setTimeout(120000);
            if (!paired) {
              paired = true;
              clearTimeout(timer);
              invite.stop();
              event({ paired: true });
            }
            return { accepted: true, viewOnly: approval.viewOnly };
          }
          if (approval.viewOnly && !['list','screen','reviewSnapshot'].includes(req.operation)) return { error: 'View-only access' };
          const response = await ask({ type: 'request', connection, request: req });
          if (!response.forward) return response;
          const { port, address } = response.forward;
          if (!['127.0.0.1','::1'].includes(address) || !Number.isInteger(port)) throw Error();
          return new Promise(resolve => {
            tunnels.add(peer);
            peer.once('close', () => tunnels.delete(peer));
            const tunnel = net.connect(port, address, () => {
              tunnel.setTimeout(0);
              resolve({ tunnel });
            });
            tunnel.setTimeout(3000, () => tunnel.destroy(new Error()));
            tunnel.on('error', () => resolve({ error: 'Preview unavailable' }));
          });
        });
      });
      if (stopped) { device.stop(); throw Error(); }
      const route = await ask({ type: 'route', port: device.port });
      if (!route.ok || stopped) throw Error();
      return { pairingKey: secret.toString('base64'), pairingPort: device.port };
    });
  });
  return { port: invite.port, key: invitation.toString('base64url'), stop };
}

function timeoutFor(message) {
  if(message.type==='approve')return 120000;
  if(message.type==='request' && ['input','attachmentStart','pasteReceived'].includes(message.request?.operation))return 110000;
  return 8000;
}

if (require.main === module) {
  const waiting = new Map();
  process.on('disconnect', () => process.exit());
  process.on('message', ({ id, response, revoke }) => {
    if (revoke) for (const socket of tunnels) socket.destroy();
    else waiting.get(id)?.(response);
  });
  const ask = message => new Promise(resolve => {
    const id = crypto.randomUUID();
    const timer = setTimeout(() => waiting.get(id)?.({ error: 'Request expired' }), timeoutFor(message));
    waiting.set(id, result => { clearTimeout(timer); waiting.delete(id); resolve(result); });
    process.send({ id, ...message });
  });
  start(process.argv[2], ask, event => process.send(event))
    .then(({ port, key }) => process.send({ port, key })).catch(() => process.exit(1));
}
module.exports = { timeoutFor, start, cipher, identity, exporter };
