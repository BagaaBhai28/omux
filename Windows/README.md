# Omux for Windows

Omux for Windows is a preview for Windows 11 x64. Open a local project folder,
then use PowerShell, Command Prompt, or an installed WSL distribution in tabs or resizable panes. Omux restores
the project and layout with fresh shells the next time it opens.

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

If setup cannot activate the replacement files, it restores the previous
installation. If setup was interrupted or reports that it could not restore
Omux, close the app and look in the installation directory's parent for the
`Omux.setup-…` folder identified by setup. If it contains `previous`, move
any incomplete installation aside, then move `previous` back to the original
installation path and rerun setup. Workspace data stays under
`%APPDATA%\Omux`. Check any retained backup for files you need before removing it.

[Get the Android app on GitHub](https://github.com/bibek200620/Omnix-App/releases/latest)

## Start a workspace

1. Use **Open Folder…** to select the starting directory. Opening a different
  folder closes the existing shells after confirmation.
2. Use the shell picker to choose **PowerShell**, **Command Prompt**, or one
   of the installed **WSL** distributions. PowerShell uses PowerShell 7 when
   installed and falls back to Windows PowerShell.
3. Click **New Tab** for another terminal or **Split Right** or **Split Down**
   to keep two terminals visible. The picker applies to the new terminal.
4. Click a pane to focus it. Drag the divider or focus it and use the arrow keys
  to resize. Use `Ctrl+C` to interrupt the active command and `Ctrl+V` to paste.
5. An exited pane keeps its output visible. Use **Restart Shell** to open a fresh
  shell. If a saved project folder is missing, use **Open Folder…** to recover.

WSL profiles appear after Omux checks for installed distributions. To set one
up, follow Microsoft's [WSL installation guide](https://learn.microsoft.com/en-us/windows/wsl/install),
start the distribution once, then reopen the shell picker. Omux opens the
translated project directory when the selected distribution can access it. With
no project, or if Linux cannot open the directory, the shell starts in the
distribution's home directory. Omux shows a message in the pane when it falls back.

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

Use Windows 11 x64, Node.js 22.12 or newer, and npm. From the repository root:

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
installer from macOS with NSIS installed.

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
HTTP or HTTPS URL, and click **Open**. The page opens beside the terminal.
Supported addresses use `localhost`, `127.0.0.1`, or `[::1]`. If the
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
