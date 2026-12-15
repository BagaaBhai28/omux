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

test('reattached panes show one scrollback notice outside the terminal output', async () => {
  const renderer = fs.readFileSync(path.join(__dirname, '../src/renderer.js'), 'utf8');
  const start = renderer.indexOf('  function paneStatus(');
  const end = renderer.indexOf('  api.terminal.onOutput(', start);
  const paneLifecycle = renderer.slice(start, end);
  const notice = 'Older scrollback was truncated.';

  for (const [length, truncated] of [[limit, false], [limit + 1, true]]) {
    const replay = { history: '', historyTruncated: false };
    appendReplayOutput(replay, 'x'.repeat(length));
    const writes = [];
    const pane = {
      element: { dataset: {} }, status: { classList: { toggle() {} } }, title: {}, retry: {},
      terminal: { options: {}, write(data, done) { writes.push(data); done(); } },
      model: { id: 'fixture-pane', profile: 'bash' }, session: null
    };
    const startPane = vm.runInNewContext(`${paneLifecycle}\nstartPane`, {
      api: { terminal: { start: async () => ({ name: 'Bash', notice: '', resumed: true, ...replay }) } },
      fitPane() {}, updateStatuses() {}, sessions: new Map()
    });

    await startPane(pane, {});
    await startPane(pane, {});
    assert.equal(pane.element.dataset.state, 'running');
    assert.equal(pane.status.textContent, truncated ? notice : '');
    assert.deepEqual(writes, [replay.history]);
  }
});
