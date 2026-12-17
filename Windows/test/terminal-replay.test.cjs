const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { randomUUID } = require('node:crypto');
const { setTimeout: delay } = require('node:timers/promises');
const { test } = require('node:test');
const { Terminal } = require('@xterm/xterm');
const { terminalHistory, restore } = require('../src/terminal-replay.js');
const { terminalSessions } = require('../src/terminal.cjs');

const write = (terminal, data) => new Promise(resolve => terminal.write(data, resolve));
const screen = terminal => {
  const buffer = terminal.buffer.active;
  return Array.from({ length: terminal.rows }, (_, row) =>
    buffer.getLine(buffer.baseY + row)?.translateToString(true, 0, terminal.cols)).join('\n');
};

test('replay applies historical sizes before parsing alternate-screen output', async t => {
  const original = new Terminal({ cols: 80, rows: 24, allowProposedApi: true });
  const restored = new Terminal({ cols: 40, rows: 16, allowProposedApi: true });
  t.after(() => { original.dispose(); restored.dispose(); });
  const transcript = terminalHistory(80, 24);
  const first = '\x1b[?1049h\x1b[1;70HOLD\x1b[2;1Heditor';
  const redraw = '\x1b[3;1Hredrawn';
  transcript.append(first);
  await write(original, first);
  transcript.resize(55, 20);
  original.resize(55, 20);
  transcript.append(redraw);
  await write(original, redraw);
  original.resize(40, 16);

  await restore(restored, transcript.snapshot(), { cols: 40, rows: 16 }, () => true);
  assert.equal(restored.buffer.active.type, 'alternate');
  assert.equal(screen(restored), screen(original));
  assert.doesNotMatch(screen(restored), /OLD/);
});

test('bounded history preserves the size at the first retained character', () => {
  const transcript = terminalHistory(80, 24);
  transcript.append('old');
  transcript.resize(60, 20);
  transcript.append('x'.repeat(262144));
  transcript.resize(55, 18);
  transcript.resize(50, 16);
  const snapshot = transcript.snapshot();
  assert.equal(snapshot.history.length, 262144);
  assert.deepEqual(snapshot.historySizes, [{ offset: 0, cols: 60, rows: 20 },
    { offset: 262144, cols: 50, rows: 16 }]);

  for (let index = 0; index < 600; index++) {
    transcript.append('y');
    transcript.resize(50 + index % 2, 20);
  }
  const bounded = transcript.snapshot();
  assert.equal(bounded.historySizes.length, 512);
  assert.equal(bounded.historySizes[0].offset, 0);
  assert.equal(bounded.historySizes.at(-1).offset, bounded.history.length);
});

test('a Linux editor restores its unsaved buffer after a detached resize',
  { skip: process.platform !== 'linux', timeout: 20000 }, async t => {
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'omux-editor-'));
    const file = path.join(folder, 'document.txt');
    const original = new Terminal({ cols: 96, rows: 26, allowProposedApi: true });
    const restored = new Terminal({ cols: 48, rows: 16, allowProposedApi: true });
    const transcript = terminalHistory(96, 26);
    let display = original;
    let latestOutput = '';
    const terminals = terminalSessions({
      isDestroyed: () => false,
      send(event, _id, data) {
        if (event !== 'terminal:output') return;
        transcript.append(data);
        latestOutput += data;
        display?.write(data);
      }
    }, { shell: () => ({ name: 'Bash', file: '/bin/bash', args: ['--noprofile', '--norc', '-i'] }) });
    t.after(async () => {
      display = null;
      await terminals.closeAll();
      original.dispose();
      restored.dispose();
      fs.rmSync(folder, { recursive: true, force: true });
    });

    async function waitFor(condition, message) {
      for (let attempt = 0; attempt < 100; attempt++) {
        if (condition()) return;
        await delay(40);
      }
      assert.fail(message);
    }

    fs.writeFileSync(file, 'document on disk\n');
    const id = randomUUID();
    await terminals.start({ id, profile: 'bash', cols: 96, rows: 26 }, folder);
    original.onData(data => terminals.write(id, data));
    await waitFor(() => latestOutput.includes('bash-'), 'Bash prompt did not start');
    terminals.write(id, 'LC_ALL=C vi -Nu NONE -i NONE -n document.txt\r');
    await waitFor(() => original.buffer.active.type === 'alternate' && screen(original).includes('document on disk'),
      'The editor did not open the document on the alternate screen');
    terminals.write(id, 'ounsaved editor line\x1b');
    await waitFor(() => screen(original).includes('unsaved editor line'), 'The edit did not appear');

    display = null;
    latestOutput = '';
    assert.equal(terminals.resize(id, 64, 20), true);
    transcript.resize(64, 20);
    await waitFor(() => latestOutput.includes('unsaved editor line'), 'The detached editor did not redraw');

    await restore(restored, transcript.snapshot(), { cols: 48, rows: 16 }, () => true);
    assert.equal(restored.buffer.active.type, 'alternate');
    assert.match(screen(restored), /document on disk\nunsaved editor line/);
    assert.equal(fs.readFileSync(file, 'utf8'), 'document on disk\n');

    display = restored;
    restored.onData(data => terminals.write(id, data));
    assert.equal(terminals.resize(id, 48, 16), true);
    transcript.resize(48, 16);
    terminals.write(id, ':wq\r');
    await waitFor(() => restored.buffer.active.type === 'normal', 'The editor did not return to the shell');
    assert.equal(fs.readFileSync(file, 'utf8'), 'document on disk\nunsaved editor line\n');
    terminals.write(id, 'printf "shell-%s\\n" still-interactive\r');
    await waitFor(() => screen(restored).includes('shell-still-interactive'), 'The restored shell stopped accepting input');
  });
