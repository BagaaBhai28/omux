'use strict';

(() => {
  const api = window.omux?.preview;
  if (!api) return;
  const panel = document.getElementById('local-preview');
  const show = document.getElementById('show-preview');
  const close = document.getElementById('close-preview');
  const reload = document.getElementById('reload-preview');
  const input = document.getElementById('preview-url');
  const surface = document.getElementById('preview-surface');
  const status = document.getElementById('preview-status');
  let address;
  const pick = document.createElement('button');
  pick.type = 'button';
  pick.textContent = 'Pick';
  pick.title = 'Design Mode · Pick an element';
  pick.disabled = true;
  reload.before(pick);
  pick.onclick = async () => {
    pick.disabled = true;
    display('picking','Click an element or press Esc to cancel.');
    try { await api.pick(); }
    catch (error) { if (!panel.hidden) showError(error); }
    finally {
      if (status.dataset.state === 'picking') display('ready','');
      pick.disabled = status.dataset.state !== 'ready';
    }
  };

  function display(state, message) {
    status.dataset.state = state;
    status.textContent = message;
    status.hidden = !message;
  }

  function showError(error) {
    display('error', error.message.replace(/^.*?Error: /, ''));
  }

  const observer = new ResizeObserver(() => {
    if (panel.hidden) return;
    const { x, y, width, height } = surface.getBoundingClientRect();
    api.setBounds({ x, y, width, height }).catch(showError);
  });
  observer.observe(surface);
  api.onStatus(update => {
    if (panel.hidden) return;
    if (input.value === address || document.activeElement !== input) input.value = update.address ?? '';
    address = update.address;
    reload.disabled = !address;
    pick.disabled = update.state !== 'ready';
    display(update.state, update.message);
  });

  show.addEventListener('click', () => {
    panel.hidden = false;
    show.setAttribute('aria-expanded', 'true');
    input.focus();
  });
  document.getElementById('preview-address').addEventListener('submit', event => {
    event.preventDefault();
    address = input.value;
    api.open(address).catch(showError);
  });
  reload.addEventListener('click', () => api.reload().catch(showError));
  close.addEventListener('click', async () => {
    try {
      await api.close();
      panel.hidden = true;
      address = undefined;
      reload.disabled = pick.disabled = true;
      display('idle', '');
      show.setAttribute('aria-expanded', 'false');
      show.focus();
    } catch (error) { showError(error); }
  });
})();
