const { writeFile } = require('node:fs/promises');
const path = require('node:path');

// These functions run in the same sandboxed renderer a user interacts with.
async function exerciseLayout(restoring, recovering) {
  const find = selector => document.querySelector(selector);
  const panes = () => [...document.querySelectorAll('.terminal-pane')];
  const tabs = () => [...document.querySelectorAll('#tabs .tab')];
  const active = () => find('.terminal-pane.selected');
  const output = pane => pane.querySelector('.xterm-rows')?.textContent ?? '';
  async function waitFor(description, predicate) {
    const expires = Date.now() + 15_000;
    while (Date.now() < expires) {
      if (await predicate()) return;
      await new Promise(resolve => setTimeout(resolve, 50));
    }
    throw new Error(`${description}. ${panes().map(pane => pane.innerText).join('\n')}`);
  }
  function input(pane, value) {
    const textarea = pane.querySelector('textarea');
    textarea.focus();
    const clipboardData = new DataTransfer();
    clipboardData.setData('text/plain', value);
    textarea.dispatchEvent(new ClipboardEvent('paste', { clipboardData, bubbles: true, cancelable: true }));
    textarea.dispatchEvent(new KeyboardEvent('keydown', {
      key: 'Enter', code: 'Enter', keyCode: 13, bubbles: true, cancelable: true
    }));
  }
  function shortcut(element, key, shiftKey = true) {
    element.focus();
    const handled = !element.dispatchEvent(new KeyboardEvent('keydown', {
      key, ctrlKey: true, shiftKey, bubbles: true, cancelable: true
    }));
    if (!handled) throw new Error(`The workspace shortcut Ctrl+${shiftKey ? 'Shift+' : ''}${key} was not handled.`);
  }
  async function waitForPaneFocus(pane, description) {
    await waitFor(description, async () => {
      if (active() !== pane || document.activeElement !== pane.querySelector('textarea')) return false;
      const layout = await window.omux.workspace.load();
      return layout.tabs.find(tab => tab.id === layout.active)?.active === pane.dataset.pane;
    });
  }

  await waitFor('Start the saved terminal panes', () => {
    const visible = panes();
    const failed = visible.find(pane => pane.dataset.state === 'error');
    if (failed) {
      throw new Error(`Shell startup failed for ${failed.dataset.profile}. ${failed.querySelector('.pane-status').textContent}`);
    }
    return visible.length === (restoring ? 2 : 1) && visible.every(pane => pane.dataset.state === 'running');
  });
  if (['win32','linux'].includes(window.omux.platform)) {
    const row = find('#tabs [aria-current=true]');
    const toggle = find('[aria-controls=windows-list]');
    if (!row || !toggle || getComputedStyle(row).display !== 'grid' ||
        row.querySelector('strong').textContent !== find('#selected-name').textContent ||
        !row.querySelector('.activity').textContent || !row.querySelector('small').textContent) {
      throw new Error('The active Windows row must show its title, activity and folder.');
    }
    const width = find('#panes').clientWidth;
    toggle.click();
    if (find('#panes').clientWidth <= width) throw new Error('Collapsing Windows did not expand the terminal.');
    toggle.click();
    if (find('#panes').clientWidth !== width) throw new Error('Restoring Windows changed the layout.');
  }
  const notice = find('#workspace-recovery');
  if (recovering ? notice.hidden || notice.textContent !== 'Recovered the previous workspace layout.' : !notice.hidden) {
    throw new Error('The workspace recovery notice did not match the saved layout state.');
  }
  const first = panes()[0];
  if (restoring) {
    const second = panes()[1];
    if (first.dataset.profile !== 'powershell' || second.dataset.profile !== 'cmd' ||
        active() !== second || find('.divider')?.getAttribute('aria-valuenow') !== '55') {
      throw new Error('The saved split, selection, and shell profiles were not restored.');
    }
    if (output(first).includes('OMUX-PS-READY')) throw new Error('A restored shell displayed old output.');
    input(first, "Write-Output ('OMUX-'+'RESTORED-PS'); Start-Sleep -Seconds 60");
    input(second, 'echo OMUX-RESTORED-^CMD');
    await waitFor('Receive output from both restored shells before closing the window', () =>
      output(first).includes('OMUX-RESTORED-PS') && output(second).includes('OMUX-RESTORED-CMD') &&
      panes().every(pane => pane.dataset.state === 'running'));
    if (!recovering) {
      // The commands above change focus. Match the backup to the final selection before corrupting the primary.
      await waitForPaneFocus(second, 'Save the active pane for the recovery check');
      await window.omux.workspace.save(await window.omux.workspace.load());
    }
    return { restored: true, recovered: recovering };
  }

  input(first, "function global:prompt { 'omux-check> ' }; $omuxWidth = $Host.UI.RawUI.WindowSize.Width; Write-Output ('OMUX-PS-'+'READY');\nWrite-Output ('OMUX-CWD-' + (Test-Path -LiteralPath 'omux-preview-probe.txt'))");
  await waitFor('Receive PowerShell output from a multiline paste in the project folder',
    () => output(first).includes('OMUX-PS-READY') && output(first).includes('OMUX-CWD-True') &&
      output(first).trimEnd().endsWith('omux-check>'));
  input(first, "Write-Output ('OMUX-'+'WAITING'); Start-Sleep -Seconds 60");
  await waitFor('Start a long-running command', () => output(first).includes('OMUX-WAITING'));

  find('#profile').value = 'cmd';
  shortcut(first.querySelector('textarea'), 'D');
  await waitFor('Start Command Prompt beside the running PowerShell command', () =>
    panes().length === 2 && active()?.dataset.profile === 'cmd' && active().dataset.state === 'running');
  const second = active();
  shortcut(second.querySelector('textarea'), 'PageUp');
  await waitForPaneFocus(first, 'The previous-pane shortcut focuses and selects PowerShell');
  shortcut(first.querySelector('textarea'), 'PageDown');
  await waitForPaneFocus(second, 'The next-pane shortcut focuses and selects Command Prompt');
  input(second, 'echo OMUX-^CMD');
  await waitFor('Receive Command Prompt output', () => output(second).includes('OMUX-CMD'));
  if (output(first).includes('OMUX-CMD')) throw new Error('Command Prompt output reached the PowerShell pane.');

  const divider = find('.divider');
  divider.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true, cancelable: true }));
  await waitFor('Save the resized divider', async () => (await window.omux.workspace.load()).tabs[0].tree.ratio === 0.55);
  const textarea = first.querySelector('textarea');
  textarea.focus();
  textarea.dispatchEvent(new KeyboardEvent('keydown', {
    key: 'c', code: 'KeyC', keyCode: 67, ctrlKey: true, bubbles: true, cancelable: true
  }));
  await waitFor('PowerShell prompt to recover after Ctrl+C', () => output(first).trimEnd().endsWith('omux-check>'));
  input(first, "Write-Output ('OMUX-'+'RESUMED'); Write-Output ('OMUX-SIZED-' + ($Host.UI.RawUI.WindowSize.Width -lt $omuxWidth))");
  await waitFor('PowerShell to accept commands after Ctrl+C and report the new PTY width',
    () => output(first).includes('OMUX-RESUMED') && output(first).includes('OMUX-SIZED-True'));
  input(second, 'exit 7');
  await waitFor('Keep the exited Command Prompt pane and its output visible',
    () => second.dataset.state === 'exited' && second.querySelector('.pane-status').textContent === 'Shell exited (7)' &&
      output(second).includes('OMUX-CMD'));
  // Release the first command from another tab so it must finish while hidden.
  const marker = 'omux-tab-' + crypto.randomUUID();
  const release = marker + '-release';
  const done = marker + '-done';
  input(first, [
    "Write-Output ('OMUX-TAB-'+'WAIT')",
    `while (-not (Test-Path -LiteralPath '${release}')) { Start-Sleep -Milliseconds 50 }`,
    "Write-Output ('OMUX-TAB-'+'BACKGROUND')",
    `Set-Content -LiteralPath '${done}' -Value 'done'`
  ].join('; '));
  await waitFor('Start the background command in the original tab', () => output(first).includes('OMUX-TAB-WAIT'));
  shortcut(first.querySelector('textarea'), 'PageDown');
  await waitForPaneFocus(second, 'Save the original tab’s active split');

  find('#profile').value = 'powershell';
  shortcut(find('#new-tab'), 'T');
  await waitFor('Start the second tab', () =>
    tabs().length === 2 && panes().length === 1 && active()?.dataset.state === 'running');
  const middle = active();
  const pidPattern = /OMUX-MIDDLE-PID:(\d+)/;
  input(middle, "Write-Output ('OMUX-MIDDLE-'+'PID:' + $PID)");
  await waitFor('Read the second tab’s shell PID', () => pidPattern.test(output(middle)));
  const middlePID = Number(output(middle).match(pidPattern)[1]);

  shortcut(middle.querySelector('textarea'), 'T');
  await waitFor('Start the third tab', () =>
    tabs().length === 3 && panes().length === 1 && active()?.dataset.state === 'running');
  const third = active();
  shortcut(third.querySelector('textarea'), 'E');
  if (!find('.split.rows') || panes().length !== 2) throw new Error('The split-down shortcut did not create a pane.');
  shortcut(active().querySelector('textarea'), 'W');
  await waitFor('Show the close confirmation', () => find('#protect').open);
  find('#protect button[value="end"]').click();
  await waitFor('Close the active split', () => !find('#protect').open && tabs().length === 3 && panes().length === 1);
  input(third, [
    `Set-Content -LiteralPath '${release}' -Value 'release'`,
    `while (-not (Test-Path -LiteralPath '${done}')) { Start-Sleep -Milliseconds 50 }`,
    "Write-Output ('OMUX-TAB-'+'DONE')"
  ].join('; '));
  await waitFor('Finish the first command while the third tab is selected', () =>
    active() === third && !first.isConnected && output(third).includes('OMUX-TAB-DONE'));

  shortcut(third.querySelector('textarea'), 'PageDown', false);
  await waitForPaneFocus(second, 'Restore the first tab’s active pane');
  await waitFor('Display output produced while the original tab was hidden', () => output(first).includes('OMUX-TAB-BACKGROUND'));
  tabs()[1].querySelector('[aria-label="Close terminal tab 2"]').click();
  await waitFor('Show the close confirmation', () => find('#protect').open);
  find('#protect button[value="end"]').click();
  await waitFor('Close the background tab', () => !find('#protect').open && tabs().length === 2);
  await waitForPaneFocus(second, 'Closing the background tab leaves the current pane focused');

  shortcut(find('#new-tab'), 'PageUp', false);
  await waitForPaneFocus(third, 'Select the surviving third tab');
  input(third, [
    `while (Get-Process -Id ${middlePID} -ErrorAction SilentlyContinue) { Start-Sleep -Milliseconds 50 }`,
    `Remove-Item -LiteralPath '${release}', '${done}'`,
    "Write-Output ('OMUX-TAB-'+'CLOSED')"
  ].join('; '));
  await waitFor('Stop only the closed tab’s process and keep the third tab responsive', () =>
    output(third).includes('OMUX-TAB-CLOSED'));
  shortcut(third.querySelector('textarea'), 'W');
  await waitFor('Show the close confirmation', () => find('#protect').open);
  find('#protect button[value="end"]').click();
  await waitFor('Return to the original tab', () => !find('#protect').open && tabs().length === 1 && panes()[0] === first);
  input(first, "Write-Output ('OMUX-TAB-'+'SURVIVOR')");
  await waitFor('Keep the original shell responsive after closing both other tabs', () =>
    output(first).includes('OMUX-TAB-SURVIVOR'));
  if (active() !== second) shortcut(active().querySelector('textarea'), 'PageDown');
  await waitForPaneFocus(second, 'Save the active Command Prompt pane for workspace restore');
  return { restored: false };
}

async function verifyPreview(window, localPreview) {
  const restoring = process.env.OMUX_VERIFY_RESTORE === '1';
  const recovering = process.env.OMUX_VERIFY_RECOVERY === '1';
  const contents = window.webContents;
  const result = await contents.executeJavaScript(`(${exerciseLayout.toString()})(${restoring}, ${recovering})`, true);
  const record = recovering ? 'recover-check.json' : restoring ? 'restore-check.json' : 'preview-check.json';
  const file = path.join(process.env.OMUX_USER_DATA_DIR, record);
  await writeFile(file, JSON.stringify({ ...result, localPreview, electron: process.versions.electron, arch: process.arch }));
  console.log('[Omux preview test] PASS', file);
}

module.exports = { verifyPreview };
