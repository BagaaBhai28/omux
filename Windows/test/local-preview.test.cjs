const assert = require('node:assert/strict');
const { EventEmitter } = require('node:events');
const { test } = require('node:test');
const { allowedRequest, createLocalPreview, loopbackURL, previewBounds, submittedLoopbackURL } = require('../src/local-preview.cjs');

test('preview accepts HTTP and HTTPS loopback addresses and keeps external navigation and requests out', () => {
  for (const address of ['http://localhost:3000/test', 'http://127.0.0.1:8000', 'https://[::1]:8443']) {
    assert.ok(loopbackURL(address), address);
  }
  for (const address of ['https://example.invalid', 'http://localhost.example.invalid', 'http://user:pass@localhost',
    'http://192.168.1.1', 'file:///project/index.html', 'data:text/html,hello', 'ws://localhost:3000', 'localhost:3000']) {
    assert.equal(loopbackURL(address), null, address);
  }
  assert.equal(allowedRequest({ url: 'ws://127.0.0.1:3000', resourceType: 'webSocket' }), true);
  assert.equal(allowedRequest({ url: 'wss://example.invalid', resourceType: 'webSocket' }), false);
  assert.equal(allowedRequest({ url: 'https://example.invalid/script.js', resourceType: 'script' }), false);
  assert.equal(allowedRequest({ url: 'blob:http://localhost:3000/id', resourceType: 'other' }), true);
  assert.equal(allowedRequest({ url: 'data:image/png;base64,', resourceType: 'image' }), true);
  assert.equal(allowedRequest({ url: 'data:text/html,hello', resourceType: 'subFrame' }), false);
});

test('submitted loopback shorthand defaults to HTTP and retains the port and URL components', () => {
  for (const [address, expected] of [
    ['localhost:3000', 'http://localhost:3000/'],
    [' 127.0.0.1:5173/path?q=1#section ', 'http://127.0.0.1:5173/path?q=1#section'],
    ['[::1]:8000/path', 'http://[::1]:8000/path'],
    ['https://localhost:8443/path?q=1#section', 'https://localhost:8443/path?q=1#section']
  ]) {
    assert.equal(submittedLoopbackURL(address)?.href, expected, address);
  }
  for (const address of [
    '', 'localhost:invalid', 'localhost:65536', '::1:3000', 'localhost.example.invalid:3000',
    'https://example.invalid', 'user:pass@localhost:3000', 'http://user:pass@localhost:3000'
  ]) {
    assert.equal(submittedLoopbackURL(address), null, address);
  }
});

test('a bare decimal port opens an HTTP address on localhost', () => {
  for (const [input, expected] of [
    ['3000', 'http://localhost:3000/'],
    [' 05173 ', 'http://localhost:5173/'],
    ['80', 'http://localhost/'],
    ['65535', 'http://localhost:65535/']
  ]) {
    assert.equal(submittedLoopbackURL(input)?.href, expected, input);
  }
  for (const input of ['0', '00000', '65536', '123456', '12.5', '3000/path']) {
    assert.equal(submittedLoopbackURL(input), null, input);
  }
});

test('native preview bounds stay within the host content area', () => {
  assert.deepEqual(previewBounds({ x: 302.5, y: 85.5, width: 530, height: 500 }, [700, 500]),
    { x: 303, y: 86, width: 397, height: 414 });
  assert.deepEqual(previewBounds({ x: -5, y: -6, width: 20, height: 20 }, [700, 500]),
    { x: 0, y: 0, width: 15, height: 14 });
  assert.equal(previewBounds({ x: 0, y: 0, width: Infinity, height: 500 }, [700, 500]).width, 0);
});

test('the view uses an isolated session and closes cleanly after retry and a blocked redirect', () => {
  const events = [];
  const children = new Set();
  let focusCount = 0;
  const owner = Object.assign(new EventEmitter(), {
    send: (...args) => events.push(args), isDestroyed: () => false, focus: () => { focusCount++; }
  });
  const window = Object.assign(new EventEmitter(), {
    webContents: owner, isDestroyed: () => false, getContentSize: () => [700, 480],
    contentView: { addChildView: view => children.add(view), removeChildView: view => children.delete(view) }
  });
  const partition = Object.assign(new EventEmitter(), {
    setPermissionCheckHandler(handler) { this.canUsePermission = handler; },
    setPermissionRequestHandler(handler) { this.requestPermission = handler; },
    webRequest: { onBeforeRequest(handler) { this.check = handler; } }
  });
  class WebContentsView {
    constructor({ webPreferences }) {
      this.preferences = webPreferences;
      this.webContents = Object.assign(new EventEmitter(), {
        id: 20, isDestroyed: () => false, close() { this.closed = true; },
        async loadURL(url) { this.url = url; }, getURL() { return this.url; },
        setWindowOpenHandler(handler) { this.popup = handler; }
      });
    }
    setVisible(visible) { this.visible = visible; }
    setBounds(bounds) { this.bounds = bounds; }
  }
  const preview = createLocalPreview({ window, WebContentsView, session: { fromPartition(name) {
    assert.match(name, /^omux-local-preview-/);
    return partition;
  } } });
  assert.throws(() => preview.open('https://example.invalid'), /localhost/);
  assert.equal(children.size, 0);
  preview.setBounds({ x: 350, y: 95, width: 350, height: 380 });
  preview.open('localhost:3000');
  assert.equal(events.at(-1)[1].address, 'http://localhost:3000/');
  const [view] = children;
  const contents = view.webContents;
  assert.equal(view.preferences.session, partition);
  assert.equal(view.preferences.sandbox, true);
  assert.equal(view.preferences.contextIsolation, true);
  assert.equal(view.preferences.nodeIntegration, false);
  assert.equal(view.preferences.preload, undefined);
  assert.equal(partition.canUsePermission(), false);
  partition.requestPermission(null, 'notifications', allowed => assert.equal(allowed, false));
  assert.equal(contents.popup().action, 'deny');
  contents.emit('did-fail-load', {}, -102, 'ERR_CONNECTION_REFUSED', contents.getURL(), true);
  assert.equal(events.at(-1)[1].state, 'error');
  assert.equal(view.visible, false);
  preview.reload();
  contents.emit('did-finish-load');
  assert.equal(events.at(-1)[1].state, 'ready');
  assert.equal(view.visible, true);
  assert.equal(view.bounds.x, 350);

  let blocked = false;
  contents.emit('will-redirect', { url: 'https://example.invalid', isMainFrame: true, preventDefault() { blocked = true; } });
  assert.equal(blocked, true);
  assert.equal(events.at(-1)[1].state, 'blocked');
  contents.emit('did-fail-load', {}, -3, 'ERR_ABORTED', contents.getURL(), true);
  assert.equal(events.at(-1)[1].state, 'blocked');
  partition.webRequest.check({ url: 'https://example.invalid/a.js', resourceType: 'script' },
    result => assert.deepEqual(result, { cancel: true }));
  preview.close();
  assert.equal(children.size, 0);
  assert.equal(contents.closed, true);
  assert.equal(focusCount, 1);
  preview.open('http://localhost:3000/');
  window.emit('closed');
  assert.equal(children.size, 0);
  assert.equal(focusCount, 1);
});
