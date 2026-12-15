const { app, BrowserWindow, WebContentsView, dialog, ipcMain, protocol, session } = require('electron');
const { readFile } = require('node:fs/promises');
const { setImmediate: nextTurn } = require('node:timers/promises');
const path = require('node:path');
const { APP_URL, CSP, assetForURL } = require('./assets.cjs');
const { READINESS_SCRIPT, READY_MARKER, assertDesktopReady } = require('./readiness.cjs');
const { attachWorkspace } = require('./desktop-workspace.cjs');
const { createLocalPreview } = require('./local-preview.cjs');

protocol.registerSchemesAsPrivileged([
  { scheme: 'omux', privileges: { standard: true, secure: true, supportFetchAPI: true } }
]);

app.setName('Omux');
app.setAppUserModelId('in.co.omni-x.omux');
app.setPath('userData', process.env.OMUX_USER_DATA_DIR || path.join(app.getPath('appData'), 'Omux'));
let window;
let stopWorkspace;
let quitting = false;
let checkingQuit = false;
let sessionTray;
function keepSessions() {
  // Keep PTYs and scrollback in their original owner. No extra shell-control port.
  try {
    const { Tray, Menu } = require('electron');
    const restore = () => {
      if (!window || window.isDestroyed()) return;
      if (window.isMinimized()) window.restore();
      window.show();
      window.focus();
    };
    if (!sessionTray) {
      sessionTray = new Tray(path.join(__dirname,'omux-icon.png'));
      sessionTray.setToolTip('Omux · Sessions running');
      sessionTray.setContextMenu(Menu.buildFromTemplate([
        {label:'Open Omux',click:restore},
        {label:'End sessions and quit…',click:()=>void quit()}
      ]));
      sessionTray.on('click',restore);
    }
    // Some Linux desktops have no tray. Keep a taskbar entry there.
    if (process.platform === 'win32') window.hide();
    else window.minimize();
  } catch { window.minimize(); }
}
if (app.isPackaged && !process.env.OMUX_USER_DATA_DIR) {
  if (!app.requestSingleInstanceLock()) app.exit(0);
  else {
    if (!process.windowsStore) app.setAsDefaultProtocolClient('app.omux.desktop');
    app.on('second-instance', (_event, argv) => {
      const uri = argv.find(value => value.startsWith('app.omux.desktop://auth/callback/'));
      if (uri) void stopWorkspace?.phone?.callback(uri);
      if (window?.isMinimized()) window.restore();
      if (window && !window.isVisible()) window.show();
      window?.focus();
    });
  }
}
let failing = false;
let startupTimer;

console.log('[Omux startup] Main process loaded. Waiting for Electron readiness.');
startupTimer = setTimeout(() => failStartup('Wait for desktop startup', new Error('No ready window after 20 seconds. Include the startup output in your bug report.')), 20_000);
startupTimer.unref();

function failStartup(step, error) {
  if (failing) return;
  failing = true;
  clearTimeout(startupTimer);
  const recovery = app.isPackaged ? 'Reinstall the desktop preview and try again.' : 'Run npm run build and npm start again.';
  const message = `${step}: ${error.message || String(error)}\n\n${recovery}`;
  console.error(`[Omux startup] ${message}`);
  dialog.showErrorBox('Omux could not start', message);
  void quit(1);
}

async function quit(exitCode = 0, installer, verify) {
  if (quitting || checkingQuit) return;
  // A quit during startup, before the pane list arrives, must not destroy
  // sessions left by the previous desktop process.
  let detach = !!stopWorkspace?.canDetach && !installer && !process.argv?.includes('--verify-preview');
  if (!exitCode && stopWorkspace?.phone) {
    checkingQuit = true;
    try {
      if ((installer || stopWorkspace.hasLive()) && !process.argv.includes('--verify-preview')) {
        const choice = await dialog.showMessageBox(window, {
          type: 'warning', message: installer ? 'Install the update and restart Omux?' : 'What should happen to running terminals?',
          detail: installer ? 'This ends running scripts, idle coding agents and phone connections.' :
            stopWorkspace.canDetach ? 'Choose Quit and keep sessions to leave shells and coding agents running locally. Phone access stops. Reopen Omux to reconnect.' : 'Keep sessions running retains scripts, agents and phone access in the background. Reopen Omux to resume. Ending sessions stops them all.',
          buttons: installer ? ['Keep open','Install and restart'] : ['Cancel','End sessions and quit',stopWorkspace.canDetach ? 'Quit and keep sessions' : 'Keep sessions running'], defaultId: 0, cancelId: 0
        });
        if (!installer && choice.response === 2) {
          if (stopWorkspace.canDetach) detach = true;
          else {
            await stopWorkspace.phone.finish();
            keepSessions();
            return;
          }
        } else if (choice.response === 1) detach = false;
        else return;
      }
      await stopWorkspace.phone.finish();
    } catch {
      if (installer) throw Error('Could not save your session. Retry before installing.');
      const choice = await dialog.showMessageBox(window, {message:'Unable to save sign-in. Quit anyway?',
        buttons:['Cancel','Quit anyway'],defaultId:0,cancelId:0});
      if (choice.response !== 1) return;
    } finally { checkingQuit = false; }
  }
  if (installer) {
    checkingQuit = true;
    try {
      await verify();
      await require('./updates.cjs').launchInstaller(installer);
    }
    finally { checkingQuit = false; }
  }
  quitting = true;
  sessionTray?.destroy();
  if (stopWorkspace) {
    let timer;
    try {
      await Promise.race([
        stopWorkspace(detach),
        new Promise((_, reject) => {
          timer = setTimeout(() => reject(new Error('Terminals did not exit within 10 seconds.')), 10_000);
        })
      ]);
      // Let pending native exit callbacks run before Electron tears down Node.
      await nextTurn();
      console.log(detach ? '[Omux shutdown] Sessions detached.' : '[Omux shutdown] All terminals closed.');
    } catch (error) {
      console.error('[Omux shutdown]', error);
      exitCode = 1;
    } finally {
      clearTimeout(timer);
      stopWorkspace = undefined;
    }
  }
  if (exitCode) app.exit(exitCode);
  else app.quit();
}

