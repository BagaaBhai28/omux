const assert = require('node:assert/strict');
const { createServer } = require('node:http');
const { once } = require('node:events');
const { setTimeout: delay } = require('node:timers/promises');

async function waitFor(window, state) {
  await window.webContents.executeJavaScript(`(async () => {
    const status = document.querySelector('#preview-status');
    const until = Date.now() + 10_000;
    while (Date.now() < until) {
      if (status.dataset.state === ${JSON.stringify(state)}) return;
      await new Promise(resolve => setTimeout(resolve, 50));
    }
    throw new Error('Expected preview state ' + ${JSON.stringify(state)} + ', saw ' +
      status.dataset.state + '. ' + status.textContent);
  })()`);
}

async function submit(window, url) {
  await window.webContents.executeJavaScript(`(() => {
    document.querySelector('#preview-url').value = ${JSON.stringify(url)};
    document.querySelector('#preview-address').requestSubmit();
  })()`);
}

async function verifyLocalPreview(window) {
  const originalChildren = new Set(window.contentView.children);
  let server;
  async function start(port = 0, marker = 'first') {
    server = createServer((request, response) => {
      if (request.url === '/external') {
        response.writeHead(302, { Location: 'https://example.invalid/' }).end();
      } else {
        response.writeHead(200, { 'Content-Type': 'text/html', 'Cache-Control': 'no-store' })
          .end('<!doctype html><h1 id="probe">' + marker + '</h1>');
      }
    });
    server.listen(port, '127.0.0.1');
    await once(server, 'listening');
    return server.address().port;
  }
  async function stop() {
    if (!server?.listening) return;
    const closed = once(server, 'close');
    server.close();
    server.closeAllConnections();
    await closed;
  }

  try {
    const port = await start();
    await window.webContents.executeJavaScript("document.querySelector('#show-preview').click()");
    await submit(window, String(port));
    await waitFor(window, 'ready');
    assert.equal(await window.webContents.executeJavaScript("document.querySelector('#preview-url').value"),
      'http://localhost:' + port + '/', 'A port by itself opens and displays the normalized localhost URL.');
    const view = window.contentView.children.find(child => !originalChildren.has(child));
    assert.ok(view?.webContents, 'The native window has a separate preview view.');
    const surface = await window.webContents.executeJavaScript(`(() => {
      const panes = document.querySelector('#panes').getBoundingClientRect();
      const preview = document.querySelector('#preview-surface').getBoundingClientRect();
      return { besideTerminal: panes.right <= preview.left, width: preview.width, left: preview.left };
    })()`);
    assert.ok(surface.besideTerminal && surface.width > 0, 'The preview is beside the terminal.');
    // The page can finish loading before the renderer reports its first surface bounds.
    const visibleInPane = () => view.getVisible() && view.getBounds().x >= Math.floor(surface.left);
    const boundsDeadline = Date.now() + 5_000;
    while (!visibleInPane() && Date.now() < boundsDeadline) await delay(50);
    assert.ok(visibleInPane(), 'The native view is visible in the preview area.');
    assert.notEqual(view.webContents.session, window.webContents.session, 'The preview uses a separate session.');
    const isolated = await view.webContents.executeJavaScript(`({
      page: document.querySelector('#probe')?.textContent,
      bridge: typeof window.omux,
      require: typeof window.require,
      process: typeof window.process
    })`);
    assert.deepEqual(isolated, { page: 'first', bridge: 'undefined', require: 'undefined', process: 'undefined' });

    await stop();
    await window.webContents.executeJavaScript("document.querySelector('#reload-preview').click()");
    await waitFor(window, 'error');
    assert.equal(view.getVisible(), false, 'The failed page leaves the app retry controls visible.');
    await start(port, 'restarted');
    await window.webContents.executeJavaScript("document.querySelector('#reload-preview').click()");
    await waitFor(window, 'ready');
    assert.equal(await view.webContents.executeJavaScript("document.querySelector('#probe').textContent"), 'restarted');

    await submit(window, 'http://127.0.0.1:' + port + '/external');
    await waitFor(window, 'blocked');
    assert.equal(view.getVisible(), false, 'A blocked redirect is never shown.');
    await submit(window, 'http://127.0.0.1:' + port);
    await waitFor(window, 'ready');
    assert.match(view.webContents.getURL(), /^http:\/\/127\.0\.0\.1:/);
    view.webContents.focus();
    await window.webContents.executeJavaScript(`(async () => {
      document.querySelector('#close-preview').click();
      for (let attempt = 0; attempt < 50; attempt++) {
        if (document.querySelector('#local-preview').hidden && document.activeElement?.id === 'show-preview') return;
        await new Promise(resolve => setTimeout(resolve, 50));
      }
      throw new Error('Preview did not close and return focus to its launcher.');
    })()`);
    assert.equal(window.contentView.children.some(child => !originalChildren.has(child)), false, 'The preview view is detached after Close.');
    console.log('[Omux web preview test] PASS loopback, reload, redirect, isolation, and close.');
    return true;
  } finally {
    await stop();
  }
}

module.exports = { verifyLocalPreview };
