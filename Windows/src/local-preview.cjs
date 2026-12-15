const { randomUUID } = require('node:crypto');

const LOOPBACK_HOSTS = new Set(['localhost', '127.0.0.1', '[::1]']);
const LOOPBACK_SHORTHAND = /^(?:localhost|127\.0\.0\.1|\[::1\])(?::[0-9]+)?(?:[/?#]|$)/i;
const MAX_ADDRESS_LENGTH = 8192;
const PAGE_PROTOCOLS = new Set(['http:', 'https:']);
const REQUEST_PROTOCOLS = new Set(['http:', 'https:', 'ws:', 'wss:']);
const BLOCKED = 'This preview can only open pages on this computer.';

function loopbackURL(value, protocols = PAGE_PROTOCOLS) {
  if (typeof value !== 'string' || value.length > MAX_ADDRESS_LENGTH) return null;
  try {
    const url = new URL(value);
    if (protocols.has(url.protocol) && LOOPBACK_HOSTS.has(url.hostname) && !url.username && !url.password) return url;
  } catch { /* Incomplete address. */ }
  return null;
}

function submittedLoopbackURL(value) {
  if (typeof value !== 'string' || value.length > MAX_ADDRESS_LENGTH) return null;
  const address = value.trim();
  if (/^[0-9]{1,5}$/.test(address)) {
    const port = Number(address);
    return port > 0 ? loopbackURL('http://localhost:' + port) : null;
  }
  return loopbackURL(LOOPBACK_SHORTHAND.test(address) ? 'http://' + address : address);
}

function allowedRequest({ url, resourceType }) {
  if (resourceType === 'mainFrame' || resourceType === 'subFrame') return Boolean(loopbackURL(url));
  // Local dev servers can use WebSockets and in-memory assets for hot reload.
  if (url.startsWith('data:')) return true;
  if (url.startsWith('blob:')) return Boolean(loopbackURL(url.slice(5)));
  return Boolean(loopbackURL(url, REQUEST_PROTOCOLS));
}

function previewBounds(rect, [width, height]) {
  const { x, y, width: w, height: h } = rect ?? {};
  if (![x, y, w, h].every(Number.isFinite) || w <= 0 || h <= 0) return { x: 0, y: 0, width: 0, height: 0 };
  const left = Math.min(width, Math.max(0, Math.ceil(x)));
  const top = Math.min(height, Math.max(0, Math.ceil(y)));
  return { x: left, y: top, width: Math.max(0, Math.min(width, Math.floor(x + w)) - left),
    height: Math.max(0, Math.min(height, Math.floor(y + h)) - top) };
}

function createLocalPreview({ window, session, WebContentsView }) {
  const owner = window.webContents;
  let partition;
  let view;
  let bounds;
  let address;
  let state;
  let navigation = 0;

  function report(next, message = '') {
    state = next;
    if (!owner.isDestroyed()) owner.send('preview:status', { state, address, message });
  }

  function position() {
    if (!view || window.isDestroyed()) return;
    const rect = previewBounds(bounds, window.getContentSize());
    view.setBounds(rect);
    view.setVisible(state === 'ready' && rect.width > 0 && rect.height > 0);
  }

  function fail(message, next = 'error') {
    report(next, message);
    position();
  }

  function makeView() {
    if (!partition) {
      partition = session.fromPartition('omux-local-preview-' + randomUUID());
      partition.setPermissionCheckHandler(() => false);
      partition.setPermissionRequestHandler((_contents, _permission, callback) => callback(false));
      partition.webRequest.onBeforeRequest((request, callback) => {
        const allowed = allowedRequest(request);
        if (!allowed && request.resourceType === 'mainFrame' && request.webContentsId === view?.webContents.id) {
          fail(BLOCKED, 'blocked');
        }
        callback({ cancel: !allowed });
      });
      partition.on('will-download', event => {
        event.preventDefault();
        if (view && state === 'loading') fail('Downloads are unavailable in the local web preview.');
      });
    }
    const next = new WebContentsView({
      webPreferences: {
        session: partition, sandbox: true, contextIsolation: true, nodeIntegration: false,
        webSecurity: true, webviewTag: false, navigateOnDragDrop: false
      }
    });
    next.setVisible(false);
    window.contentView.addChildView(next);
    const contents = next.webContents;
    contents.setWindowOpenHandler(() => ({ action: 'deny' }));
    function rejectOffsite(event) {
      if (loopbackURL(event.url)) return;
      event.preventDefault();
      if (event.isMainFrame && view === next) fail(BLOCKED, 'blocked');
    }
    contents.on('will-frame-navigate', rejectOffsite);
    contents.on('will-redirect', rejectOffsite);
    contents.on('did-start-navigation', event => {
      if (view !== next || !event.isMainFrame || event.isSameDocument || !loopbackURL(event.url)) return;
      address = event.url;
      report('loading', 'Loading preview…');
      position();
    });
    contents.on('did-finish-load', () => {
      if (view !== next || state !== 'loading' || !loopbackURL(contents.getURL())) return;
      address = contents.getURL();
      report('ready');
      position();
    });
    contents.on('did-navigate-in-page', event => {
      if (view !== next || state !== 'ready' || !event.isMainFrame || !loopbackURL(event.url)) return;
      address = event.url;
      report('ready');
    });
    contents.on('did-fail-load', (_event, code, _description, _url, isMainFrame) => {
      if (view === next && isMainFrame && code !== -3 && state === 'loading') {
        fail('Could not load the preview. Check the local server and try Reload.');
      }
    });
    contents.on('render-process-gone', () => {
      if (view === next) fail('The preview stopped. Use Reload to reopen the page.');
    });
    return next;
  }

  function load(url) {
    const current = view ??= makeView();
    const request = ++navigation;
    address = url;
    report('loading', 'Loading preview…');
    position();
    void current.webContents.loadURL(url).catch(() => {
      if (current === view && request === navigation && state === 'loading') {
        fail('Could not load the preview. Check the local server and try Reload.');
      }
    });
  }

  function disposeView() {
    if (!view) return false;
    const current = view;
    view = undefined;
    address = undefined;
    if (!window.isDestroyed()) window.contentView.removeChildView(current);
    if (!current.webContents.isDestroyed()) current.webContents.close();
    return true;
  }
  window.once('closed', disposeView);
  owner.once('render-process-gone', disposeView);
  window.on('resize', position);
  return {
    open(value) {
      const url = submittedLoopbackURL(value);
      if (!url) throw new Error('Enter a local port such as 3000 or a URL such as https://localhost:8443.');
      load(url.href);
    },
    async pick() {
      const contents = view?.webContents;
      if (!contents || state !== 'ready' || !loopbackURL(contents.getURL())) return null;
      const generation = navigation;
      const script = await require('node:fs/promises').readFile(require('node:path').join(__dirname,'DesignPicker.txt'),'utf8');
      if (contents !== view?.webContents || generation !== navigation || !loopbackURL(contents.getURL())) return null;
      const result = await contents.executeJavaScriptInIsolatedWorld(1001, [{code:'(async()=>{'+script+'})()'}]);
      if (contents !== view?.webContents || generation !== navigation || !loopbackURL(contents.getURL())) return null;
      return typeof result === 'string' && result.length <= 32768 ? result : null;
    },
    reload() { if (address) load(address); },
    close() {
      if (disposeView() && !owner.isDestroyed()) owner.focus();
    },
    setBounds(rect) {
      bounds = rect;
      position();
    }
  };
}

module.exports = { allowedRequest, createLocalPreview, loopbackURL, previewBounds, submittedLoopbackURL };