async function openWindow() {
  console.log('[Omux startup] Electron ready. Configuring local assets.');
  session.defaultSession.setPermissionRequestHandler((_contents, _permission, callback) => callback(false));
  session.defaultSession.setPermissionCheckHandler(() => false);
  protocol.handle('omux', async request => {
    if (request.method !== 'GET') return new Response('Method not allowed', { status: 405 });
    const asset = assetForURL(request.url, __dirname);
    if (!asset) return new Response('Not found', { status: 404 });
    try {
      return new Response(await readFile(asset.file), {
        headers: { 'Content-Type': asset.type, 'Content-Security-Policy': CSP, 'X-Content-Type-Options': 'nosniff' }
      });
    } catch (error) {
      failStartup('Load bundled asset', error);
      return new Response('Bundled asset unavailable. Run npm run build.', { status: 500 });
    }
  });

  window = new BrowserWindow({
    title: 'Omux', width: 1120, height: 760, minWidth: 700, minHeight: 480,
    ...(process.platform === 'win32' ? {
      titleBarStyle: 'hidden',
      titleBarOverlay: { color: '#232323', symbolColor: '#eeeeee', height: 40 }
    } : {}),
    backgroundColor: '#111318', show: false, autoHideMenuBar: true,
    icon: path.join(__dirname, 'omux-icon.png'),
    webPreferences: {
      preload: path.join(__dirname, 'preload.cjs'),
      sandbox: true, contextIsolation: true, nodeIntegration: false,
      webSecurity: true, webviewTag: false
    }
  });
  console.log('[Omux startup] Desktop window created. Loading bundled page.');
  window.setMenu(null);
  window.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  window.webContents.on('will-navigate', event => event.preventDefault());
  window.webContents.on('will-redirect', event => event.preventDefault());
  const preview = createLocalPreview({ window, session, WebContentsView });
  let updates;
  if(app.isPackaged && !process.windowsStore && !require('../package.json').managed && !process.env.OMUX_USER_DATA_DIR) {
    const {Notification}=require('electron');
    updates=require('./updates.cjs').updater({
      folder:path.join(app.getPath('userData'),'updates'),version:app.getVersion(),
      platform:process.platform,key:require('../package.json').updateKey,
      install:(file,verify)=>quit(0,file,verify),
      notify(version){
        if(!Notification.isSupported())return;
        const note=new Notification({title:'Omux '+version+' is available',body:'Open Omux to review the update.'});
        note.on('click',()=>{window?.show();window?.focus();});
        note.show();
      }
    });
    void updates.run('check');
    setInterval(()=>updates.run('check'),21600000).unref();
  }
  stopWorkspace = attachWorkspace({
    sessionRuntime: app.isPackaged && ['win32','linux'].includes(process.platform) ? {
      node:path.join(process.resourcesPath,process.platform==='win32'?'omux-node.exe':'omux-node'),
      safeStorage:require('electron').safeStorage
    } : undefined, updates, ipcMain, dialog, window, userData: app.getPath('userData'), preview,
    phoneHost: ['win32','linux'].includes(process.platform) ? require('./phone-host.cjs').phoneHost : undefined });
  window.on('close', event => {
    if (!quitting && stopWorkspace?.phone) { event.preventDefault(); void quit(); }
  });
  window.webContents.on('preload-error', (_event, _file, error) => failStartup('Load preload', error));
  window.webContents.on('render-process-gone', (_event, details) => failStartup('Run renderer', new Error(details.reason)));
  window.on('closed', () => { window = null; });
  await window.loadURL(APP_URL);
  if (!failing && window && !window.isDestroyed()) {
    try {
      assertDesktopReady(await window.webContents.executeJavaScript(READINESS_SCRIPT), process.versions.electron, process.platform);
    } catch (error) {
      failStartup('Verify desktop contents', error);
      return;
    }
    if (failing || !window || window.isDestroyed()) return;
    window.show();
    window.focus();
    if (!window.isVisible()) {
      failStartup('Show desktop window', new Error('The native window is not visible.'));
      return;
    }
    clearTimeout(startupTimer);
    console.log('[Omux startup] Desktop page loaded; window shown.');
    console.log(READY_MARKER);
    if (process.env.OMUX_USER_DATA_DIR && process.argv.includes('--verify-preview')) {
      try {
        const localPreview = process.env.OMUX_VERIFY_RESTORE !== '1' &&
          await require('./local-preview-smoke.cjs').verifyLocalPreview(window);
        await require('./preview-smoke.cjs').verifyPreview(window, localPreview);
        window.close();
      } catch (error) {
        console.error('[Omux preview test]', error);
        await quit(1);
      }
    }
  }
}

app.whenReady().then(openWindow).catch(error => failStartup('Create desktop window', error));
app.on('window-all-closed', () => app.quit());
app.on('before-quit', event => {
  if (!stopWorkspace) return;
  event.preventDefault();
  void quit();
});
