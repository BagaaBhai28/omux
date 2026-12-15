const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const { bundleFiles } = require('./bundle.cjs');

const root = path.resolve(__dirname, '..');
const files = bundleFiles(root);

function build() {
  // Check all inputs before touching the previous build.
  for (const file of Object.values(files)) {
    if (!fs.statSync(file).isFile()) throw new Error(`Expected a file: ${file}`);
    if (/\.(cjs|js)$/.test(file)) {
      const result = spawnSync(process.execPath, ['--check', file], { encoding: 'utf8', windowsHide: true });
      if (result.status !== 0) throw new Error(`Check ${file}: ${result.stderr || result.error?.message}`);
    }
  }
  fs.mkdirSync(path.join(root, 'dist'), { recursive: true });
  for (const [name, source] of Object.entries(files)) fs.copyFileSync(source, path.join(root, 'dist', name));
  console.log('[Omux build] Created Windows/dist with the local renderer and repository artwork.');
}

try { build(); } catch (error) {
  console.error(`[Omux build] Failed: ${error.message}`);
  process.exitCode = 1;
}
