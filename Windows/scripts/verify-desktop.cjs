const fs = require('node:fs');
const path = require('node:path');
const { spawn, spawnSync } = require('node:child_process');
const { createHash } = require('node:crypto');
const { READY_MARKER } = require('../src/readiness.cjs');
const { bundleFiles } = require('./bundle.cjs');

function queryWindows(command, extraEnv = {}) {
  const executable = path.join(process.env.SystemRoot || 'C:\\Windows', 'System32/WindowsPowerShell/v1.0/powershell.exe');
  const result = spawnSync(executable, ['-NoProfile', '-NonInteractive', '-Command',
    "$ErrorActionPreference = 'Stop'; [Console]::OutputEncoding = [Text.Encoding]::UTF8; " + command], {
    encoding: 'utf8', windowsHide: true, timeout: 20_000, env: { ...process.env, ...extraEnv }
  });
  if (result.error || result.status !== 0) throw new Error(result.error?.message || result.stderr || 'Windows inspection failed.');
  return JSON.parse(result.stdout.replace(/^\uFEFF/, '').trim());
}

function verifyResult(exitCode, log, remaining) {
  if (exitCode !== 0) throw new Error(`Desktop exited with code ${exitCode}. See desktop-launch.log.`);
  if (!log.includes(READY_MARKER)) throw new Error('The launch log does not confirm verified desktop contents and visibility.');
  if (!Array.isArray(remaining)) throw new Error('Windows process inspection returned an invalid result.');
  if (remaining.length) throw new Error(`Electron processes remain for this checkout: ${remaining.join(', ')}`);
}

function prepareCheckout(repoRoot, destination, run = spawnSync) {
  fs.cpSync(repoRoot, destination, {
    recursive: true, dereference: false,
    filter: source => !path.relative(repoRoot, source).split(path.sep)
      .some(part => part === 'node_modules' || part === 'dist' || part === 'preview')
  });
  const cwd = path.join(destination, 'Windows');
  for (const name of ['node_modules', 'dist']) {
    if (fs.existsSync(path.join(cwd, name))) throw new Error(`Copied checkout unexpectedly contains ${name}.`);
  }
  console.log('[Omux verification] Installing locked dependencies in the clean copy (npm ci).');
  // npm.cmd needs cmd.exe on Windows. The command is fixed; the checkout path
  // is passed only through cwd, never interpolated into shell command text.
  const npm = process.platform === 'win32'
    ? [path.join(process.env.SystemRoot || 'C:\\Windows', 'System32/cmd.exe'), ['/d', '/s', '/c', 'npm.cmd ci']]
    : ['npm', ['ci']];
  const installed = run(npm[0], npm[1], { cwd, stdio: 'inherit', windowsHide: true });
  if (installed.error || installed.status !== 0) {
    throw new Error(`npm ci failed: ${installed.error?.message || installed.status}. Check npm/registry access; the build was not started.`);
  }
  for (const script of ['check.cjs', 'build.cjs']) {
    const result = run(process.execPath, [path.join(cwd, 'scripts', script)], { cwd, stdio: 'inherit', windowsHide: true });
    if (result.error || result.status !== 0) throw new Error(`${script} failed: ${result.error?.message || result.status}`);
  }
  return cwd;
}

async function main() {
  if (process.platform !== 'win32' || process.arch !== 'x64') throw new Error('Run this verification on Windows x64.');
  // Read-only Windows queries. No execution-policy changes or script files are used.
  const host = queryWindows(`
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent();
    $principal = New-Object Security.Principal.WindowsPrincipal($identity);
    $os = Get-CimInstance Win32_OperatingSystem;
    @{ admin = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator);
       os = $os.Caption; version = $os.Version; build = $os.BuildNumber; architecture = $os.OSArchitecture } | ConvertTo-Json -Compress
  `);
  if (host.admin) throw new Error('Run from a normal, non-administrator PowerShell window.');
  const repoRoot = path.resolve(__dirname, '../..');
  const destination = fs.mkdtempSync(path.join(path.dirname(repoRoot), 'Omux Windows é verification '));
  console.log(`Copying the checkout to: ${destination}`);
  const cwd = prepareCheckout(repoRoot, destination);
  console.log('When Omux displays Desktop preview ready., close the window with X.');
  const logPath = path.join(destination, 'desktop-launch.log');
  const fd = fs.openSync(logPath, 'w');
  let log = '';
  let exitCode;
  try {
    exitCode = await new Promise((resolve, reject) => {
      const child = spawn(process.execPath, [path.join(cwd, 'scripts/start.cjs')], {
        cwd, windowsHide: false, stdio: ['inherit', 'pipe', 'pipe'],
        env: { ...process.env, OMUX_USER_DATA_DIR: path.join(destination, 'app-data') }
      });
      for (const [stream, output] of [[child.stdout, process.stdout], [child.stderr, process.stderr]]) {
        stream.on('data', bytes => { fs.writeSync(fd, bytes); log += bytes.toString(); output.write(bytes); });
      }
      child.once('error', reject);
      child.once('close', resolve);
    });
  } finally { fs.closeSync(fd); }
  await new Promise(resolve => setTimeout(resolve, 2000));
  const electronPath = path.join(cwd, 'node_modules/electron/dist/electron.exe');
  const remaining = queryWindows(`
    $ids = @(Get-CimInstance Win32_Process -Filter "Name = 'electron.exe'" | Where-Object {
      $_.ExecutablePath -and ([IO.Path]::GetFullPath($_.ExecutablePath) -eq $env:OMUX_VERIFY_EXECUTABLE)
    } | ForEach-Object { $_.ProcessId });
    ConvertTo-Json -InputObject @($ids) -Compress
  `, { OMUX_VERIFY_EXECUTABLE: electronPath });
  verifyResult(exitCode, log, remaining);
  const sourceHashes = {};
  for (const [name, file] of Object.entries(bundleFiles(cwd))) {
    const source = fs.readFileSync(file);
    const built = fs.readFileSync(path.join(cwd, 'dist', name));
    if (!source.equals(built)) throw new Error(`Built file differs from verified source: ${name}`);
    sourceHashes[name] = createHash('sha256').update(source).digest('hex');
  }
  const report = {
    checkedAt: new Date().toISOString(), ...host, standardUser: true, checkoutPath: destination,
    node: process.version, electron: require('../package.json').devDependencies.electron,
    excludedCopyDirectories: ['node_modules', 'dist', 'preview'], freshDependencyInstall: true,
    rendererContentsVerified: true, pageLoadedAndWindowShown: true,
    isolatedAppData: true, sourceHashes,
    cleanExitCode: exitCode, remainingElectronProcesses: remaining.length, result: 'PASS'
  };
  const reportPath = path.join(destination, 'desktop-verification.json');
  fs.writeFileSync(reportPath, JSON.stringify(report, null, 2) + '\n');
  console.log(`PASS: spaced/Unicode path launch and process cleanup.\nReport: ${reportPath}\n${JSON.stringify(report, null, 2)}`);
}

if (require.main === module) main().catch(error => { console.error(`[Omux verification] Failed: ${error.message}`); process.exitCode = 1; });
module.exports = { verifyResult, prepareCheckout };
