# Omux for Windows

Omux for Windows is a preview for Windows 11 x64. Open a local project folder,
then use PowerShell, Command Prompt, or an installed WSL distribution in tabs or resizable panes. Omux restores
the project and layout. In installed Windows and Linux builds, choose **Quit and keep sessions** to fully exit the desktop and resume your running shells on the next launch.

## Download and install

To upgrade or reinstall this preview, quit Omux and run setup. It uses the
registered per-user installation directory and keeps workspace data under
`%APPDATA%\Omux`. If Omux is still running, close it and choose **Retry**,
or choose **Cancel** to keep using the current installation. To install an
older preview, uninstall the current app first and then run the older setup.

1. Open [Omux releases](https://github.com/Omnix-hq/omux/releases) and download the Windows x64 setup executable and `SHA256SUMS.txt` from the same release. For a development build, sign in to GitHub, open a passing [Build and test run](https://github.com/Omnix-hq/omux/actions/workflows/build.yml?query=branch%3Amain), and extract its **omux-windows-x64-preview-…** artifact.
2. Verify the installer with `Get-FileHash .\omux-windows-x64-*-setup.exe -Algorithm SHA256` and compare the result with the matching line in `SHA256SUMS.txt`.
3. Run the versioned setup executable and open **Omux** from the Start menu.

The preview installer is unsigned. It installs for the current user and includes
Electron and the Windows terminal runtime. Node.js and administrator access are
only relevant to development tooling and are unnecessary for the installed app.
Use **Settings → Apps → Installed apps → Omux Windows Preview → Uninstall** to
remove it. Workspace metadata stays under `%APPDATA%\Omux`.

If Windows briefly locks the previous installation, setup retries the move
for up to ten seconds. If the move still fails, setup reports the Windows
error and leaves the previous installation in place.

If setup cannot activate the replacement files, it restores the previous
installation. If setup was interrupted or reports that it could not restore
Omux, close the app and look in the installation directory's parent for the
`Omux.setup-…` folder identified by setup. If it contains `previous`, move
any incomplete installation aside, then move `previous` back to the original
installation path and rerun setup. Workspace data stays under
`%APPDATA%\Omux`. Check any retained backup for files you need before removing it.

[Get the Android app on GitHub](https://github.com/bibek200620/Omnix-App/releases/latest)

## Windows and Linux layout

Use the top-left sidebar icon to hide or show **Windows**. The plus creates a new terminal and the folder beside it adds a project. The phone, account and open-folder icons are on the right. Hover over an icon for its action or over a workspace for its full path.

Use the pin to keep a workspace at the top across restarts. The arrows in the header revisit workspaces. Double-click the selected workspace to rename it. The terminal strip contains the shell picker, new terminal, web preview and split controls. The bottom bar shows updates, the active path, Git branch when available, received files and pane count.

## Agent preview on Windows and Linux

Open **Omnix** in the sidebar after signing in. Select a workspace or subspace, then Tasks, Decisions or Initiatives. Filter by title or use **Assigned to me** for tasks. Open the title in your browser or choose **Workspace…** on a task to select a folder. Use **Copy linked work URL** in the command palette to retrieve the link later.

**GitHub** lists repository issues using an authenticated GitHub CLI. Select an issue state, filter by title and load more pages. **Changes** opens the unstaged diff. Use the command palette for staged changes. Use **Share with phone** for a ten-minute snapshot of the displayed list or diff. In a commit or PR draft, **Import phone draft** retrieves text for the same shared diff. Review it locally before copying.

Strict Mode restores the window when phone input or a transfer needs approval. **Deny** is the default. Prompts expire after 90 seconds. Lock or suspend stops access.

### Resume running terminals

Choose **Quit and keep sessions** in an installed build. The desktop and phone access stop. A separate local Omux helper owns the terminals until their processes exit. Reopen Omux under the same OS account and profile to reconnect to the original shells and coding agents, including inactive workspaces. Each helper keeps up to 2,097,152 UTF-16 code units of replay text (at most 4 MiB of text, excluding runtime overhead). It divides that budget equally across open panes, capped at 262,144 units each. At the 16-pane limit each retains its newest 131,072 units. A busy pane discards its own oldest output first. Omux shows a notice when it drops older output. If the previous shell is gone, choose **Restart Shell** to start a new one.

Choose **End sessions and quit** to end the shells, or close an individual pane to stop its shell. On Windows, the helper exits when the desktop is closed and the final retained shell ends. If a pane reports a helper error, the workspace stays available and **Restart Shell** tries the connection again. End work before upgrading or restarting the operating system. Sessions do not survive a reboot or termination of the helper. Development runs without the bundled runtime use the earlier tray option.

#### Verify that Bash survives an Omux restart on Linux

1. In the installed Linux preview, open a new Bash pane for this check. Run the following and note the PID.

   ```bash
   omux_demo_pid=$$
   printf 'Bash PID: %s\n' "$omux_demo_pid"
   ```

2. Close the Omux window. In **What should happen to running terminals?**, choose **Quit and keep sessions**.
3. Reopen Omux under the same Linux account and Omux profile. Return to the same workspace and pane, then run the following.

   ```bash
   printf 'Bash PID: %s (before quit: %s)\n' "$$" "${omux_demo_pid:-unset}"
   ```

   Both numbers should match the PID from step 1. A fresh Bash shell shows `unset` for the saved value.

4. Run `exit` in the test pane to end that shell. To end all running terminals, save your work, close Omux and choose **End sessions and quit**. Rebooting Linux also ends retained sessions.

Run the process-level test on Windows or Linux with `node --test test/persistence.test.cjs` from this directory after installing dependencies. It uses a disposable workspace and an interactive Node job.



Open **Commands** or press **Ctrl+Shift+P** for project actions from [omux.json](../README.md#agent-tools-in-local-preview-builds), Claude Code Teams in one terminal, Ghostty appearance settings and staged or unstaged Git review. Click a changed line to add feedback. Copy your prompt before closing the review because notes are temporary. A terminal bell marks its workspace in the sidebar. Select the workspace, click its terminal or type to mark it read. The toolbar bell keeps the last 100 alerts for the current window.

In Web Preview, open a local page and click **Pick** to inspect an element. Review the captured snippet before copying it. Page text may contain private information.

## Start a workspace

1. Use **Open Folder…** to select the starting directory. Opening a different
  folder closes the existing shells after confirmation.
2. Use the shell picker to choose **PowerShell**, **Windows PowerShell**,
   **Command Prompt**, or an installed **WSL** distribution. **PowerShell**
   prefers PowerShell 7 and uses the built-in shell when PowerShell 7 is absent.
   Choose **Windows PowerShell** to open the built-in shell directly.
3. Click **New Tab** for another terminal or **Split Right** or **Split Down**
   to keep two terminals visible. The picker applies to the new terminal.
4. Click a pane to focus it. Drag the divider or focus it and use the arrow keys
  to resize. Use `Ctrl+C` to interrupt the active command and `Ctrl+V` to paste.
5. An exited pane keeps its output visible. Use **Restart Shell** to open a fresh
  shell. If a saved project folder is missing, use **Open Folder…** and choose
  its new or restored location. Omux opens fresh shells in your saved tabs and
  splits using their original shell profiles.

Select a workspace and use **Rename**, **Move up** or **Move down** in the sidebar. Names and order persist locally. Rows show the project path, available Git details and activity. A running pane shows **Idle** after 15 seconds without activity. A quiet process can still be working. New tabs use the repository or folder name with a number for duplicates. Use **Add folder** for another project. Closing a live shell asks for confirmation even when it appears idle. Select text and press Ctrl+C to copy. Hold Shift while selecting if an agent captures the mouse.

## Connect Android to Windows

**Trusted Session** is optional for a phone paired in **Strict Mode**. In Mobile Access, select that phone and choose 15 minutes, 1 hour or 8 hours. On Mac, turn off Current workspace only before pairing for control. On Android 11 or later, tap Unlock, verify with a strong biometric, then tap again to send. Returning from the background requires verification again. If unavailable, choose End trust now on the desktop to return to Strict Mode. Older clients still need desktop approval.

Trust allows commands as your desktop user across all open terminals. The biometric check is local to the Android app. A compromised phone could send commands during the grant. File uploads and explicit permission decisions still require desktop review. Shell text can perform sensitive actions that Omux cannot identify. Expiry or End trust now returns to per-action review. Revoke or disconnect to remove access entirely. Locking the desktop or quitting ends trust. Running jobs continue.

Use a preview with **Mobile access** and a matching Android companion. On the PC, choose a reachable private IPv4 address or **Built-in Tailscale**, then choose View Only or Strict Mode. Authorize Tailscale if prompted. Scan the invitation in Omnix on Android within two minutes. Compare the code and approve only your phone. Strict Mode allows reviewed commands and file writes across all open terminals. Pair one phone per session. Stopping access, locking Windows or quitting ends the pairing.

With control enabled, share a local development server port for up to 15 minutes. Stop sharing before switching servers on the same port.

### Received files

**Upload** saves up to 64 MiB per file to the terminal's starting project folder
or an existing subfolder. Changing directories inside the shell does not change
the upload destination.

In **Received**, choose **Copy path** or **Show in folder** to locate an upload.
**Open** displays common images, supported videos or plain text in a side panel.
Double-click the filename or focus it and press F2 to rename it on a drive that
supports hard links. **Delete** moves the selected file to the Recycle Bin after
you confirm. **Clear history** empties the Received list and leaves uploaded
files in their current folders.

Android's **Sent files** keeps the original path. It can paste that path without
pressing Enter while the file is still available in **Received**. For example,
if you moved `notes.txt` to an `archive` folder in File Explorer, use the path
from its new location. If you renamed the file in
**Received**, use **Copy path** there to get the updated path. If you cannot
find the file on the desktop, upload it from the phone again to create a new
Received entry. WSL path pasting assumes default drive mounts.

Temporary attachments keep their original expiry after **Clear history**.
Omux removes them after 15 minutes or when phone access ends. Use **Upload**
to save a file you want to keep.

Use **Account** to sign in through the browser. Omux stores the encrypted session under the current Windows user profile and waits for refresh on normal quit. Signing out removes the session. Phone pairing is separate from account sign-in.

WSL profiles appear after Omux checks for installed distributions. To set one
up, follow Microsoft's [WSL installation guide](https://learn.microsoft.com/en-us/windows/wsl/install),
start the distribution once, then reopen the shell picker. Omux opens the
translated project directory when the selected distribution can access it. With
no project, or if Linux cannot open the directory, the shell starts in the
distribution's home directory. Omux shows a message in the pane when it falls back.
If a WSL shell fails to start, choose **Use PowerShell** in that pane to switch
its saved profile and keep the tab or split.

### Keyboard shortcuts

| Action | Shortcut |
| --- | --- |
| New tab | `Ctrl+Shift+T` |
| Split right | `Ctrl+Shift+D` |
| Split down | `Ctrl+Shift+E` |
| Previous or next tab | `Ctrl+Page Up` / `Ctrl+Page Down` |
| Focus the previous or next pane | `Ctrl+Shift+Page Up` / `Ctrl+Shift+Page Down` |
| Close the active pane | `Ctrl+Shift+W` |

The shortcuts work with a terminal or toolbar control focused. Tab and pane
navigation wrap at the ends. Closing a tab's final pane closes that tab, and
closing the final tab opens a fresh terminal.

## Build from source

Use Windows 11 x64, Node.js 22.12 or newer, npm with optional dependencies, and Go 1.27.5 for packaging. From the repository root:

```powershell
Set-Location Windows
npm.cmd ci
npm.cmd run check
npm.cmd test
npm.cmd run build
npm.cmd start
```

The build bundles the renderer and artwork locally. To build an installer,
install NSIS 3.11 or newer and put `makensis` on PATH or set `MAKENSIS` to its
full path. Run `npm.cmd run package:windows` to create the setup executable
and checksum in `Windows/preview/`. This command can also build the Windows
installer from macOS with NSIS installed and OMUX_WINDOWS_NODE pointing to the matching node-win-x64 package’s bin/node.exe. Packaging bundles the Node transport and the Go network helper.

## Verify the preview

The Windows CI job installs the packaged app, exercises PowerShell input,
multiline paste, Command Prompt in a second pane, Ctrl+C, keyboard navigation and layout actions, resizing, reopening
the saved layout, and uninstall. It uploads the download after those checks
pass. The artifact includes the checksum and a verification record with the
runner OS and commit. Run the same installer test from a disposable Windows
account with `pwsh -File ./scripts/test-installer.ps1` after packaging.
CI also runs `pwsh -File ./scripts/test-installer-upgrade.ps1` to check
an upgrade at the registered path, rollback, and silent cancellation while
Omux is open.

CI also builds an installer from a pinned earlier revision and gives it a
distinct test version. The installer suite verifies its checksum, creates a
split workspace in that build, and upgrades it in the same directory with the
app closed. It checks that the saved layout survives, the Start menu shortcut
and uninstall registration point to the candidate, and uninstall preserves
the workspace. It also deliberately checks for a stale version to verify
that a registration failure identifies its stage and cleans up the disposable
install. Both versions and their checksums appear in the verification record.

For the [clean Windows 11 check](https://github.com/Omnix-hq/omux/issues/56),
use a fresh x64 VM and a standard user. Install the artifact, launch from
Start, open a folder containing spaces and Unicode, and run independent
commands in a PowerShell and a Command Prompt pane. Reopen the app to verify
the layout and then uninstall from Windows Settings. Record the Windows
build and the workflow run.

`node .\scripts\verify-desktop.cjs` also checks a fresh source copy from a path
with spaces and Unicode. The desktop renderer runs sandboxed, and only the
privileged Electron process starts and owns the ConPTY sessions.

## Preview a local web app

Run your development server in a terminal, click **Web Preview**, enter its
HTTP or HTTPS URL or a port such as `3000`, and click **Open**. A port by
itself opens its HTTP address on `localhost`. The page opens beside the
terminal. Supported addresses use `localhost`, `127.0.0.1`, or `[::1]`. If the
server stops, restart it and click **Reload**. Click **Close** to give the
terminal the full workspace again.

The preview uses a separate browser session. It blocks off-loopback redirects,
new windows, and downloads. Assets served by the local development server can
use HTTP, HTTPS, or local WebSockets, and HTTPS uses standard certificate
validation.

The installer smoke test starts a local server, loads the preview from localhost
and a loopback IP, tests recovery after a restart, and verifies that a redirect
off the local machine is blocked. It also checks that the preview can close and
that its page has no terminal bridge.

## Linux x64

The Linux preview shares the Windows desktop interface and uses native Linux shells. Use a glibc x86-64 desktop with GTK 3, NSS, a configured desktop keyring for account storage and support for Chromium sandboxing. Download the matching installer and SHA256SUMS.txt from the same published release and verify its checksum. As your regular desktop user run, for example, `sh omux-linux-x64-0.2.0.run`. Launch **Omux** from Applications or run `~/.local/bin/omux`. The installer switches `~/.local/opt/omux/current` to the new installation and registers a desktop entry. Use `--install-only` to skip launching.

To build from this directory on Linux x64, install Node 24, npm, Go compatible with NetworkHelper/go.mod and tar. Run `npm ci --ignore-scripts`, `npm run package:linux` and `bash scripts/check-linux.sh`. The smoke test uses a disposable home directory. Cross-builds can supply an x64 Linux Node binary via `OMUX_LINUX_NODE`.

## Desktop updates

In update-enabled Windows and Linux builds, use **Updates** at the bottom left to check manually or enable automatic downloads. A new release adds a persistent download action and a desktop notification when allowed. Save your work before confirming installation and restart. [Release signing and setup](../docs/app-updates.md)

## Managed distribution

The Store and Debian layouts disable the standalone installer. These targets require a clean checkout with the dependencies described above. Run all commands in this directory.

### Microsoft Store

Reserve Omux in Partner Center and copy the exact Product identity values. On Windows x64 install the Windows SDK and Python with Pillow. After npm ci --ignore-scripts, use PowerShell to run

```powershell
./scripts/build-store.ps1 -IdentityName $Name -Publisher $Publisher -PublisherDisplayName $DisplayName
```

The script builds preview/Omux-x64.msix. The Store package uses a nonzero major version and a reserved zero revision. Its full-trust capability supports native shell and PTY processes. Validate installation, terminal launch, uninstall, pairing and updates on Windows, run the Windows App Certification Kit, and review the full-trust declaration before submission. Never submit a local test identity.

### Debian and Ubuntu x64

On Linux with dpkg-deb, generate a fresh managed payload and repository directory for each release.

```sh
work=$(mktemp -d)
OMUX_MANAGED_LAYOUT="$work/layout" npm run package:linux
bash scripts/package-deb.sh "$work/layout" "$work/repository" "$(node -p 'require("./package.json").version')"
cd "$work/repository"
gpg --local-user "$APT_FINGERPRINT" --clearsign -o InRelease Release
gpg --local-user "$APT_FINGERPRINT" --armor --detach-sign -o Release.gpg Release
gpg --export "$APT_FINGERPRINT" > omux-archive-keyring.gpg
gpgv --keyring "$PWD/omux-archive-keyring.gpg" InRelease
```

Host the complete directory over HTTPS. Refresh the signed metadata before the 30-day expiry. Verify the public key fingerprint through a separate trusted channel. Install only the public keyring in /etc/apt/keyrings/omux.gpg with mode 0644. Configure a flat repository using the actual published URL in place of the example below.

```text
deb [arch=amd64 signed-by=/etc/apt/keyrings/omux.gpg] https://example.invalid/omux/ ./
```

Use apt update and apt install omux. Do not use trusted=yes or disable signature verification. APT authenticates its repository metadata and package hashes. A standalone .deb opened directly does not use this trust mechanism.
