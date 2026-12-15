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

  async function checkDividerDrag(divider, axis) {
    const across = axis === 'columns';
    const position = bounds => across ? bounds.left : bounds.top;
    const origin = divider.getBoundingClientRect();
    const grab = position(origin) + 5;
    const selected = active();
    divider.focus();
    const pointerId = 1;
    let captured = false;
    const dispatch = (type, point) => divider.dispatchEvent(new PointerEvent(type, {
      pointerId, isPrimary: true, bubbles: true, cancelable: true,
      clientX: across ? point : origin.left + origin.width / 2,
      clientY: across ? origin.top + origin.height / 2 : point
    }));
    // Synthetic pointer events need a capture stand-in to exercise the renderer's drag handlers.
    divider.setPointerCapture = id => { captured = id === pointerId; };
    divider.hasPointerCapture = id => captured && id === pointerId;
    try {
      dispatch('pointerdown', grab);
      if (!captured) throw new Error('The split divider did not capture the drag.');
      for (const distance of [0, 24]) {
        dispatch('pointermove', grab + distance);
        const actual = position(divider.getBoundingClientRect());
        if (Math.abs(actual - position(origin) - distance) > 1) {
          throw new Error(`The ${axis} divider did not stay under the grab point after moving ${distance}px.`);
        }
      }

      const split = divider.parentElement.getBoundingClientRect();
      for (const [point, expected] of [
        [position(split) - 20, '15'],
        [across ? split.right + 20 : split.bottom + 20, '85']
      ]) {
        dispatch('pointermove', point);
        if (divider.getAttribute('aria-valuenow') !== expected) {
          throw new Error(`The ${axis} divider did not respect its ${expected}% limit.`);
        }
      }
      dispatch('pointermove', grab);
    } finally {
      if (captured) {
        captured = false;
        dispatch('lostpointercapture', grab);
      }
      delete divider.setPointerCapture;
      delete divider.hasPointerCapture;
    }
    await waitForPaneFocus(selected, `The ${axis} divider returns focus to the selected terminal`);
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

  shortcut(first.querySelector('textarea'), 'PageDown', false);
  await waitFor('Show the unavailable saved WSL distribution', () =>
    active()?.dataset.profile.startsWith('wsl:') && active().dataset.state === 'error' &&
      active().querySelector('.pane-status').textContent.includes('This WSL distribution is unavailable'));
  const unavailable = active();
  const usePowerShell = [...unavailable.querySelectorAll('button')].find(button => button.textContent === 'Use PowerShell');
  if (!usePowerShell || usePowerShell.hidden) throw new Error('The unavailable WSL pane has no PowerShell recovery action.');
  usePowerShell.focus();
  usePowerShell.click();
  await waitFor('Run PowerShell in the same pane and save the new profile', async () => {
    if (tabs().length !== 2 || active() !== unavailable || unavailable.dataset.state !== 'running' ||
        unavailable.dataset.profile !== 'powershell' || !usePowerShell.hidden) return false;
    const layout = await window.omux.workspace.load();
    const tab = layout.tabs.find(tab => tab.id === layout.active);
    return tab?.tree.id === unavailable.dataset.pane && tab.tree.profile === 'powershell';
  });
  await waitForPaneFocus(unavailable, 'Focus the recovered PowerShell terminal');
  input(unavailable, "Write-Output ('OMUX-WSL-'+'RECOVERED')");
  await waitFor('Receive input and output from the recovered pane', () => output(unavailable).includes('OMUX-WSL-RECOVERED'));
  shortcut(unavailable.querySelector('textarea'), 'W');
  await waitFor('Show close confirmation for the recovered shell', () => find('#protect').open);
  find('#protect button[value="end"]').click();
  await waitFor('Close the recovered terminal tab', () => !find('#protect').open && tabs().length === 1);
  await waitForPaneFocus(first, 'Return to the original PowerShell after closing the recovered tab');

  input(first, "function global:prompt { 'omux-check> ' }; $omuxWidth = $Host.UI.RawUI.WindowSize.Width; Write-Output ('OMUX-PS-'+'READY');\nWrite-Output ('OMUX-CWD-' + (Test-Path -LiteralPath 'omux-preview-probe.txt'))");
  await waitFor('Receive PowerShell output from a multiline paste in the project folder',
    () => output(first).includes('OMUX-PS-READY') && output(first).includes('OMUX-CWD-True') &&
      output(first).trimEnd().endsWith('omux-check>'));
  async function checkTeamsCommand(pane) {
    shortcut(pane.querySelector('textarea'), 'P');
    const palette = find('#command-palette');
    const teamsButton = () => [...palette.querySelectorAll('button')]
      .find(button => button.textContent === 'Project · Claude Code Teams');
    await waitFor('Load the Claude Code Teams command', teamsButton);
    teamsButton().click();
    if (!palette.querySelector('pre')?.textContent.startsWith('cmd.exe /d /c ')) {
      throw new Error('The PowerShell profile did not use the Windows command for Claude Code Teams.');
    }
    [...palette.querySelectorAll('button')].find(button => button.textContent === 'Cancel').click();
  }
  await checkTeamsCommand(first);
  find('#profile').value = 'windows-powershell';
  shortcut(first.querySelector('textarea'), 'T');
  const windowsPowerShell = active();
  await waitFor('Start the explicit Windows PowerShell profile in its own tab', () =>
    tabs().length === 2 && windowsPowerShell?.dataset.profile === 'windows-powershell' &&
      windowsPowerShell.dataset.state === 'running' &&
      windowsPowerShell.querySelector('.pane-header strong').textContent === 'Windows PowerShell');
  input(windowsPowerShell, "Write-Output ('OMUX-WINDOWS-EDITION-' + $PSVersionTable.PSEdition)");
  await waitFor('Run a command in Windows PowerShell Desktop edition', () =>
    output(windowsPowerShell).includes('OMUX-WINDOWS-EDITION-Desktop'));
  await checkTeamsCommand(windowsPowerShell);
  input(windowsPowerShell, 'exit 0');
  await waitFor('Keep Windows PowerShell output after exit', () =>
    windowsPowerShell.dataset.state === 'exited' &&
      output(windowsPowerShell).includes('OMUX-WINDOWS-EDITION-Desktop'));
  shortcut(windowsPowerShell.querySelector('textarea'), 'W');
  await waitForPaneFocus(first, 'Return to the original PowerShell terminal');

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
  input(second, 'if exist "omux-preview-probe.txt" echo OMUX-^CMD-^CWD');
  await waitFor('Receive Command Prompt output from the project folder', () => output(second).includes('OMUX-CMD-CWD'));
  if (output(first).includes('OMUX-CMD-CWD')) throw new Error('Command Prompt output reached the PowerShell pane.');

  shortcut(second.querySelector('textarea'), 'E');
  await waitFor('Start a Command Prompt pane below the selected terminal', () =>
    panes().length === 3 && find('.split.columns .split.rows') && active() === panes()[2] &&
      active().dataset.state === 'running');
  const nested = active();
  input(nested, 'echo OMUX-NESTED-^CMD');
  await waitFor('Receive output from the nested shell before closing its pane', () =>
    nested.dataset.state === 'running' && output(nested).includes('OMUX-NESTED-CMD'));
  shortcut(nested.querySelector('textarea'), 'W');
  await waitFor('Show the close confirmation', () => find('#protect').open);
  find('#protect button[value="cancel"]').click();
  await waitForPaneFocus(nested, 'Cancelling keeps the current nested pane focused');
  if (panes().length !== 3 || nested.dataset.state !== 'running') {
    throw new Error('Cancelling close removed a running pane.');
  }
  shortcut(nested.querySelector('textarea'), 'W');
  await waitFor('Show the close confirmation again', () => find('#protect').open);
  find('#protect button[value="end"]').click();
  await waitForPaneFocus(second, 'Closing the nested pane returns focus to its surviving sibling');
  if (panes().length !== 2 || panes()[0] !== first || panes()[1] !== second ||
      find('.split.rows') || !output(second).includes('OMUX-CMD')) {
    throw new Error('Closing the nested pane did not preserve the two original shells and their split.');
  }
  input(second, 'echo OMUX-AFTER-NESTED-^CLOSE');
  await waitFor('Send input to the original Command Prompt after closing the nested pane', () =>
    output(second).includes('OMUX-AFTER-NESTED-CLOSE'));

  const divider = find('.divider');
  divider.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true, cancelable: true }));
  await waitFor('Save the resized divider', async () => (await window.omux.workspace.load()).tabs[0].tree.ratio === 0.55);
  await checkDividerDrag(divider, 'columns');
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
      output(second).includes('OMUX-CMD-CWD'));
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
  await waitFor('Start both stacked shells', () => panes().every(pane => pane.dataset.state === 'running'));
  await checkDividerDrag(find('.split.rows > .divider'), 'rows');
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
