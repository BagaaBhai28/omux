const path = require('node:path');

function bundleFiles(root) {
  const app = [
    'project-actions.cjs', 'mobile-review.cjs', 'updates.js', 'updates.cjs', 'account.cjs', 'phone-files.cjs', 'phone-host.cjs', 'phone-transport.cjs', 'mobile.js',
    'local-preview.cjs', 'local-preview.js', 'local-preview-smoke.cjs',
    'main.cjs', 'assets.cjs', 'readiness.cjs', 'desktop-workspace.cjs', 'workspace.cjs', 'terminal.cjs', 'session-host.cjs', 'session-client.cjs',
    'wsl.cjs', 'preview-smoke.cjs', 'preload.cjs', 'index.html', 'renderer.js', 'terminal-replay.js', 'styles.css'
  ];
  return {
    ...Object.fromEntries(app.map(name => [name, path.join(root, 'src', name)])),
    'DesignPicker.txt': path.resolve(root, '../Sources/OmuxSessions/Resources/DesignPicker.txt'),
    'omux-icon.png': path.resolve(root, '../docs/branding/omux-icon.png'),
    'qrcode.js': path.join(root, 'node_modules/qrcode-generator/qrcode.js'),
    'xterm.js': path.join(root, 'node_modules/@xterm/xterm/lib/xterm.js'),
    'xterm.css': path.join(root, 'node_modules/@xterm/xterm/css/xterm.css'),
    'fit.js': path.join(root, 'node_modules/@xterm/addon-fit/lib/addon-fit.js'),
    'xterm-LICENSE': path.join(root, 'node_modules/@xterm/xterm/LICENSE'),
    'xterm-fit-LICENSE': path.join(root, 'node_modules/@xterm/addon-fit/LICENSE')
  };
}

module.exports = { bundleFiles };
