const assert = require('node:assert/strict');
const { randomUUID } = require('node:crypto');
const { EventEmitter } = require('node:events');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { createRequire } = require('node:module');
const { runInNewContext } = require('node:vm');
const { test } = require('node:test');
const { setImmediate: nextTurn } = require('node:timers/promises');
const { APP_URL } = require('../src/assets.cjs');
const { attachWorkspace } = require('../src/desktop-workspace.cjs');
const { resolveShell, terminalSessions } = require('../src/terminal.cjs');
const { createWSLProfiles } = require('../src/wsl.cjs');
const { freshWorkspace, validateWorkspace, loadWorkspace, saveWorkspace } = require('../src/workspace.cjs');

const resolveTestShell = profile => resolveShell(profile, {}, () => true);

function temporary(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'Omux test é '));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  return dir;
}

test('shell profiles use system paths and prefer PowerShell 7', () => {
  const env = { SystemRoot: 'C:\\Windows', ProgramFiles: 'C:\\Program Files' };
  assert.deepEqual(resolveShell('powershell', env, () => true), {
    name: 'PowerShell 7', file: 'C:\\Program Files\\PowerShell\\7\\pwsh.exe', args: ['-NoLogo']
  });
  assert.match(resolveShell('powershell', env, () => false).file, /WindowsPowerShell\\v1\.0\\powershell\.exe$/);
  assert.equal(resolveShell('cmd', env, () => true).file, 'C:\\Windows\\System32\\cmd.exe');
});

test('an unavailable Command Prompt reports how to retry and leaves the pane reusable', async t => {
  const folder = temporary(t);
  const systemRoot = { SystemRoot: 'D:/Windows' };
  const expected = path.win32.join('D:/Windows', 'System32', 'cmd.exe');
  let available = false;
  let terminal;
  let starts = 0;
  const sessions = terminalSessions({ isDestroyed: () => true }, {
    shell: profile => resolveShell(profile, systemRoot, file => available && file === expected),
    spawn(file, args, options) {
      starts++;
      if (!available) throw new Error('Failed to start PTY.');
      assert.equal(file, expected);
      assert.deepEqual(args, ['/d']);
      assert.equal(options.cwd, folder);
      terminal = { onExit(handler) { this.exit = handler; }, onData() {} };
      return terminal;
    }
  });
  const request = { id: randomUUID(), profile: 'cmd', cols: 80, rows: 24 };
  await assert.rejects(sessions.start(request, folder), /could not find cmd\.exe.*Restart Shell/);
  assert.equal(starts, 0);
  assert.equal(sessions.hasLive(), false);

  available = true;
  assert.deepEqual(await sessions.start(request, folder), { name: 'Command Prompt', notice: '' });
  assert.equal(starts, 1);
  terminal.exit({ exitCode: 0 });
  assert.equal(sessions.hasLive(), false);
});

