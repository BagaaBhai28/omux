const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const vm = require('node:vm');
const { EventEmitter, once } = require('node:events');
const { spawnSync } = require('node:child_process');
const { test } = require('node:test');
const { APP_URL, assetForURL } = require('../src/assets.cjs');
const { bundleFiles } = require('../scripts/bundle.cjs');
const { nsisArguments } = require('../scripts/package-windows.cjs');
const root = path.resolve(__dirname, '..');

test('NSIS receives a payload wildcard with the compiler host path separator', () => {
  const args = { manifest: 'uninstall.nsh', output: 'setup.exe', version: '0.1.0-preview.1' };
  const script = fs.readFileSync(path.join(root, 'installer/omux.nsi'), 'utf8');
  assert.match(script, /^\s*File \/r "\$\{PAYLOAD_FILES\}"$/m);
  assert.equal(nsisArguments({ ...args, payload: 'D:\\a\\Omux Build\\payload' }, 'win32')[0],
    '/DPAYLOAD_FILES=D:\\a\\Omux Build\\payload\\*');
  assert.equal(nsisArguments({ ...args, payload: '/tmp/Omux Build/payload' }, 'darwin')[0],
    '-DPAYLOAD_FILES=/tmp/Omux Build/payload/*');
});

function fixture(t) {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), 'omux scaffold '));
  t.after(() => fs.rmSync(temporary, { recursive: true, force: true }));
  const project = path.join(temporary, 'project with spaces é');
  const windows = path.join(project, 'Windows');
  fs.mkdirSync(windows, { recursive: true });
  fs.mkdirSync(path.join(windows, 'scripts'));
  for (const name of ['build.cjs', 'bundle.cjs']) {
    fs.copyFileSync(path.join(root, 'scripts', name), path.join(windows, 'scripts', name));
  }
  const copied = bundleFiles(windows);
  const artwork = copied['omux-icon.png'];
  for (const [name, source] of Object.entries(bundleFiles(root))) {
    fs.mkdirSync(path.dirname(copied[name]), { recursive: true });
    fs.copyFileSync(source, copied[name]);
  }
  return { windows, artwork };
}

function build(windows) {
  // Run outside the package directory to catch accidental cwd dependencies.
  return spawnSync(process.execPath, [path.join(windows, 'scripts/build.cjs')], {
    cwd: os.tmpdir(), encoding: 'utf8', windowsHide: true
  });
}

test('build emits the actual local assets in a checkout with spaces and Unicode', t => {
  const { windows } = fixture(t);
  const result = build(windows);
  assert.equal(result.status, 0, result.stderr);
  const files = bundleFiles(windows);
  const expected = Object.keys(files).sort();
  assert.deepEqual(fs.readdirSync(path.join(windows, 'dist')).sort(), expected);
  for (const name of expected) {
    assert.deepEqual(fs.readFileSync(path.join(windows, 'dist', name)), fs.readFileSync(files[name]));
  }
});

test('missing artwork fails the build and preserves the previous output', t => {
  const { windows, artwork } = fixture(t);
  assert.equal(build(windows).status, 0);
  const previous = fs.readFileSync(path.join(windows, 'dist/index.html'));
  fs.rmSync(artwork);
  const result = build(windows);
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /\[Omux build\] Failed:.*omux-icon\.png/);
  assert.deepEqual(fs.readFileSync(path.join(windows, 'dist/index.html')), previous);
});

test('invalid JavaScript fails before producing a build', t => {
  const { windows } = fixture(t);
  fs.writeFileSync(path.join(windows, 'src/main.cjs'), 'const broken = ;');
  const result = build(windows);
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /Check .*main\.cjs/);
  assert.equal(fs.existsSync(path.join(windows, 'dist')), false);
});

