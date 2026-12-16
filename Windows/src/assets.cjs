const path = require('node:path');

const APP_URL = 'omux://app/index.html';
const CSP = "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' blob:; media-src blob:; connect-src 'none'; base-uri 'none'; form-action 'none'; frame-src 'none'; object-src 'none'";
const resources = new Map([
  ['/updates.js', ['updates.js', 'text/javascript; charset=utf-8']],
  ['/index.html', ['index.html', 'text/html; charset=utf-8']],
  ['/styles.css', ['styles.css', 'text/css; charset=utf-8']],
  ['/mobile.js', ['mobile.js', 'text/javascript; charset=utf-8']],
  ['/qrcode.js', ['qrcode.js', 'text/javascript; charset=utf-8']],
  ['/renderer.js', ['renderer.js', 'text/javascript; charset=utf-8']],
  ['/terminal-replay.js', ['terminal-replay.js', 'text/javascript; charset=utf-8']],
  ['/local-preview.js', ['local-preview.js', 'text/javascript; charset=utf-8']],
  ['/xterm.js', ['xterm.js', 'text/javascript; charset=utf-8']],
  ['/fit.js', ['fit.js', 'text/javascript; charset=utf-8']],
  ['/xterm.css', ['xterm.css', 'text/css; charset=utf-8']],
  ['/omux-icon.png', ['omux-icon.png', 'image/png']]
]);

function assetForURL(value, directory) {
  let url;
  try { url = new URL(value); } catch { return null; }
  if (url.protocol !== 'omux:' || url.host !== 'app' || url.username || url.password || url.search) return null;
  const resource = resources.get(url.pathname);
  return resource ? { file: path.join(directory, resource[0]), type: resource[1] } : null;
}

module.exports = { APP_URL, CSP, assetForURL };
