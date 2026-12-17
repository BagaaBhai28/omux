const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const terminalReplay = require('../src/terminal-replay.js');

const limit = 262_144;

test('the host marks replay history only after it drops output', () => {
  const pane = terminalReplay.terminalHistory(80, 24);
  const retained = 'a'.repeat(limit - 1);
  pane.append('x' + retained);
  assert.equal(pane.snapshot().history, 'x' + retained);
  assert.equal(pane.snapshot().historyTruncated, false);

  pane.append('y');
  assert.equal(pane.snapshot().history, retained + 'y');
  assert.equal(pane.snapshot().historyTruncated, true);

  pane.append('z');
  assert.equal(pane.snapshot().history.length, limit);
  assert.ok(pane.snapshot().history.endsWith('yz'));
  assert.equal(pane.snapshot().historyTruncated, true);
});

test('reattached panes show a scrollback notice only until the shell is restarted', async () => {
  const renderer = fs.readFileSync(path.join(__dirname, '../src/renderer.js'), 'utf8');
  const start = renderer.indexOf('  function paneStatus(');
  const end = renderer.indexOf('  function markSelected(', start);
  const paneLifecycle = renderer.slice(start, end);
  const notice = 'Older scrollback was truncated.';

  for (const [length, truncated] of [[limit, false], [limit + 1, true]]) {
    const transcript = terminalReplay.terminalHistory(80, 24);
    transcript.append('x'.repeat(length));
    const replay = transcript.snapshot();
    const writes = [];
    const launches = [{ resumed: true, ...replay }, {}];
    let exit;
    const pane = {
      element: { dataset: {} }, status: { classList: { toggle() {} } }, title: {}, retry: {}, usePowerShell: {},
      terminal: { cols: 80, rows: 24, options: {}, resize() {}, write(data, done) { writes.push(data); done(); } },
      model: { id: 'fixture-pane', profile: 'bash' }, session: null
    };
    const startPane = vm.runInNewContext(`${paneLifecycle}\nstartPane`, {
      api: { terminal: {
        start: async () => ({ name: 'Bash', notice: '', ...launches.shift() }),
        onOutput() {},
        onExit(callback) { exit = callback; }
      } },
      fitPane() {}, updateStatuses() {}, sessions: new Map(), resumePanes: new Set(), terminalReplay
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
