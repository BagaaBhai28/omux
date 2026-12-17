const path = require('node:path');
const { APP_URL } = require('./assets.cjs');
const { freshWorkspace, loadWorkspace, saveWorkspace } = require('./workspace.cjs');
const { isDirectory, terminalSessions } = require('./terminal.cjs');

function attachWorkspace({ ipcMain, dialog, window, userData, preview, phoneHost, updates, sessionRuntime }) {
  const owner = window.webContents;
  const terminals = sessionRuntime
    ? require('./session-client.cjs').persistentSessions(owner,{userData,...sessionRuntime})
    : terminalSessions(owner);
  const file = path.join(userData, 'workspace-v1.json');
  let { workspace, recovery } = loadWorkspace(file);
  const phone = phoneHost?.({ window, dialog, userData, terminals, folder: id => terminals.directory(id) ?? workspace.folder ?? require('node:os').homedir() });
  stop.phone = phone;
  stop.hasLive = terminals.hasLive;
  let choosingFolder = false;
  let stopping = false;
  stop.canDetach = !!sessionRuntime;
  function stop(detach = false) {
    if (stopping) return;
    stopping = true;
    phone?.stop();
    if (!sessionRuntime) return terminals.closeAll();
    const previous = workspace.retained ?? [];
    const retained = detach ? [...previous, ...terminals.knownIDs()] : [];
    const stopHost = detach ? terminals.detach() : terminals.shutdown();
    if (!previous.length && !retained.length) return stopHost;
    return stopHost.finally(() => { workspace = saveWorkspace(file, { ...workspace, retained }); });
  }

  const permitted = new Set(workspace.tabs.map(tab => tab.folder).filter(Boolean));
  function checked(folder) {
    if (folder && !permitted.has(folder)) throw Error('Select this folder in the workspace picker.');
    return folder || workspace.folder;
  }
  const handlers = {
    'workspace:choose': async () => {
      if (choosingFolder || stopping) return null;
      choosingFolder = true;
      try {
        const { canceled,filePaths } = await dialog.showOpenDialog(window,{
          title:'Add project or worktree',properties:['openDirectory']
        });
        if(canceled || stopping || !isDirectory(filePaths[0])) return null;
        permitted.add(filePaths[0]);
        return filePaths[0];
      } finally { choosingFolder=false; }
    },
    'updates:action': (op, arg) => { if (!stopping) return updates?.run(op,arg); },
    'phone:action': (op, arg) => { if (!stopping) return phone?.action(op, arg); },
    'preview:open': address => { if (!stopping) preview.open(address); },
    'preview:pick': async () => {
      if (stopping) return;
      const result = await preview.pick();
      if (!result || stopping) return;
      const {response} = await dialog.showMessageBox(window, {
        title: 'Design Mode', message: 'Copy this selection to your clipboard?',
        detail: result, buttons: ['Cancel', 'Copy'], defaultId: 0, cancelId: 0
      });
      if (response === 1 && !stopping) require('electron').clipboard.writeText(result);
    },
    'preview:reload': () => { if (!stopping) preview.reload(); },
    'preview:close': () => preview.close(),
    'preview:bounds': rect => { if (!stopping) preview.setBounds(rect); },
    'workspace:copy': text => {
      if (typeof text === 'string' && text.length <= 16000000) require('electron').clipboard.writeText(text);
    },
    'workspace:issues': (folder,state,page) => require('./project-actions.cjs').issues(checked(folder),state,page),
    'workspace:diff': (folder,staged) => require('./project-actions.cjs').diff(checked(folder),staged),
    'workspace:commands': folder => require('./project-actions.cjs').commands(checked(folder)),
    'workspace:appearance': () => require('./project-actions.cjs').appearance(),
    'workspace:branch': async location => {
      const folder = checked(location) ?? require('node:os').homedir();
      const run = require('node:util').promisify(require('node:child_process').execFile);
      try {
        const { stdout } = await run('git', ['-C', folder, 'rev-parse', '--abbrev-ref', 'HEAD'],
          { timeout: 2500, windowsHide: true, maxBuffer: 4096 });
        const git = await run('git', ['-C', folder, 'rev-parse', '--path-format=absolute', '--git-common-dir'],
          { timeout: 2500, windowsHide: true, maxBuffer: 4096 });
        const common = git.stdout.trim();
        const repo = path.basename(common) === '.git' ? path.basename(path.dirname(common)) : path.basename(common, '.git');
        return { folder, repo, branch: stdout.trim() === 'HEAD' ? 'Detached HEAD' : stdout.trim() };
      } catch { return { folder, branch: '' }; }
    },
    'workspace:read': () => {
      const { retained = [], ...layout } = workspace;
      const data = recovery ? {...layout,recovery} : layout;
      if (!sessionRuntime) return data;
      return terminals.list().then(
        ids => ({ ...data, resume: [...new Set([...ids, ...retained])] }),
        () => retained.length ? { ...data, resume: retained } : data
      );
    },
    'workspace:save': data => {
      if (data?.folder !== workspace.folder) return;
      for (const tab of data.tabs) checked(tab.folder);
      workspace = saveWorkspace(file, { ...data, retained: workspace.retained });
    },
    'workspace:open': async () => {
      if (choosingFolder || stopping) return null;
      choosingFolder = true;
      try {
        const options = { title: 'Open Project Folder', properties: ['openDirectory'] };
        if (workspace.folder && isDirectory(workspace.folder)) options.defaultPath = workspace.folder;
        const { canceled, filePaths } = await dialog.showOpenDialog(window, options);
        if (canceled || stopping || owner.isDestroyed()) return null;
        const [folder] = filePaths;
        if (!folder || !isDirectory(folder)) throw new Error('That folder is unavailable. Choose another folder.');
        if (folder === workspace.folder) return null;
        if (terminals.hasLive()) {
          const choice = await dialog.showMessageBox(window, {
            type: 'question', message: 'Open another project folder?',
            detail: 'Opening a different folder closes the current terminals.',
            buttons: ['Cancel', 'Open Folder'], cancelId: 0, defaultId: 0
          });
          if (choice.response !== 1 || stopping || owner.isDestroyed()) return null;
        }
        const next = saveWorkspace(file, freshWorkspace(folder));
        phone?.reset();
        terminals.closeAll();
        workspace = next;
        recovery = null;
        return workspace;
      } finally {
        choosingFolder = false;
      }
    },
    'terminal:wsl-profiles': () => stopping ? [] : terminals.wslProfiles(),
    'terminal:start': request => {
      if (stopping) throw new Error('The workspace is closing.');
      return terminals.start(request, checked(request?.folder));
    },
    'terminal:write': (id, value) => terminals.write(id, value),
    'terminal:resize': (id, cols, rows) => terminals.resize(id, cols, rows),
    'terminal:close': id => terminals.close(id)
  };
  for (const [channel, handler] of Object.entries(handlers)) {
    ipcMain.handle(channel, (event, ...args) => {
      if (event.sender !== owner || event.senderFrame !== owner.mainFrame || event.senderFrame?.url !== APP_URL) {
        throw new Error('This window cannot access the workspace.');
      }
      return handler(...args);
    });
  }
  window.once('closed', () => {
    stop(!!sessionRuntime);
    for (const channel of Object.keys(handlers)) ipcMain.removeHandler(channel);
  });
  owner.once('render-process-gone', () => stop(!!sessionRuntime));
  return stop;
}

module.exports = { attachWorkspace };
