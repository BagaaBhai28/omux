const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { appendReplayOutput } = require('../src/session-host.cjs');

const limit = 262_144;

test('the host marks replay history only after it drops output', () => {
  const pane = { history: '', historyTruncated: false };
  const retained = 'a'.repeat(limit - 1);
  appendReplayOutput(pane, 'x' + retained);
  assert.equal(pane.history, 'x' + retained);
  assert.equal(pane.historyTruncated, false);

  appendReplayOutput(pane, 'y');
  assert.equal(pane.history, retained + 'y');
  assert.equal(pane.historyTruncated, true);

  appendReplayOutput(pane, 'z');
  assert.equal(pane.history.length, limit);
  assert.ok(pane.history.endsWith('yz'));
  assert.equal(pane.historyTruncated, true);
});

test('reattached panes show a scrollback notice only until the shell is restarted', async () => {
  const renderer = fs.readFileSync(path.join(__dirname, '../src/renderer.js'), 'utf8');
  const start = renderer.indexOf('  function paneStatus(');
  const end = renderer.indexOf('  function markSelected(', start);
  const paneLifecycle = renderer.slice(start, end);
  const notice = 'Older scrollback was truncated.';

  for (const [length, truncated] of [[limit, false], [limit + 1, true]]) {
    const replay = { history: '', historyTruncated: false };
    appendReplayOutput(replay, 'x'.repeat(length));
    const writes = [];
    const launches = [{ resumed: true, ...replay }, {}];
    let exit;
    const pane = {
      element: { dataset: {} }, status: { classList: { toggle() {} } }, title: {}, retry: {}, usePowerShell: {},
      terminal: { cols: 80, rows: 24, options: {}, write(data, done) { writes.push(data); done(); } },
      model: { id: 'fixture-pane', profile: 'bash' }, session: null
    };
    const startPane = vm.runInNewContext(`${paneLifecycle}\nstartPane`, {
      api: { terminal: {
        start: async () => ({ name: 'Bash', notice: '', ...launches.shift() }),
        onOutput() {},
        onExit(callback) { exit = callback; }
      } },
      fitPane() {}, updateStatuses() {}, sessions: new Map()
    });

    await startPane(pane, {});
    assert.equal(pane.element.dataset.state, 'running');
    assert.equal(pane.status.textContent, truncated ? notice : '');
    assert.equal(pane.status.title, truncated ? notice : '');

    exit(pane.model.id, 0);
    assert.equal(pane.element.dataset.state, 'exited');
    assert.equal(pane.session, null);
    assert.equal(pane.retry.hidden, false);
    const restarted = startPane(pane, {});
    assert.equal(pane.status.textContent, 'Starting…');
    await restarted;
    assert.equal(pane.element.dataset.state, 'running');
    assert.equal(pane.historyTruncated, false);
    assert.equal(pane.status.textContent, '');
    assert.equal(pane.status.title, '');
    assert.equal(launches.length, 0);
    assert.deepEqual(writes, [replay.history]);
  }
});