test('asset routing rejects network URLs and files outside the renderer allowlist', () => {
  assert.equal(assetForURL(APP_URL, root).file, path.join(root, 'index.html'));
  for (const url of [
    'https://app/index.html', 'file:///index.html', 'omux://other/index.html',
    'omux://app/main.cjs', 'omux://app/preload.cjs', 'omux://app/../package.json',
    'omux://app/%2e%2e/package.json', 'omux://user@app/index.html',
    'omux://app/index.html?file=main.cjs', 'not a URL'
  ]) assert.equal(assetForURL(url, root), null, url);
});

async function desktop(options = {}) {
  const events = {};
  const app = new EventEmitter();
  app.setName = name => { events.name = name; };
  app.setAppUserModelId = () => {};
  app.getPath = () => os.tmpdir();
  app.setPath = (name, value) => { events[name] = value; };
  app.whenReady = () => Promise.resolve();
  app.quit = () => {
    let prevented = false;
    app.emit('before-quit', { preventDefault() { prevented = true; } });
    if (!prevented) {
      events.quit = true;
      app.emit('quit');
    }
  };
  app.exit = code => { events.exit = code; app.emit('quit'); };
  class Window extends EventEmitter {
    constructor(configuration) {
      super(); events.configuration = configuration; events.window = this;
      this.webContents = new EventEmitter();
      this.webContents.setWindowOpenHandler = handler => { events.openWindow = handler; };
      this.webContents.executeJavaScript = async () => ({
        url: APP_URL, title: 'Omux', heading: 'Omux', status: 'Desktop preview ready.',
        runtime: 'Electron fixture', platform: options.platform || 'win32', electronVersion: 'fixture',
        logoLoaded: true, stylesLoaded: true, nodeExposed: false, ...options.readiness
      });
    }
    setMenu() {}
    async loadURL(url) {
      events.url = url;
      if (options.failLoad) throw new Error('fixture load failure');
      if (options.pendingLoad) await new Promise(() => {});
    }
    show() { events.shown = true; }
    hide() { events.shown = false; }
    minimize() { events.minimized = true; }
    isMinimized() { return events.minimized; }
    restore() { events.minimized = false; }
    focus() { events.focused = true; }
    isDestroyed() { return false; }
    isVisible() { return !options.stayHidden && !!events.shown; }
  }
  const electron = {
    app, BrowserWindow: Window,
    Tray: class extends EventEmitter {
      setToolTip() {}
      setContextMenu(menu) { events.trayMenu = menu; }
      destroy() { events.trayMenu = null; }
    },
    Menu: {buildFromTemplate: entries=>entries},
    dialog: { showMessageBox: async()=>({response:options.choice}), showErrorBox: (title, message) => { events.dialog = { title, message }; } },
    protocol: {
      registerSchemesAsPrivileged: schemes => { events.schemes = schemes; },
      handle: (_scheme, handler) => { events.resource = handler; }
    },
    session: { defaultSession: {
      setPermissionRequestHandler: handler => { events.permissionRequest = handler; },
      setPermissionCheckHandler: handler => { events.permissionCheck = handler; }
    } }
  };
  vm.runInNewContext(fs.readFileSync(path.join(root, 'src/main.cjs'), 'utf8'), {
    require: name => {
      if (name === 'electron') return electron;
      if (name === './assets.cjs') return require('../src/assets.cjs');
      if (name === './readiness.cjs') return require('../src/readiness.cjs');
      if (name === './phone-host.cjs') return require('../src/phone-host.cjs');
      if (name === './desktop-workspace.cjs') return { attachWorkspace: () => options.stopWorkspace };
      if (name === './local-preview.cjs') return require('../src/local-preview.cjs');
      if (name === 'node:fs/promises' && options.failResource) {
        return { readFile: async () => { throw new Error('fixture missing asset'); } };
      }
      return require(name);
    },
    __dirname: path.join(root, 'dist'), Response, console: { error() {}, log() {} },
    process: { env: {}, platform:options.platform, argv:[], versions: { electron: 'fixture' } },
    setTimeout: callback => { events.timeout = callback; return { unref() {} }; },
    clearTimeout: () => { events.timeoutCleared = true; }
  });
  await new Promise(resolve => setImmediate(resolve));
  return { app, events };
}

