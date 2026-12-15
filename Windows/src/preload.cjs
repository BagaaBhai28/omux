const { contextBridge, ipcRenderer } = require('electron');

function listen(channel, callback) {
  const handler = (_event, ...args) => callback(...args);
  ipcRenderer.on(channel, handler);
  return () => ipcRenderer.removeListener(channel, handler);
}

contextBridge.exposeInMainWorld('omux', Object.freeze({
  platform: process.platform,
  electronVersion: process.versions.electron,
  updates: (op, arg) => ipcRenderer.invoke("updates:action", op, arg),
  phone: (op, arg) => ipcRenderer.invoke('phone:action', op, arg),
  workspace: {
    copy: text => ipcRenderer.invoke('workspace:copy', text),
    choose: () => ipcRenderer.invoke('workspace:choose'),
    issues: (folder,state,page) => ipcRenderer.invoke('workspace:issues',folder,state,page),
    diff: (folder,staged) => ipcRenderer.invoke('workspace:diff',folder,staged),
    commands: folder => ipcRenderer.invoke('workspace:commands', folder),
    appearance: () => ipcRenderer.invoke('workspace:appearance'),
    branch: folder => ipcRenderer.invoke('workspace:branch',folder),
    load: () => ipcRenderer.invoke('workspace:read'),
    save: data => ipcRenderer.invoke('workspace:save', data),
    open: () => ipcRenderer.invoke('workspace:open')
  },
  preview: {
    open: address => ipcRenderer.invoke('preview:open', address),
    pick: () => ipcRenderer.invoke("preview:pick"),
    reload: () => ipcRenderer.invoke('preview:reload'),
    close: () => ipcRenderer.invoke('preview:close'),
    setBounds: rect => ipcRenderer.invoke('preview:bounds', rect),
    onStatus: callback => listen('preview:status', callback)
  },
  terminal: {
    wslProfiles: () => ipcRenderer.invoke('terminal:wsl-profiles'),
    start: options => ipcRenderer.invoke('terminal:start', options),
    write: (id, value) => ipcRenderer.invoke('terminal:write', id, value),
    resize: (id, cols, rows) => ipcRenderer.invoke('terminal:resize', id, cols, rows),
    runningCount: ids => ipcRenderer.invoke('terminal:running-count', ids),
    close: id => ipcRenderer.invoke('terminal:close', id),
    onOutput: callback => listen('terminal:output', callback),
    onExit: callback => listen('terminal:exit', callback)
  }
}));
