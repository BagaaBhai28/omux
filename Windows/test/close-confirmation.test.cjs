const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const { runInNewContext } = require('node:vm');
const { setImmediate: nextTurn } = require('node:timers/promises');

// Exercise the actual renderer close decisions with the same isolated VM
// approach as terminal-workspace.test.cjs. This is not a native GUI test.
const renderer = readFileSync(path.join(__dirname, '../src/renderer.js'), 'utf8');
const start = renderer.indexOf('  function freshTab(');
const end = renderer.indexOf('  function selectTab(', start);
assert.ok(start >= 0 && end > start, 'Locate the renderer close actions');
const disposeStart = renderer.indexOf('  function disposePane(');
const disposeEnd = renderer.indexOf('  function renderTree(', disposeStart);
assert.ok(disposeStart >= 0 && disposeEnd > disposeStart, 'Locate the real pane disposal');

function fixture({ running = ['shell-a', 'shell-b', 'shell-c'], unreportedExits = [], count, singlePane = false } = {}) {
  const a = { id: 'a' }, b = { id: 'b' }, c = { id: 'c' };
  const first = { id: 'first', active: 'b', tree: { first: a, second: b, axis: 'columns', ratio: 0.5 } };
  const other = { id: 'other', active: 'c', tree: c };
  const workspace = singlePane ? { tabs: [other], active: other.id } : { tabs: [first, other], active: first.id };
  const live = new Set(running);
  const disposed = [], queried = [], closed = [];
  const sessions = new Map();
  const panes = new Map((singlePane ? [c] : [a, b, c]).map(({ id }) => {
    const candidate = `shell-${id}`;
    // The real renderer clears pane.session when its exit notification arrives.
    const session = live.has(candidate) || unreportedExits.includes(candidate) ? candidate : null;
    if (session) sessions.set(session, id);
    return [id, {
      session,
      observer: { disconnect() {} },
      release() {},
      terminal: { dispose() {
        assert.ok(!disposed.includes(id), `Pane ${id} was disposed more than once`);
        disposed.push(id);
      } }
    }];
  }));
  const heading = {};
  const dialog = {
    open: false, returnValue: 'end', prompts: 0,
    querySelector: () => heading,
    showModal() { assert.equal(this.open, false); this.open = true; this.prompts++; },
    close(value) {
      assert.equal(this.open, true);
      if (value !== undefined) this.returnValue = value;
      this.open = false;
      this.onclose();
    }
  };
  let saves = 0, renders = 0;
  const leaves = tree => tree.id ? [tree] : [...leaves(tree.first), ...leaves(tree.second)];
  let nextID = 0;
  const randomUUID = () => `new-${++nextID}`;
  const actions = runInNewContext(`${renderer.slice(disposeStart, disposeEnd)}\n${renderer.slice(start, end)}\n({ closePane, closeTab, splitPane })`, {
    api: { terminal: { async runningCount(ids) {
      queried.push([...ids]);
      return count ? count(ids) : new Set(ids.filter(id => live.has(id))).size;
    }, async close(id) {
      assert.ok(!closed.includes(id), `Session ${id} was closed more than once`);
      closed.push(id);
      live.delete(id);
    } } },
    byId: () => dialog,
    document: { querySelector: () => dialog.open ? dialog : null },
    panes, sessions, workspace, leaves,
    crypto: { randomUUID },
    picker: { value: 'powershell' },
    newPane: profile => ({ id: randomUUID(), profile }),
    activeTab: () => workspace.tabs.find(tab => tab.id === workspace.active),
    checkingTerminalClose: false,
    acknowledgeWorkspace() {},
    render() { renders++; },
    save() { saves++; },
    report(error) { assert.fail(error); }
  });
  return { ...actions, workspace, first, other, a, b, panes, sessions, live, disposed, closed, queried, heading, dialog,
    changes: () => ({ saves, renders }) };
}

