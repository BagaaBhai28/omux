const { APP_URL } = require('./assets.cjs');

// Read the actual page after load; a resolved loadURL alone does not prove that
// the renderer ran, the preload bridge arrived, or artwork/styles decoded.
const READINESS_SCRIPT = `(() => {
  const logo = document.querySelector('header img');
  return {
    url: location.href,
    title: document.title,
    heading: document.querySelector('h1')?.textContent.trim(),
    status: document.getElementById('status')?.textContent.trim(),
    runtime: document.getElementById('runtime')?.textContent.trim(),
    platform: window.omux?.platform,
    electronVersion: window.omux?.electronVersion,
    logoLoaded: !!(logo && logo.src === 'omux://app/omux-icon.png' && logo.complete && logo.naturalWidth > 0),
    stylesLoaded: Array.from(document.styleSheets).some(sheet => sheet.href === 'omux://app/styles.css' && sheet.cssRules.length > 0),
    nodeExposed: typeof window.require !== 'undefined' || typeof window.process !== 'undefined'
  };
})()`;

function assertDesktopReady(result, electronVersion, platform = 'win32') {
  const expected = {
    url: APP_URL, title: 'Omux', heading: 'Omux',
    status: 'Desktop preview ready.', runtime: `Electron ${electronVersion}`,
    platform, electronVersion, logoLoaded: true, stylesLoaded: true, nodeExposed: false
  };
  for (const [key, value] of Object.entries(expected)) {
    if (result?.[key] !== value) throw new Error(`Desktop readiness check failed: ${key}.`);
  }
}

const READY_MARKER = '[Omux startup] Desktop verified: ready renderer, artwork, styles, isolated preload, visible window.';
module.exports = { READINESS_SCRIPT, READY_MARKER, assertDesktopReady };