test('desktop boundary isolates the renderer and denies navigation and permissions', async () => {
  const { app, events } = await desktop();
  assert.equal(events.url, APP_URL);
  assert.equal(events.shown, true);
  assert.equal(events.focused, true);
  assert.equal(events.timeoutCleared, true);
  const preferences = events.configuration.webPreferences;
  assert.equal(preferences.sandbox, true);
  assert.equal(preferences.contextIsolation, true);
  assert.equal(preferences.nodeIntegration, false);
  assert.equal(preferences.webSecurity, true);
  assert.equal(preferences.webviewTag, false);
  assert.equal(events.openWindow().action, 'deny');
  assert.equal(events.permissionCheck(), false);
  events.permissionRequest(null, 'clipboard-read', allowed => assert.equal(allowed, false));
  for (const name of ['will-navigate', 'will-redirect']) {
    let prevented = false;
    events.window.webContents.emit(name, { preventDefault() { prevented = true; } });
    assert.equal(prevented, true);
  }
  assert.equal((await events.resource({ method: 'GET', url: 'omux://app/main.cjs' })).status, 404);
  assert.equal((await events.resource({ method: 'POST', url: APP_URL })).status, 405);
  app.emit('window-all-closed');
  assert.equal(events.quit, true);
});

test('desktop defers repeated quit requests until the terminals exit', async () => {
  const { promise, resolve } = Promise.withResolvers();
  let stops = 0;
  const { app, events } = await desktop({ stopWorkspace: () => { stops++; return promise; } });
  const quitting = once(app, 'quit');
  app.emit('window-all-closed');
  app.quit();
  assert.equal(stops, 1);
  assert.equal(events.quit, undefined);
  resolve();
  await quitting;
  assert.equal(events.quit, true);
  assert.equal(events.exit, undefined);
});

test('desktop reports a failed shutdown if terminal exits do not arrive', async () => {
  const { app, events } = await desktop({ stopWorkspace: () => new Promise(() => {}) });
  const quitting = once(app, 'quit');
  app.quit();
  events.timeout();
  await quitting;
  assert.equal(events.exit, 1);
  assert.equal(events.quit, undefined);
});

test('page startup failure names the failed step and exits unsuccessfully', async () => {
  const { events } = await desktop({ failLoad: true });
  assert.equal(events.shown, undefined);
  assert.equal(events.exit, 1);
  assert.match(events.dialog.message, /Create desktop window: fixture load failure/);
});

test('a loaded page with a failed renderer is rejected before showing the window', async () => {
  const { events } = await desktop({ readiness: { status: 'Starting the desktop preview…' } });
  assert.equal(events.exit, 1);
  assert.equal(events.shown, undefined);
  assert.match(events.dialog.message, /Verify desktop contents:.*status/);
});

test('a native window that remains hidden is not reported ready', async () => {
  const { events } = await desktop({ stayHidden: true });
  assert.equal(events.exit, 1);
  assert.match(events.dialog.message, /Show desktop window:.*not visible/);
});

test('preload failure is visible and does not leave an apparently healthy app', async () => {
  const { events } = await desktop();
  events.window.webContents.emit('preload-error', {}, 'preload.cjs', new Error('fixture preload failure'));
  assert.equal(events.exit, 1);
  assert.match(events.dialog.message, /Load preload: fixture preload failure/);
});

test('missing bundled resources produce an actionable fatal error', async () => {
  const { events } = await desktop({ failResource: true });
  const response = await events.resource({ method: 'GET', url: 'omux://app/styles.css' });
  assert.equal(response.status, 500);
  assert.equal(events.exit, 1);
  assert.match(events.dialog.message, /Load bundled asset: fixture missing asset/);
});

