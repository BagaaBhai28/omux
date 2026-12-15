const { execFile } = require('node:child_process');
const path = require('node:path');
const { promisify } = require('node:util');

const execute = promisify(execFile);

function wslDistribution(profile) {
  if (typeof profile !== 'string' || !profile.startsWith('wsl:')) return null;
  const name = profile.slice(4);
  return name && name.length <= 256 && name.trim() === name && !/[\x00-\x1f\x7f"]/.test(name) ? name : null;
}

function createWSLProfiles({ env = process.env, run = execute } = {}) {
  const file = path.win32.join(env.SystemRoot || 'C:\\Windows', 'System32', 'wsl.exe');
  const options = { windowsHide: true, encoding: 'buffer', maxBuffer: 64 * 1024 };
  let discovery;

  function profiles() {
    discovery ??= run(file, ['--list', '--quiet'], { ...options, timeout: 5_000 }).then(({ stdout }) => {
      // Redirected output from Windows wsl.exe can be UTF-16LE, with or without a BOM.
      const utf16 = stdout.includes(0) || (stdout[0] === 0xff && stdout[1] === 0xfe);
      const text = stdout.toString(utf16 ? 'utf16le' : 'utf8');
      const names = text.replace(/^\uFEFF/, '').split(/\r?\n/);
      return [...new Set(names.filter(name => wslDistribution('wsl:' + name)))];
    }).catch(() => []).finally(() => { discovery = undefined; });
    return discovery;
  }

  async function shell(distribution, folder, signal) {
    if (!(await profiles()).includes(distribution)) {
      throw new Error('This WSL distribution is unavailable. Start or install it in Windows, then retry.');
    }
    signal.throwIfAborted();
    const distro = ['--distribution', distribution];
    let directory = '~';
    if (folder && path.win32.isAbsolute(folder)) {
      try {
        // WSL can launch a program even if its requested working directory failed.
        // Verify and return the Linux path from the selected distribution first.
        const probe = 'folder=$(wslpath -u "$1") && cd "$folder" && pwd';
        const { stdout } = await run(file, [...distro, '--cd', '~', '--exec', '/bin/sh', '-c', probe, 'omux', folder],
          { ...options, timeout: 10_000, signal });
        const resolved = stdout.toString('utf8').replace(/\r?\n$/, '');
        if (resolved.startsWith('/') && !/[\0\r\n]/.test(resolved)) directory = resolved;
      } catch {
        signal.throwIfAborted();
      }
    }
    const notice = folder && directory === '~' ? 'Project folder unavailable in WSL. Started in the Linux home folder.' : '';
    return { name: 'WSL — ' + distribution, file, args: [...distro, '--cd', directory], notice };
  }

  return { profiles, shell };
}

module.exports = { createWSLProfiles, wslDistribution };
