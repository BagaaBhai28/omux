const path = require('node:path');
const { APP_URL } = require('./assets.cjs');
const { freshWorkspace, loadWorkspace, saveWorkspace } = require('./workspace.cjs');
const { isDirectory, terminalSessions } = require('./terminal.cjs');

function attachWorkspace({ ipcMain, dialog, window, userData, preview }) {
  const owner = window.webContents;
  const terminals = terminalSessions(owner);
  const file = path.join(userData, 'workspace-v1.json');
  let { workspace, recovery } = loadWorkspace(file);
  let choosingFolder = false;
  let stopping = false;
  function stop() {
    stopping = true;
    return terminals.closeAll();
  }

  const handlers = {
    'preview:open': address => { if (!stopping) preview.open(address); },
    'preview:reload': () => { if (!stopping) preview.reload(); },
    'preview:close': () => preview.close(),
    'preview:bounds': rect => { if (!stopping) preview.setBounds(rect); },
    'workspace:read': () => recovery ? { ...workspace, recovery } : workspace,
    'workspace:save': data => {
      if (data?.folder !== workspace.folder) return;
      workspace = saveWorkspace(file, data);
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
        const unavailableFolder = 'That folder is unavailable. Choose another folder.';
        if (!folder || !isDirectory(folder)) throw new Error(unavailableFolder);
        if (folder === workspace.folder) return null;
        if (terminals.hasLive()) {
          const choice = await dialog.showMessageBox(window, {
            type: 'question', message: 'Open another project folder?',
            detail: 'Opening a different folder closes the current terminals.',
            buttons: ['Cancel', 'Open Folder'], cancelId: 0, defaultId: 0
          });
          if (choice.response !== 1 || stopping || owner.isDestroyed()) return null;
          if (!isDirectory(folder)) throw new Error(unavailableFolder);
        }
        const next = saveWorkspace(file, freshWorkspace(folder));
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
      return terminals.start(request, workspace.folder);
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
    stop();
    for (const channel of Object.keys(handlers)) ipcMain.removeHandler(channel);
  });
  owner.once('render-process-gone', stop);
  return stop;
}

module.exports = { attachWorkspace };