test('the explicit Windows PowerShell profile persists and bypasses PowerShell 7', { skip: process.platform !== 'win32' }, t => {
  const folder = temporary(t);
  const file = path.join(folder, 'workspace.json');
  const workspace = freshWorkspace(folder);
  workspace.tabs[0].tree.profile = 'windows-powershell';
  const env = { SystemRoot: 'D:/Windows', ProgramFiles: 'D:/Program Files' };
  const shell = resolveShell(workspace.tabs[0].tree.profile, env, () => true);
  assert.deepEqual(shell, {
    name: 'Windows PowerShell',
    file: path.win32.join(env.SystemRoot, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe'),
    args: ['-NoLogo']
  });
  assert.equal(resolveShell('powershell', env, () => true).name, 'PowerShell 7');
  assert.equal(resolveShell('powershell', env, () => false).name, 'Windows PowerShell');
  saveWorkspace(file, workspace);
  assert.deepEqual(loadWorkspace(file), { workspace, recovery: null });
});

test('terminal sessions isolate output and input, coalesce resize, and close independently', async t => {
  const folder = temporary(t);
  const events = [];
  const processes = [];
  const owner = { isDestroyed: () => false, send: (...args) => events.push(args) };
  const session = terminalSessions(owner, {
    shell: resolveTestShell,
    spawn: (file, args, options) => {
      const calls = [];
      const terminal = {
        file, args, options, calls,
        onData: listener => { terminal.data = listener; },
        onExit: listener => { terminal.exit = listener; },
        write: input => calls.push(['write', input]),
        resize: (cols, rows) => calls.push(['resize', cols, rows]),
        kill: () => calls.push(['kill'])
      };
      processes.push(terminal);
      return terminal;
    }
  });
  const firstID = randomUUID();
  const secondID = randomUUID();
  await session.start({ id: firstID, profile: 'powershell', cols: 80, rows: 24 }, folder);
  await session.start({ id: secondID, profile: 'cmd', cols: 80, rows: 24 }, folder);
  const [first, second] = processes;
  assert.equal(first.options.cwd, folder);
  assert.equal(first.options.useConpty, true);
  assert.equal(first.options.useConptyDll, true);
  first.data('initial prompt');
  second.data('another prompt');
  session.write(secondID, 'echo test\r');
  session.resize(firstID, 100, 32);
  session.resize(firstID, 100, 32);
  session.resize(firstID, 0, 0);
  session.close(firstID);
  session.close(firstID);
  first.data('late output');
  session.write(firstID, 'ignored');
  second.exit({ exitCode: 7 });
  second.exit({ exitCode: 7 });
  first.exit({ exitCode: 1 });
  await session.closeAll();
  assert.deepEqual(first.calls, [['resize', 100, 32], ['kill']]);
  assert.deepEqual(second.calls, [['write', 'echo test\r']]);
  assert.deepEqual(events, [
    ['terminal:output', firstID, 'initial prompt'], ['terminal:output', secondID, 'another prompt'],
    ['terminal:exit', secondID, 7]
  ]);
  assert.equal(session.hasLive(), false);
});

test('workspace shutdown waits for all exits, including panes already closing', async t => {
  const ptys = [];
  const workspace = terminalSessions({
    isDestroyed: () => true,
    send: () => assert.fail('Shutdown must not send terminal events to a destroyed window.')
  }, {
    shell: resolveTestShell,
    spawn() {
      const pty = { kills: 0, kill() { this.kills++; }, onExit(fn) { this.exit = fn; }, onData() {} };
      ptys.push(pty);
      return pty;
    }
  });
  const folder = temporary(t);
  const firstID = randomUUID();
  await workspace.start({ id: firstID, profile: 'powershell', cols: 80, rows: 24 }, folder);
  await workspace.start({ id: randomUUID(), profile: 'cmd', cols: 80, rows: 24 }, folder);
  workspace.close(firstID);
  let finished = false;
  const shutdown = workspace.closeAll().then(() => { finished = true; });
  const repeated = workspace.closeAll();

  assert.deepEqual(ptys.map(pty => pty.kills), [1, 1]);
  await nextTurn();
  assert.equal(finished, false);
  ptys[1].exit({ exitCode: 1 });
  await nextTurn();
  assert.equal(finished, false);
  ptys[0].exit({ exitCode: 1 });
  await Promise.all([shutdown, repeated]);
  assert.equal(finished, true);
});

test('rejects a missing project and an unknown terminal profile before spawning', async t => {
  const root = temporary(t);
  const session = terminalSessions({}, { spawn: () => assert.fail('Unexpected shell launch') });
  const request = { id: randomUUID(), profile: 'powershell', cols: 80, rows: 24 };
  await assert.rejects(session.start(request, path.join(root, 'missing')), /project folder is unavailable/);
  await assert.rejects(session.start({ ...request, profile: 'foreign.exe' }, root), /Invalid terminal session/);
});

test('WSL discovers Unicode distribution names and passes the distro and project as separate arguments', async () => {
  const calls = [];
  const folder = 'D:\\Project files\\préview';
  const distro = 'Custom Linux é';
  const wsl = createWSLProfiles({
    env: { SystemRoot: 'D:\\Windows' },
    async run(file, args, options) {
      calls.push({ file, args, options });
      return { stdout: args[0] === '--list'
        ? Buffer.from(`\uFEFFUbuntu\r\n${distro}\r\nUbuntu\r\n`, 'utf16le')
        : Buffer.from('/mnt/d/Project files/préview\n') };
    }
  });
  const profiles = wsl.profiles();
  assert.equal(wsl.profiles(), profiles);
  assert.deepEqual(await profiles, ['Ubuntu', distro]);
  const shell = await wsl.shell(distro, folder, new AbortController().signal);
  assert.equal(calls[0].file, 'D:\\Windows\\System32\\wsl.exe');
  assert.deepEqual(calls[0].args, ['--list', '--quiet']);
  assert.equal(calls[0].options.timeout, 5_000);
  assert.deepEqual(calls[2].args.slice(0, 7), ['--distribution', distro, '--cd', '~', '--exec', '/bin/sh', '-c']);
  assert.equal(calls[2].args.at(-1), folder);
  assert.deepEqual(shell.args, ['--distribution', distro, '--cd', '/mnt/d/Project files/préview']);
  assert.equal(shell.notice, '');
});

test('WSL handles missing installations and falls back to Linux home if the project cannot be opened', async () => {
  const signal = new AbortController().signal;
  const missing = createWSLProfiles({ async run() { throw new Error('ENOENT'); } });
  assert.deepEqual(await missing.profiles(), []);
  await assert.rejects(missing.shell('Ubuntu', null, signal), /distribution is unavailable/);
  const empty = createWSLProfiles({ async run() { return { stdout: Buffer.alloc(0) }; } });
  assert.deepEqual(await empty.profiles(), []);

  const wsl = createWSLProfiles({ async run(_file, args) {
    if (args[0] === '--list') return { stdout: Buffer.from('Ubuntu\n') };
    throw new Error('wslpath failed');
  } });
  const home = await wsl.shell('Ubuntu', null, signal);
  assert.deepEqual(home.args, ['--distribution', 'Ubuntu', '--cd', '~']);
  assert.equal(home.notice, '');
  const fallback = await wsl.shell('Ubuntu', 'C:\\unavailable', signal);
  assert.deepEqual(fallback.args, home.args);
  assert.match(fallback.notice, /Linux home folder/);
});

test('a pending WSL launch leaves local shells available and cannot spawn after closing its pane', async t => {
  const { promise, resolve } = Promise.withResolvers();
  const spawned = [];
  let signal;
  let onExit;
  const folder = temporary(t);
  const terminal = terminalSessions({}, {
    shell: resolveTestShell,
    wsl: { shell(_name, _folder, value) { signal = value; return promise; } },
    spawn(file, args, options) {
      spawned.push({ file, args, options });
      return { onExit(callback) { onExit = callback; }, onData() {}, kill() {} };
    }
  });
  const id = randomUUID();
  const launch = terminal.start({ id, profile: 'wsl:Ubuntu', cols: 80, rows: 24 }, folder);
  await terminal.start({ id: randomUUID(), profile: 'cmd', cols: 80, rows: 24 }, folder);
  assert.match(spawned[0].file, /cmd\.exe$/i);
  terminal.close(id);
  assert.equal(signal.aborted, true);
  resolve({ file: 'wsl.exe', args: [] });
  assert.equal(await launch, null);
  assert.equal(spawned.length, 1);
  const shutdown = terminal.closeAll();
  onExit({ exitCode: 1 });
  await shutdown;
});

test('cancelling the close warning lets a pending WSL shell finish starting', async t => {
  const { promise, resolve } = Promise.withResolvers();
  let onExit;
  let signal;
  const terminal = terminalSessions({ isDestroyed: () => true }, {
    wsl: { shell(_name, _folder, value) { signal = value; return promise; } },
    spawn: () => ({ onExit(callback) { onExit = callback; }, onData() {}, kill() {} })
  });
  const id = randomUUID();
  const launch = terminal.start({ id, profile: 'wsl:Ubuntu', cols: 80, rows: 24 }, temporary(t));
  assert.equal(terminal.running(id), false);
  assert.equal(terminal.runningOrStarting(id), true);

  const renderer = fs.readFileSync(path.join(__dirname, '../src/renderer.js'), 'utf8');
  const start = renderer.indexOf('  async function confirmClose(');
  const end = renderer.indexOf('  function closeTab(', start);
  const tab = { tree: { id } };
  const heading = {};
  const dialog = {
    open: false,
    querySelector: () => heading,
    showModal() { this.open = true; },
    close(value) { this.open = false; this.returnValue = value; this.onclose(); }
  };
  const confirmClose = runInNewContext(`${renderer.slice(start, end)}\nconfirmClose`, {
    api: { terminal: { runningCount: ids => new Set(ids.filter(terminal.runningOrStarting)).size } },
    byId: () => dialog,
    document: { querySelector: () => dialog.open ? dialog : null },
    panes: new Map([[id, { session: id }]]),
    workspace: { tabs: [tab] },
    checkingTerminalClose: false,
    report: error => assert.fail(error)
  });
  let closed = false;
  const close = () => { closed = true; terminal.close(id); };
  await confirmClose(tab, [tab.tree], close);
  assert.equal(dialog.open, true);
  assert.equal(heading.textContent, 'End this terminal session?');
  dialog.close('cancel');
  assert.equal(closed, false);
  assert.equal(signal.aborted, false);

  resolve({ name: 'WSL — Ubuntu', file: 'wsl.exe', args: [] });
  assert.deepEqual(await launch, { name: 'WSL — Ubuntu', notice: '' });
  assert.equal(terminal.running(id), true);
  await confirmClose(tab, [tab.tree], close);
  dialog.close('end');
  onExit({ exitCode: 0 });
  assert.equal(closed, true);
  assert.equal(terminal.runningOrStarting(id), false);
});

test('a WSL terminal starts ConPTY at the latest pane size and keeps the fallback notice', async () => {
  const { promise, resolve } = Promise.withResolvers();
  const calls = [];
  let onExit;
  const session = terminalSessions({}, {
    wsl: { shell: () => promise },
    spawn(file, args, options) {
      calls.push({ file, args, options });
      return { onExit(callback) { onExit = callback; }, onData() {}, kill() {} };
    }
  });
  const id = randomUUID();
  const start = session.start({ id, profile: 'wsl:Ubuntu', cols: 80, rows: 24 }, 'C:\\Project');
  session.resize(id, 100, 30);
  const args = ['--distribution', 'Ubuntu', '--cd', '~'];
  resolve({ name: 'WSL — Ubuntu', file: 'wsl.exe', args, notice: 'Started in the Linux home folder.' });
  assert.deepEqual(await start, { name: 'WSL — Ubuntu', notice: 'Started in the Linux home folder.' });
  const { file, args: passed, options } = calls[0];
  assert.equal(file, 'wsl.exe');
  assert.deepEqual(passed, args);
  assert.equal(options.cwd, os.homedir());
  assert.equal(options.useConpty, true);
  assert.deepEqual([options.cols, options.rows], [100, 30]);
  const shutdown = session.closeAll();
  onExit({ exitCode: 1 });
  await shutdown;
});

test('recovers the previous project and layout from a truncated primary file', t => {
  const dir = temporary(t);
  const file = path.join(dir, 'workspace.json');
  const workspace = freshWorkspace(dir);
  const tab = workspace.tabs[0];
  const first = { ...tab.tree, output: 'private terminal output', pid: 123 };
  const second = { id: randomUUID(), profile: 'wsl:Custom Linux é' };
  tab.tree = { axis: 'rows', ratio: 0.6, first, second };
  tab.active = second.id;
  const clean = validateWorkspace(workspace, dir);
  saveWorkspace(file, workspace);
  assert.deepEqual(loadWorkspace(file), { workspace: clean, recovery: null });
  assert.doesNotMatch(fs.readFileSync(file, 'utf8'), /private terminal output|pid/);
  const anotherTab = freshWorkspace(dir).tabs[0];
  workspace.tabs.unshift(anotherTab);
  const previous = saveWorkspace(file, workspace);
  const next = saveWorkspace(file, freshWorkspace(path.join(dir, 'Next project')));
  assert.deepEqual(loadWorkspace(file), { workspace: next, recovery: null });
  assert.deepEqual(fs.readdirSync(dir).sort(), ['workspace.json', 'workspace.json.bak']);
  assert.doesNotMatch(fs.readFileSync(`${file}.bak`, 'utf8'), /private terminal output|pid/);
  fs.writeFileSync(file, '{ malformed');
  assert.deepEqual(loadWorkspace(file), { workspace: previous, recovery: 'backup' });
  saveWorkspace(file, previous);
  assert.deepEqual(loadWorkspace(file), { workspace: previous, recovery: null });
  assert.deepEqual(JSON.parse(fs.readFileSync(`${file}.bak`, 'utf8')), previous);
});

test('rejects invalid or oversized backups and distinguishes a damaged layout from first launch', t => {
  const file = path.join(temporary(t), 'workspace.json');
  const first = loadWorkspace(file);
  assert.equal(first.recovery, null);
  assert.equal(first.workspace.folder, null);
  fs.writeFileSync(file, '{');
  const json = JSON.stringify(freshWorkspace(path.dirname(file)));
  for (const contents of ['{"version":1,"tabs":[]}', json.padEnd(64 * 1024 + 1)]) {
    fs.writeFileSync(`${file}.bak`, contents);
    const damaged = loadWorkspace(file);
    assert.equal(damaged.recovery, 'fresh');
    assert.equal(damaged.workspace.folder, null);
    assert.equal(damaged.workspace.tabs[0].tree.profile, 'powershell');
  }
});

test('a failed primary replacement leaves first launch clean and retains the last good layout', t => {
  const dir = temporary(t);
  const file = path.join(dir, 'workspace.json');
  const first = freshWorkspace(dir);
  const next = freshWorkspace(path.join(dir, 'Next project'));
  const renameSync = fs.renameSync;
  let blockPrimary = true;
  t.mock.method(fs, 'renameSync', (source, destination) => {
    if (blockPrimary && destination === file) throw new Error('Replacement failed.');
    return renameSync(source, destination);
  });
  assert.throws(() => saveWorkspace(file, first), /Replacement failed/);
  assert.equal(loadWorkspace(file).recovery, null);
  assert.deepEqual(fs.readdirSync(dir), []);
  blockPrimary = false;
  saveWorkspace(file, first);
  blockPrimary = true;
  assert.throws(() => saveWorkspace(file, next), /Replacement failed/);
  assert.deepEqual(loadWorkspace(file), { workspace: first, recovery: null });
  assert.deepEqual(fs.readdirSync(dir).sort(), ['workspace.json', 'workspace.json.bak']);
  fs.writeFileSync(file, '{');
  assert.deepEqual(loadWorkspace(file), { workspace: first, recovery: 'backup' });
});

test('a project removed during confirmation leaves the current workspace and terminals open', async t => {
  const dir = temporary(t);
  const [original, vanished, replacement] = ['Original project', 'Unavailable project', 'Replacement project']
    .map(name => fs.mkdirSync(path.join(dir, name), { recursive: true }));
  const file = path.join(dir, 'workspace-v1.json');
  const previous = saveWorkspace(file, freshWorkspace(original));
  const handlers = new Map();
  const window = new EventEmitter();
  const frame = { url: APP_URL };
  const owner = Object.assign(new EventEmitter(), { mainFrame: frame, isDestroyed: () => false });
  window.webContents = owner;
  let selected = vanished;
  let closeCalls = 0;

  const workspaceModule = require.resolve('../src/desktop-workspace.cjs');
  const requireWorkspaceDependency = createRequire(workspaceModule);
  const loaded = { exports: {} };
  runInNewContext(fs.readFileSync(workspaceModule, 'utf8'), {
    module: loaded,
    require(name) {
      const dependency = requireWorkspaceDependency(name);
      if (name !== './terminal.cjs') return dependency;
      return {
        ...dependency,
        terminalSessions: () => ({
          hasLive: () => true,
          closeAll: () => { closeCalls += 1; }
        })
      };
    }
  }, { filename: workspaceModule });

  const stop = loaded.exports.attachWorkspace({
    ipcMain: { handle: (name, handler) => handlers.set(name, handler) },
    dialog: {
      showOpenDialog: async () => ({ canceled: false, filePaths: [selected] }),
      async showMessageBox() {
        if (selected === vanished) fs.rmdirSync(vanished);
        return { response: 1 };
      }
    },
    preview: {}, window, userData: dir
  });
  t.after(stop);
  const event = { sender: owner, senderFrame: frame };

  await assert.rejects(handlers.get('workspace:open')(event), /folder is unavailable/);
  assert.equal(closeCalls, 0);
  assert.deepEqual(handlers.get('workspace:read')(event), previous);
  assert.deepEqual(loadWorkspace(file), { workspace: previous, recovery: null });

  selected = replacement;
  const opened = await handlers.get('workspace:open')(event);
  assert.equal(closeCalls, 1);
  assert.equal(opened.folder, replacement);
  assert.notEqual(opened.active, previous.active);
  assert.deepEqual(loadWorkspace(file), { workspace: opened, recovery: null });
});

test('workspace IPC reports recovery, rejects other windows and frames, and preserves a cancelled selection', async t => {
  const dir = temporary(t);
  const file = path.join(dir, 'workspace-v1.json');
  const previous = freshWorkspace(path.join(dir, 'Previous project'));
  fs.mkdirSync(previous.folder);
  saveWorkspace(file, previous);
  saveWorkspace(file, freshWorkspace());
  fs.writeFileSync(file, '{');
  const handlers = new Map();
  const window = new EventEmitter();
  const frame = { url: APP_URL };
  const owner = Object.assign(new EventEmitter(), { mainFrame: frame, isDestroyed: () => false });
  window.webContents = owner;
  let previewAddress;
  let pickerResult = { canceled: true, filePaths: [] };
  const stop = attachWorkspace({
    ipcMain: { handle: (name, handler) => handlers.set(name, handler), removeHandler: name => handlers.delete(name) },
    dialog: { showOpenDialog: async () => pickerResult },
    preview: { open: address => { previewAddress = address; } },
    window, userData: dir
  });
  const event = { sender: owner, senderFrame: frame };
  const read = handlers.get('workspace:read');
  assert.throws(() => read({ sender: {}, senderFrame: frame }), /cannot access/);
  assert.throws(() => read({ sender: owner, senderFrame: { url: APP_URL } }), /cannot access/);
  const openPreview = handlers.get('preview:open');
  assert.throws(() => openPreview({ sender: {}, senderFrame: frame }, 'http://localhost:3000'), /cannot access/);
  assert.equal(previewAddress, undefined);
  openPreview(event, 'http://localhost:3000');
  assert.equal(previewAddress, 'http://localhost:3000');
  const original = read(event);
  assert.deepEqual(original, { ...previous, recovery: 'backup' });
  assert.equal(await handlers.get('workspace:open')(event), null);
  assert.deepEqual(read(event), original);
  pickerResult = { canceled: false, filePaths: [dir] };
  const opened = await handlers.get('workspace:open')(event);
  assert.equal(opened.folder, dir);
  assert.notEqual(opened.tabs[0].id, previous.tabs[0].id);
  assert.deepEqual(loadWorkspace(file), { workspace: read(event), recovery: null });
  assert.equal(read(event).recovery, undefined);
  await stop();
  assert.throws(() => handlers.get('terminal:start')(event, {}), /workspace is closing/);
  assert.equal(await handlers.get('workspace:open')(event), null);
  window.emit('closed');
  assert.equal(handlers.size, 0);
});

test('locating a missing project keeps the saved workspace layout', async t => {
  for (const scenario of ['moved project', 'recreated before the picker opens', 'recreated while the picker is open']) {
    await t.test(scenario, async t => {
      const dir = temporary(t);
      const originalFolder = path.join(dir, 'Original project');
      fs.mkdirSync(originalFolder);
      const workspace = freshWorkspace(originalFolder);
      const tab = workspace.tabs[0];
      Object.assign(tab, { name: 'Build', order: 2, folder: originalFolder });
      const commandPrompt = { id: randomUUID(), profile: process.platform === 'linux' ? 'sh' : 'cmd' };
      tab.tree = { axis: 'rows', ratio: 0.6, first: tab.tree, second: commandPrompt };
      tab.active = commandPrompt.id;
      workspace.tabs.unshift({ ...freshWorkspace(originalFolder).tabs[0], name: 'Design', order: 5 });
      const file = path.join(dir, 'workspace-v1.json');
      saveWorkspace(file, workspace);

      const moved = scenario === 'moved project';
      const selectedFolder = moved ? path.join(dir, 'Moved project') : originalFolder;
      if (moved) fs.renameSync(originalFolder, selectedFolder);
      else fs.rmdirSync(originalFolder);

      const handlers = new Map();
      const window = new EventEmitter();
      const frame = { url: APP_URL };
      const owner = Object.assign(new EventEmitter(), { mainFrame: frame, isDestroyed: () => false });
      window.webContents = owner;
      let dialogOptions;
      let phoneResets = 0;
      const stop = attachWorkspace({
        ipcMain: { handle: (name, handler) => handlers.set(name, handler) },
        dialog: {
          async showOpenDialog(_window, options) {
            dialogOptions = options;
            if (scenario === 'recreated while the picker is open') fs.mkdirSync(originalFolder);
            return { canceled: false, filePaths: [selectedFolder] };
          }
        },
        preview: {}, window, userData: dir,
        phoneHost: () => ({ reset() { phoneResets++; }, stop() {} })
      });
      t.after(stop);
      const event = { sender: owner, senderFrame: frame };
      if (scenario === 'recreated before the picker opens') fs.mkdirSync(originalFolder);
      const expected = {
        ...workspace, folder: selectedFolder,
        tabs: [workspace.tabs[0], { ...tab, folder: selectedFolder }]
      };
      assert.deepEqual(await handlers.get('workspace:open')(event), expected);
      assert.deepEqual(handlers.get('workspace:read')(event), expected);
      assert.deepEqual(loadWorkspace(file), { workspace: expected, recovery: null });
      assert.equal(phoneResets, 1);
      assert.equal(dialogOptions.title, 'Locate Project Folder');
      assert.equal(dialogOptions.defaultPath, undefined);
    });
  }
});

test('workspace names and order survive a layout save', t => {
  const folder = temporary(t);
  const file = path.join(folder, 'workspace.json');
  const layout = freshWorkspace(folder);
  layout.tabs[0].name = '  Build\n  ';
  layout.tabs.unshift({ ...freshWorkspace(folder).tabs[0], name: 'Design' });
  saveWorkspace(file, layout);
  assert.deepEqual(loadWorkspace(file).workspace.tabs.map(tab => tab.name), ['Design', 'Build']);
});

test('a persistent workspace opens when the shell helper cannot start', async t => {
  const dir = temporary(t);
  const file = path.join(dir, 'workspace-v1.json');
  const workspace = freshWorkspace(dir);
  saveWorkspace(file, workspace);
  fs.mkdirSync(path.join(dir, 'terminal-host-v1.key'));
  const handlers = new Map();
  const window = new EventEmitter();
  const frame = { url: APP_URL };
  const owner = Object.assign(new EventEmitter(), { mainFrame: frame, isDestroyed: () => false });
  window.webContents = owner;
  const stop = attachWorkspace({
    ipcMain: { handle: (name, handler) => handlers.set(name, handler), removeHandler: name => handlers.delete(name) },
    dialog: { showOpenDialog: async () => ({ canceled: true }) },
    window, userData: dir,
    sessionRuntime: { node: process.execPath, safeStorage: { isEncryptionAvailable: () => true } }
  });
  t.after(() => stop());
  const event = { sender: owner, senderFrame: frame };
  assert.deepEqual(await handlers.get('workspace:read')(event), workspace);
  assert.equal(await handlers.get('workspace:choose')(event), null);
  const pane = workspace.tabs[0].tree;
  await assert.rejects(handlers.get('terminal:start')(event, { ...pane, cols: 80, rows: 24 }), /Unsafe session key permissions/);
  assert.deepEqual(loadWorkspace(file).workspace, workspace);
});

test('detached panes still need an explicit restart when their helper is gone', async t => {
  const dir = temporary(t);
  const file = path.join(dir, 'workspace-v1.json');
  const layout = freshWorkspace(dir);
  const first = layout.tabs[0].tree.id;
  const hiddenTab = freshWorkspace(dir).tabs[0];
  layout.tabs.push(hiddenTab);
  saveWorkspace(file, layout);

  let available = [first, hiddenTab.tree.id];
  let detached = false;
  t.mock.method(require('../src/session-client.cjs'), 'persistentSessions', () => ({
    knownIDs: () => [...available, randomUUID()],
    async list() {
      if (available === null) throw Error('Session helper unavailable');
      return available;
    },
    async detach() { detached = true; },
    async shutdown() {}
  }));
  function desktop() {
    const handlers = new Map();
    const window = new EventEmitter();
    const frame = { url: APP_URL };
    const owner = Object.assign(new EventEmitter(), { mainFrame: frame, isDestroyed: () => false });
    window.webContents = owner;
    const stop = attachWorkspace({
      ipcMain: { handle: (name, handler) => handlers.set(name, handler) },
      window, userData: dir, sessionRuntime: { node: process.execPath }
    });
    const event = { sender: owner, senderFrame: frame };
    return { stop, read: () => handlers.get('workspace:read')(event), save: data => handlers.get('workspace:save')(event, data) };
  }

  await desktop().stop(true);
  assert.equal(detached, true);
  assert.deepEqual(loadWorkspace(file).workspace.retained, [first, hiddenTab.tree.id]);

  available = [first];
  const relaunch = desktop();
  assert.deepEqual(await relaunch.read(), { ...layout, resume: [first, hiddenTab.tree.id] });
  available = null;
  assert.deepEqual(await relaunch.read(), { ...layout, resume: [first, hiddenTab.tree.id] });
  relaunch.save({ ...layout, tabs: [layout.tabs[0]], retained: [] });
  assert.deepEqual(loadWorkspace(file).workspace.retained, [first]);
  await relaunch.stop(false);
  assert.deepEqual(loadWorkspace(file).workspace, { ...layout, tabs: [layout.tabs[0]] });
});

test('only explicit workspace pins survive layout validation', () => {
  const layout = freshWorkspace();
  layout.tabs[0].pinned = true;
  layout.tabs.push({...freshWorkspace().tabs[0], pinned: 'false'});
  const restored = validateWorkspace(JSON.parse(JSON.stringify(layout)), null);
  assert.equal(restored.tabs[0].pinned, true);
  assert.equal(restored.tabs[1].pinned, undefined);
});

test('Linux retains Bash and sh and rejects Windows PowerShell', { skip: process.platform !== 'linux' }, () => {
  const workspace = freshWorkspace();
  assert.equal(workspace.tabs[0].tree.profile, 'bash');
  workspace.tabs[0].tree.profile = 'sh';
  assert.equal(validateWorkspace(workspace, null).tabs[0].tree.profile, 'sh');
  workspace.tabs[0].tree.profile = 'windows-powershell';
  assert.throws(() => validateWorkspace(workspace, null), /Invalid terminal pane/);
});

test('terminal close counts only distinct running persistent sessions', async t => {
  const userData = temporary(t);
  const handlers = new Map();
  const window = new EventEmitter();
  const frame = { url: APP_URL };
  const owner = Object.assign(new EventEmitter(), { mainFrame: frame, isDestroyed: () => false });
  window.webContents = owner;
  const first = randomUUID();
  const second = randomUUID();
  const exited = randomUUID();
  const running = new Set([first, second]);
  const client = require('../src/session-client.cjs');
  t.mock.method(client, 'persistentSessions', () => ({
    hasLive: () => running.size > 0,
    running: id => running.has(id),
    close: id => running.delete(id),
    shutdown: () => running.clear()
  }));
  const stop = attachWorkspace({
    ipcMain: { handle: (name, handler) => handlers.set(name, handler) },
    window, userData, sessionRuntime: {}
  });
  t.after(stop);

  const event = { sender: owner, senderFrame: frame };
  const count = handlers.get('terminal:running-count');
  assert.throws(() => count({ sender: {}, senderFrame: frame }, [first]), /cannot access/);
  assert.throws(() => count(event, ['invalid']), /Invalid terminal close request/);
  assert.equal(count(event, [first, exited, first, second]), 2);
  assert.equal(count(event, [exited]), 0);
  assert.deepEqual([...running], [first, second]);
  handlers.get('terminal:close')(event, first);
  assert.equal(count(event, [first, second]), 1);
});
