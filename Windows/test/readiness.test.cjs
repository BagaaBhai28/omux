const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { READINESS_SCRIPT, assertDesktopReady } = require('../src/readiness.cjs');

function page(runRenderer = true, change = () => {}) {
  const nodes = {
    status: { textContent: 'Starting the desktop preview…' }, runtime: { textContent: '' },
    heading: { textContent: 'Omux' },
    logo: { src: 'omux://app/omux-icon.png', complete: true, naturalWidth: 108 }
  };
  const context = {
    window: {
      addEventListener() {},
      omux: {
        platform: 'win32', electronVersion: 'fixture',
        workspace: { load: () => new Promise(() => {}) },
        terminal: { onOutput() {}, onExit() {} }
      },
      Terminal: function Terminal() {},
      FitAddon: { FitAddon: function FitAddon() {} }
    },
    location: { href: 'omux://app/index.html' },
    document: {
      title: 'Omux', styleSheets: [{ href: 'omux://app/styles.css', cssRules: [{}] }],
      querySelector: selector => selector === 'h1' ? nodes.heading : selector === 'header img' ? nodes.logo : null,
      getElementById: id => nodes[id] || { addEventListener() {} },
      addEventListener() {}
    }
  };
  change(context, nodes);
  vm.createContext(context);
  if (runRenderer) vm.runInContext(fs.readFileSync(path.join(__dirname, '../src/renderer.js'), 'utf8'), context);
  return vm.runInContext(READINESS_SCRIPT, context);
}

test('the actual renderer updates the page before readiness succeeds', () => {
  assert.doesNotThrow(() => assertDesktopReady(page(), 'fixture'));
});

test('a successfully loaded document without renderer execution fails readiness', () => {
  assert.throws(() => assertDesktopReady(page(false), 'fixture'), /status/);
});

for (const [name, mutate, failure] of [
  ['broken artwork decoding', (_page, nodes) => { nodes.logo.naturalWidth = 0; }, /logoLoaded/],
  ['missing stylesheet', context => { context.document.styleSheets = []; }, /stylesLoaded/],
  ['missing preload metadata', context => { delete context.window.omux; }, /status/],
  ['missing terminal library', context => { delete context.window.Terminal; }, /status/],
  ['exposed Node globals', context => { context.window.process = {}; }, /nodeExposed/],
  ['wrong page location', context => { context.location.href = 'https://example.invalid/'; }, /url/],
  ['wrong application heading', (_page, nodes) => { nodes.heading.textContent = 'Unrelated application'; }, /heading/]
]) {
  test(`readiness rejects ${name}`, () => {
    assert.throws(() => assertDesktopReady(page(true, mutate), 'fixture'), failure);
  });
}
