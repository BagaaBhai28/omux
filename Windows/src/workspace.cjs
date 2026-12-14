const { randomUUID } = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const { wslDistribution } = require('./wsl.cjs');

const MAX_PANES = 16;
const MAX_LAYOUT_BYTES = 64 * 1024;
const isID = value => typeof value === 'string' && /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(value);
const LOCAL_PROFILES = new Set(['powershell', 'windows-powershell', 'cmd']);
const isProfile = value => LOCAL_PROFILES.has(value) || wslDistribution(value) !== null;

function freshWorkspace(folder = null) {
  const tab = { id: randomUUID(), tree: { id: randomUUID(), profile: 'powershell' } };
  tab.active = tab.tree.id;
  return { version: 1, folder, active: tab.id, tabs: [tab] };
}

function validateWorkspace(data, folder) {
  if (data?.version !== 1 || !Array.isArray(data.tabs) || !data.tabs.length || data.tabs.length > MAX_PANES) {
    throw new Error('Invalid workspace layout.');
  }
  const ids = new Set();
  let count = 0;
  function visitID(id) {
    if (!isID(id) || ids.has(id)) throw new Error('Invalid workspace ID.');
    ids.add(id);
    return id;
  }
  function visitTree(node, panes, depth) {
    if (!node || depth >= MAX_PANES) throw new Error('Invalid pane tree.');
    if (node.axis === 'columns' || node.axis === 'rows') {
      if (!Number.isFinite(node.ratio) || node.ratio < 0.15 || node.ratio > 0.85) throw new Error('Invalid split size.');
      return {
        axis: node.axis, ratio: node.ratio,
        first: visitTree(node.first, panes, depth + 1), second: visitTree(node.second, panes, depth + 1)
      };
    }
    if (!isProfile(node.profile) || ++count > MAX_PANES) throw new Error('Invalid terminal pane.');
    const id = visitID(node.id);
    panes.add(id);
    return { id, profile: node.profile };
  }
  const tabs = data.tabs.map(tab => {
    const panes = new Set();
    const id = visitID(tab?.id);
    const tree = visitTree(tab.tree, panes, 0);
    return { id, tree, active: panes.has(tab.active) ? tab.active : panes.values().next().value };
  });
  return { version: 1, folder, active: tabs.some(tab => tab.id === data.active) ? data.active : tabs[0].id, tabs };
}

function prepareLayout(data) {
  const folder = typeof data?.folder === 'string' && path.isAbsolute(data.folder) ? data.folder : null;
  const workspace = validateWorkspace(data, folder);
  const contents = JSON.stringify(workspace);
  if (Buffer.byteLength(contents) > MAX_LAYOUT_BYTES) throw new Error('Workspace layout is too large.');
  return { workspace, contents };
}

function readWorkspace(file) {
  try {
    const stats = fs.statSync(file);
    if (!stats.isFile() || stats.size > MAX_LAYOUT_BYTES) return { missing: false };
    const contents = fs.readFileSync(file);
    if (contents.length > MAX_LAYOUT_BYTES) return { missing: false };
    return prepareLayout(JSON.parse(contents.toString('utf8')));
  } catch (error) {
    return { missing: error.code === 'ENOENT' };
  }
}

function loadWorkspace(file) {
  const current = readWorkspace(file);
  if (current.workspace) return { workspace: current.workspace, recovery: null };
  const backup = readWorkspace(`${file}.bak`);
  if (backup.workspace) return { workspace: backup.workspace, recovery: 'backup' };
  return { workspace: freshWorkspace(), recovery: current.missing && backup.missing ? null : 'fresh' };
}

function writeWorkspace(file, contents) {
  const temporary = `${file}.${randomUUID()}.tmp`;
  try {
    fs.writeFileSync(temporary, contents, { mode: 0o600, flag: 'wx' });
    fs.renameSync(temporary, file);
  } finally {
    fs.rmSync(temporary, { force: true });
  }
}

function saveWorkspace(file, data) {
  const { workspace, contents } = prepareLayout(data);
  const previous = readWorkspace(file).contents;
  fs.mkdirSync(path.dirname(file), { recursive: true });
  if (previous) writeWorkspace(`${file}.bak`, previous);
  writeWorkspace(file, contents);
  return workspace;
}

module.exports = { MAX_PANES, isID, isProfile, freshWorkspace, validateWorkspace, loadWorkspace, saveWorkspace };
