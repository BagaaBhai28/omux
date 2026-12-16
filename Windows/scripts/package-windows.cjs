const { spawnSync } = require('node:child_process');
const { createHash } = require('node:crypto');
const { createReadStream } = require('node:fs');
const fs = require('node:fs/promises');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const { version, devDependencies } = require('../package.json');
const preview = path.join(root, 'preview');
const filename = `omux-windows-x64-${version}-setup.exe`;

function nsisArguments({ payload, manifest, output, version }, platform = process.platform) {
  const windows = platform === 'win32';
  const hostPath = windows ? path.win32 : path.posix;
  const define = windows ? '/D' : '-D';
  return [
    `${define}PAYLOAD_FILES=${hostPath.join(payload, '*')}`,
    `${define}MANIFEST=${manifest}`,
    `${define}OUTPUT=${output}`,
    `${define}VERSION=${version}`
  ];
}

async function uninstallEntries(directory, relative = '') {
  const instructions = [];
  const entries = await fs.readdir(directory, { withFileTypes: true });
  for (const entry of entries) {
    if (!/^[a-zA-Z0-9_. -]+$/.test(entry.name)) throw new Error(`Unsupported package filename: ${entry.name}`);
    const name = `${relative}\\${entry.name}`;
    const target = '${ROOT}' + name;
    if (entry.isDirectory()) {
      instructions.push(`!insertmacro IfOmuxDirectory "${target}"`,
        ...await uninstallEntries(path.join(directory, entry.name), name),
        `RMDir "${target}"`, '${EndIf}');
    } else if (entry.isFile()) {
      instructions.push(`Delete "${target}"`);
    } else {
      throw new Error(`Unexpected package entry: ${entry.name}`);
    }
  }
  return instructions;
}

async function requireX64(file) {
  const handle = await fs.open(file, 'r');
  try {
    const dos = Buffer.alloc(64);
    await handle.read(dos, 0, dos.length, 0);
    const pe = Buffer.alloc(6);
    await handle.read(pe, 0, pe.length, dos.readUInt32LE(60));
    if (dos.toString('ascii', 0, 2) !== 'MZ' || pe.readUInt32LE(0) !== 0x4550 || pe.readUInt16LE(4) !== 0x8664) {
      throw new Error(`Expected an x64 Windows binary: ${file}`);
    }
  } finally {
    await handle.close();
  }
}

async function packageWindows() {
  const { downloadArtifact } = require('@electron/get');
  const { extract } = require('@electron-internal/extract-zip');
  await fs.mkdir(preview, { recursive: true });
  const scratch = await fs.mkdtemp(path.join(preview, '.package-'));
  try {
    const payload = path.join(scratch, 'payload');
    const archive = await downloadArtifact({
      version: devDependencies.electron,
      artifactName: 'electron', platform: 'win32', arch: 'x64',
      checksums: require('electron/checksums.json')
    });
    await extract(archive, { dir: payload });
    await fs.rename(path.join(payload, 'electron.exe'), path.join(payload, 'Omux.exe'));
    await requireX64(path.join(payload, 'Omux.exe'));

    const app = path.join(payload, 'resources/app');
    await fs.mkdir(app, { recursive: true });
    await fs.writeFile(path.join(app, 'package.json'), JSON.stringify({ name: 'omux', productName: 'Omux', version, managed:!!process.env.OMUX_MANAGED_LAYOUT,updateKey:process.env.OMUX_UPDATE_PUBLIC_KEY || '', main: 'dist/main.cjs' }));
    await fs.cp(path.join(root, 'dist'), path.join(app, 'dist'), { recursive: true });
    await fs.copyFile(path.resolve(root, '../LICENSE'), path.join(app, 'LICENSE'));
    const node = process.env.OMUX_WINDOWS_NODE || path.join(root,'node_modules/node-win-x64/bin/node.exe');
    await requireX64(node);
    await fs.copyFile(node, path.join(payload, 'resources/omux-node.exe'));
    const helper = path.join(payload, 'resources/omux-network.exe');
    const go = spawnSync('go', ['build', '-trimpath', '-ldflags=-s -w', '-o', helper, '.'], {
      cwd:path.resolve(root,'../NetworkHelper'), env:{...process.env, GOOS:'windows', GOARCH:'amd64', CGO_ENABLED:'0'},
      windowsHide:true, stdio:'inherit'
    });
    if (go.status !== 0) throw go.error || Error('Could not build the Windows private network helper.');
    await requireX64(helper);
    await fs.copyFile(path.resolve(root,'../Sources/OmuxSessions/Resources/OmnixAccount.json'),path.join(app,'dist/OmnixAccount.json'));
    const pty = path.join(root, 'node_modules/node-pty');
    const native = path.join(app, 'node_modules/node-pty');
    for (const file of ['package.json', 'LICENSE', 'lib', 'prebuilds/win32-x64']) {
      await fs.cp(path.join(pty, file), path.join(native, file), {
        recursive: true, filter: source => !source.endsWith('.pdb')
      });
    }
    await requireX64(path.join(native, 'prebuilds/win32-x64/conpty.node'));
    await requireX64(path.join(native, 'prebuilds/win32-x64/conpty/conpty.dll'));
    await requireX64(path.join(native, 'prebuilds/win32-x64/conpty/OpenConsole.exe'));

    if (process.env.OMUX_MANAGED_LAYOUT) {
      await fs.cp(payload, process.env.OMUX_MANAGED_LAYOUT, {recursive:true,force:false,errorOnExist:true});
      return;
    }
    const manifest = path.join(scratch, 'uninstall.nsh');
    await fs.writeFile(manifest, [
      '!macro RemoveOmuxPayload ROOT',
      '!insertmacro IfOmuxDirectory "${ROOT}"',
      ...await uninstallEntries(payload),
      '${EndIf}',
      '!macroend',
      ''
    ].join('\n'));
    const output = path.join(scratch, filename);
    const result = spawnSync(process.env.MAKENSIS || 'makensis', [
      ...nsisArguments({ payload, manifest, output, version }), path.join(root, 'installer/omux.nsi')
    ], { stdio: 'inherit', windowsHide: true });
    if (result.error) throw result.error;
    if (result.status !== 0) throw new Error('NSIS failed to create the Windows installer.');
    const hash = createHash('sha256');
    for await (const chunk of createReadStream(output)) hash.update(chunk);
    await fs.rename(output, path.join(preview, filename));
    await fs.writeFile(path.join(preview, 'SHA256SUMS.txt'), `${hash.digest('hex')}  ${filename}\n`);
    console.log(`[Omux package] Unsigned preview installer: ${path.join(preview, filename)}`);
  } finally {
    await fs.rm(scratch, { recursive: true, force: true });
  }
}

if (require.main === module) {
  packageWindows().catch(error => {
    console.error(`[Omux package] ${error.message}`);
    process.exitCode = 1;
  });
}

module.exports = { nsisArguments };