test('preload exposes fixed workspace, terminal, and preview operations', () => {
  let bridge;
  const calls = [];
  vm.runInNewContext(fs.readFileSync(path.join(root, 'src/preload.cjs'), 'utf8'), {
    require: name => {
      assert.equal(name, 'electron');
      return {
        contextBridge: { exposeInMainWorld(name, value) { bridge = { name, value }; } },
        ipcRenderer: { invoke: (...args) => calls.push(args) }
      };
    },
    process: { platform: 'win32', versions: { electron: 'fixture' } }
  });
  assert.equal(bridge.name, 'omux');
  assert.deepEqual(Object.keys(bridge.value).sort(), ['electronVersion', 'phone', 'platform', 'preview', 'terminal', 'updates', 'workspace']);
  bridge.value.terminal.write('fixture', 'echo hello');
  assert.deepEqual(calls, [['terminal:write', 'fixture', 'echo hello']]);
  bridge.value.terminal.runningCount(['terminal']);
  assert.deepEqual(calls.at(-1), ['terminal:running-count', ['terminal']]);
  bridge.value.preview.open('http://localhost:3000');
  assert.deepEqual(calls.at(-1), ['preview:open', 'http://localhost:3000']);
  assert.equal(Object.isFrozen(bridge.value), true);
});

test('a stalled page load fails visibly instead of waiting forever with a hidden window', async () => {
  const { events } = await desktop({ pendingLoad: true });
  assert.equal(events.shown, undefined);
  events.timeout();
  assert.equal(events.exit, 1);
  assert.match(events.dialog.message, /No ready window after 20 seconds/);
});

test('launcher requests a visible desktop process and removes inherited Node mode', () => {
  let options;
  const child = new EventEmitter();
  const environment = { ELECTRON_RUN_AS_NODE: '1', PATH: 'fixture' };
  vm.runInNewContext(fs.readFileSync(path.join(root, 'scripts/start.cjs'), 'utf8'), {
    __dirname: path.join(root, 'scripts'),
    require: name => {
      if (name === 'electron') return 'fixture-electron.exe';
      if (name === 'node:fs') return { existsSync: () => true };
      if (name === './bundle.cjs') return require('../scripts/bundle.cjs');
      if (name === 'node:child_process') return { spawn: (_file, _args, value) => { options = value; return child; } };
      return require(name);
    },
    process: { platform: 'win32', arch: 'x64', env: environment },
    console: { log() {}, error() {} }
  });
  assert.equal(options.windowsHide, false);
  assert.equal(options.env.ELECTRON_RUN_AS_NODE, undefined);
  assert.equal(options.env.PATH, 'fixture');
  assert.equal(environment.ELECTRON_RUN_AS_NODE, '1');
});

for(const platform of ['win32','linux'])test(platform+' keeps the shell owner and restores via tray', async()=>{
  let ended=false, saved=false;
  const stopWorkspace=async()=>{ended=true;};
  stopWorkspace.hasLive=()=>true;
  stopWorkspace.phone={finish:async()=>{saved=true;}};
  const {events}=await desktop({stopWorkspace,platform,choice:2});
  events.window.emit('close',{preventDefault(){}});
  await new Promise(resolve=>setImmediate(resolve));
  assert.equal(saved,true,JSON.stringify(events.dialog));
  assert.equal(ended,false);
  if(platform==='win32')assert.equal(events.shown,false);
  else assert.equal(events.minimized,true);
  events.trayMenu[0].click();
  assert.equal(events.shown,true);
  assert.equal(!!events.minimized,false);
  assert.equal(ended,false);
});

for (const platform of ['win32','linux']) {
  for (const [choice,expected] of [[0,undefined],[1,false],[2,true]]) {
    test(platform+' packaged quit choice '+choice+' preserves the selected terminal policy',async()=>{
      let detached;
      const stopWorkspace=async keep=>{detached=keep;};
      stopWorkspace.canDetach=true;
      stopWorkspace.hasLive=()=>true;
      stopWorkspace.phone={finish:async()=>{}};
      const {events,app}=await desktop({stopWorkspace,platform,choice});
      app.quit();
      await new Promise(resolve=>setImmediate(resolve));
      await new Promise(resolve=>setImmediate(resolve));
      assert.equal(detached,expected);
      assert.equal(!!events.quit,choice!==0);
      assert.equal(events.trayMenu,undefined);
    });
  }
}