for (const [label, dismiss] of [['Keep open', 'cancel'], ['Escape-style dismissal', undefined]]) {
  test(`${label} preserves the running pane, layout and selection`, async () => {
    const f = fixture();
    const before = JSON.stringify(f.workspace);
    f.closePane('a'); // Dismissing a non-selected pane must not change selection.
    await nextTurn();
    assert.equal(f.dialog.open, true);
    assert.equal(f.heading.textContent, 'End this terminal session?');
    assert.equal(f.dialog.returnValue, '', 'Reset any previous End session result');
    f.dialog.close(dismiss);
    assert.equal(JSON.stringify(f.workspace), before);
    assert.deepEqual(f.disposed, []);
    assert.deepEqual(f.closed, []);
    assert.equal(f.live.has('shell-a'), true);
    assert.deepEqual(f.changes(), { saves: 0, renders: 0 });
    assert.deepEqual(f.queried, [['shell-a']]);
  });
}

test('explicit End session closes only the targeted pane', async () => {
  const f = fixture();
  f.closePane('b');
  await nextTurn();
  f.dialog.close('end');
  assert.deepEqual(f.disposed, ['b']);
  assert.deepEqual(f.closed, ['shell-b']);
  assert.equal(f.sessions.has('shell-b'), false);
  assert.equal(f.panes.has('b'), false);
  assert.equal(f.live.has('shell-b'), false);
  assert.equal(f.live.has('shell-a'), true);
  assert.equal(f.live.has('shell-c'), true);
  assert.equal(f.first.tree, f.a);
  assert.equal(f.first.active, 'a');
  assert.equal(f.workspace.tabs[1], f.other);
  assert.deepEqual(f.changes(), { saves: 1, renders: 1 });
});

test('an exited pane closes without a prompt and preserves the live sibling', async () => {
  const f = fixture({ running: ['shell-a', 'shell-c'] });
  f.closePane('b');
  await nextTurn();
  assert.equal(f.dialog.prompts, 0);
  assert.deepEqual(f.disposed, ['b']);
  assert.deepEqual(f.closed, []);
  assert.equal(f.first.tree, f.a);
  assert.equal(f.live.has('shell-a'), true);
  assert.deepEqual(f.queried, []);
});

test('an owner-confirmed exit closes immediately even before its exit notification reaches the renderer', async () => {
  const f = fixture({ running: ['shell-a', 'shell-c'], unreportedExits: ['shell-b'] });
  f.closePane('b');
  await nextTurn();
  assert.equal(f.dialog.prompts, 0);
  assert.deepEqual(f.queried, [['shell-b']]);
  assert.deepEqual(f.closed, ['shell-b']);
  assert.deepEqual(f.disposed, ['b']);
  assert.equal(f.live.has('shell-a'), true);
});

test('a multi-pane tab prompts once per attempt and ends only its own sessions', async () => {
  const f = fixture();
  const before = JSON.stringify(f.workspace);
  f.closeTab(f.first);
  f.closeTab(f.first); // Ignore overlapping close while the owner is queried.
  await nextTurn();
  f.closeTab(f.other); // Ignore another close while the dialog is open.
  assert.equal(f.dialog.prompts, 1);
  assert.equal(f.heading.textContent, 'End 2 terminal sessions?');
  assert.deepEqual(f.queried, [['shell-a', 'shell-b']]);
  f.dialog.close('cancel');
  assert.equal(JSON.stringify(f.workspace), before);
  assert.deepEqual(f.disposed, []);
  assert.deepEqual(f.closed, []);
  f.closeTab(f.first);
  await nextTurn();
  f.dialog.close('end');
  assert.equal(f.dialog.prompts, 2);
  assert.deepEqual(f.disposed, ['a', 'b']);
  assert.deepEqual(f.closed, ['shell-a', 'shell-b']);
  assert.deepEqual([...f.sessions.keys()], ['shell-c']);
  assert.deepEqual(f.workspace.tabs, [f.other]);
  assert.equal(f.workspace.active, f.other.id);
  assert.deepEqual([...f.live], ['shell-c']);
  assert.deepEqual(f.changes(), { saves: 1, renders: 1 });
});

test('a replacement session is protected from a stale End session decision', async () => {
  const f = fixture();
  f.closePane('b');
  await nextTurn();
  f.panes.set('b', { session: 'replacement' });
  f.dialog.close('end');
  assert.deepEqual(f.disposed, []);
  assert.deepEqual(f.closed, []);
  assert.equal(f.panes.get('b').session, 'replacement');
  assert.equal(f.first.active, 'b');
});

test('an unavailable terminal owner does not authorize disposal', async () => {
  const f = fixture({ count: () => null });
  f.closeTab(f.first);
  await nextTurn();
  assert.equal(f.dialog.prompts, 0);
  assert.deepEqual(f.disposed, []);
  assert.deepEqual(f.closed, []);
  assert.equal(f.workspace.tabs.length, 2);
});

test('closing a background tab with live and exited panes counts only live shells and preserves selection', async () => {
  const f = fixture({ running: ['shell-a', 'shell-c'] });
  f.workspace.active = f.other.id;
  const before = JSON.stringify(f.other);
  f.closeTab(f.first);
  await nextTurn();
  assert.equal(f.heading.textContent, 'End this terminal session?');
  assert.equal(f.dialog.prompts, 1);
  f.dialog.close('end');
  assert.deepEqual(f.queried, [['shell-a']]);
  assert.deepEqual(f.closed, ['shell-a']);
  assert.deepEqual(f.disposed, ['a', 'b']);
  assert.equal(f.workspace.active, f.other.id);
  assert.equal(JSON.stringify(f.other), before);
  assert.equal(f.live.has('shell-c'), true);
});

test('a stale owner count cannot close a newly replaced session without confirmation', async () => {
  const pending = Promise.withResolvers();
  const f = fixture({ count: () => pending.promise });
  f.closePane('b');
  f.panes.get('b').session = 'replacement';
  pending.resolve(0);
  await nextTurn();
  assert.equal(f.dialog.prompts, 0);
  assert.deepEqual(f.closed, []);
  assert.deepEqual(f.disposed, []);
  assert.equal(f.panes.get('b').session, 'replacement');
});

test('an owner count for a tab split while checking cannot authorize disposal', async () => {
  const pending = Promise.withResolvers();
  const f = fixture({ count: () => pending.promise });
  f.closeTab(f.first);
  f.splitPane('rows');
  const afterSplit = JSON.stringify(f.workspace);
  assert.equal(f.first.tree.second.axis, 'rows');
  assert.equal(f.first.tree.second.first, f.b);
  assert.equal(f.first.active, f.first.tree.second.second.id);
  pending.resolve(2);
  await nextTurn();
  assert.equal(f.dialog.prompts, 0);
  assert.deepEqual(f.closed, []);
  assert.deepEqual(f.disposed, []);
  assert.equal(JSON.stringify(f.workspace), afterSplit);
  assert.equal(f.workspace.tabs.length, 2);
  assert.deepEqual(f.changes(), { saves: 1, renders: 1 });
});

test('single final pane closes only after confirmation and creates a selected replacement tab', async () => {
  const f = fixture({ singlePane: true, running: ['shell-c'] });
  const before = JSON.stringify(f.workspace);
  f.closePane('c');
  await nextTurn();
  assert.equal(f.dialog.open, true);
  f.dialog.close('cancel');
  assert.equal(JSON.stringify(f.workspace), before);
  assert.deepEqual(f.closed, []);
  assert.deepEqual(f.changes(), { saves: 0, renders: 0 });

  f.closePane('c');
  await nextTurn();
  f.dialog.close('end');
  assert.equal(f.dialog.prompts, 2);
  assert.deepEqual(f.closed, ['shell-c']);
  assert.deepEqual(f.disposed, ['c']);
  assert.equal(f.sessions.has('shell-c'), false);
  assert.equal(f.panes.has('c'), false);
  assert.equal(f.workspace.tabs.length, 1);
  const [replacement] = f.workspace.tabs;
  assert.notEqual(replacement.id, f.other.id);
  assert.notEqual(replacement.tree.id, f.other.tree.id);
  assert.equal(replacement.tree.profile, 'powershell');
  assert.equal(replacement.active, replacement.tree.id);
  assert.equal(f.workspace.active, replacement.id);
  assert.deepEqual(f.changes(), { saves: 1, renders: 1 });
});
