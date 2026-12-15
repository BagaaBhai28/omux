# Omux user guide

[Project README](../README.md) · [Contributing](../CONTRIBUTING.md)

## Build and run

Use macOS 14 or later with Swift 6.2 or later installed. Run these commands from the project directory.

```sh
./scripts/build-app.sh
open dist/omux.app
```

The first build fetches SwiftTerm through Swift Package Manager. Pass `release` to create an optimized local build. With Xcode selected, run `swift test --build-system native` for the desktop and session tests.

Set `OMUX_BUILD_OUTPUT` to stage a build alongside a running copy. For builds distributed outside the Mac App Store, set `OMUX_CODESIGN_IDENTITY` to your Developer ID Application identity and use the same signing team across releases so macOS can recognize the app across updates.

## Organize the sidebar

Right-click a workspace and choose **Rename Workspace…** to give it a recognizable name. The folder stays in place. Use **Move Up** or **Move Down** to reorder workspaces. The sidebar shows activity and available path and branch details. Paired phones with the updated Omnix app follow the sidebar order, including pinned workspaces, when they refresh the session list.

## Desktop controls

| Action | Shortcut |
| --- | --- |
| New macOS window | ⇧⌘N |
| New workspace in the current folder | ⌘N |
| Open a folder in a new workspace | ⌘O |
| Focus back | ⌘[ |
| Focus forward | ⌘] |
| Switch to workspace 1–9 | ⌘1–⌘9 |
| Toggle the Windows sidebar | ⌘B |
| Show terminal alerts | ⌘I |
| Open a terminal tab | ⌘T |
| Open a browser tab | ⇧⌘B |
| Command palette | ⇧⌘P |
| Search open terminals | ⌥⌘F |
| Edit workspace details | ⇧⌘R |
| Previous / next tab in the active pane | ⇧⌘[ / ⇧⌘] |
| Open browser in a right split | ⇧⌘L |
| Focus the browser address bar | ⌘L |
| Reload the browser page | ⌘R |
| Reload the browser page from origin | ⌥⇧⌘R |
| Split to the right | ⌘D |
| Split down | ⇧⌘D |
| Resize focused pane | ⌃⇧H/J/K/L |
| Zoom focused pane | ⌥⌘Return |
| Close the active tab | ⇧⌘W |
| Reopen the most recently closed terminal | ⇧⌘T |
| Toggle the Files panel | ⇧⌘E |
| Save the active file | ⌘S |

The Mac sidebar shows a bell and alert text beside a workspace that needs attention. Select the workspace or click inside its terminal to mark it read. Open Notifications to revisit the alert. Select a workspace in the Windows sidebar to switch to it. The active row is blue. Click **+** to open a new workspace and shell in the current folder, or use the adjacent menu to open a different folder. The arrows navigate your workspace history, and the bell shows terminal alerts.

The macOS menu bar includes terminal alerts under **Notifications**, workspace navigation under **History**, and a keyboard shortcut reference under **Help**.
Hold **⌘** on its own to reveal shortcut hints on the title bar and Windows sidebar. Release it to hide them.

The command palette searches app actions and open workspaces by name, description, or path. Use the arrow keys to select a result and Return to open it. The Windows sidebar menu offers search and compact rows alongside the grouped and attention views.

On quit, omux saves the workspace layout and detaches from running shells. Live sessions last until the shell exits or the Mac restarts. See [Close, reopen, and end a terminal](#close-reopen-and-end-a-terminal) to try the difference between closing a tab and stopping its shell. To start in a specific directory, launch with `open dist/omux.app --args --workspace "$PWD"`.

Open the Files panel on the right to browse the active workspace folder. Its menu creates files or folders, toggles hidden items, and reveals the workspace in Finder. Right-click a directory to create items inside it. Click a UTF-8 text file to edit it in omux. Other files can open in their macOS default apps. Use **Refresh Files** to pick up changes made in a shell or another app. In **Git Changes**, right-click a diff line to add a comment and use **Review History** to see saved notes from previous revisions. **GitHub Review** lets you edit those notes and publish them as a review-level comment through your signed-in GitHub CLI.

![Omux on macOS showing the running demo terminal, the demo.py editor tab, and the Files panel](screenshots/macos-editor.jpg)

Drag an image from Finder onto a local terminal running Codex, or paste a copied screenshot with **⌘V**. Omux sends the image as a terminal paste so the composer can attach it to the draft.

Drag across terminal text to select it, then press **⌘C** to copy. Hold **Option** while dragging to send the drag to a terminal program that uses mouse input.

The in-app browser uses WebKit, searches Google, and accepts local URLs such as `localhost:3000`. Use **Open in Google Chrome** to test the page in installed Chrome. The browser menu also offers **Inspect Page** and importing Netscape-format cookies for the current site into the active profile.

### Close, reopen, and end a terminal

1. Open a disposable workspace and choose **File → New Terminal Tab**. In the default macOS shell (zsh), set a temporary variable and print the shell’s process ID (PID).

   ```sh
   omux_walkthrough=still-here
   printf 'PID %s, marker %s\n' "$$" "$omux_walkthrough"
   ```

2. Choose **File → Close Tab**, then **File → Reopen Closed Terminal**. Run the `printf` line again. The same PID and `still-here` marker show that the shell kept running while its tab was closed.
3. With that terminal open, press **⌘Q** and relaunch the same Omux app from Finder or the Dock. Find the restored tab and run the `printf` line again. The recent output, PID, and marker should all be present.
4. Choose **File → End Terminal Session**. In a separate terminal, run `ps -p 12345 -o pid=,comm=`, replacing `12345` with the original PID. An empty result confirms that the shell exited.

### Native windows and remote workspaces

Use **File → New Window** for a separate macOS window. Right-click a workspace and use **Move to Window** to transfer its panes and running shells. **History → Recently Closed** lists closed windows, workspaces and tabs. **Window → Task Manager** lists the shells in open windows and jumps to a selected terminal.

Use **File → Connect a Workspace** to open SSH, local tmux, or tmux over SSH. SSH uses the Mac’s OpenSSH configuration and host verification. After connecting, open **Files** to browse and edit remote UTF-8 text files or use **SSH Ports** to forward a remote loopback service to the Mac. tmux must be installed on the machine running the session. Choose **View → Mirror tmux Panes** after connecting to see the session’s windows and panes in the main area. The mirror supports splitting, focus, zoom, and live terminal input. **Show Standard Terminal** returns to the original tmux client. Remote mirrors use the SSH connection you already authenticated. [tmux control mode](https://github.com/tmux/tmux/wiki/Control-Mode)

### Local command line

With the updated Omux app open, run the bundled helper from the project directory.

~~~sh
./dist/omux.app/Contents/Helpers/omuxctl workspaces
./dist/omux.app/Contents/Helpers/omuxctl terminals
./dist/omux.app/Contents/Helpers/omuxctl open "$PWD"
./dist/omux.app/Contents/Helpers/omuxctl events
~~~

In new Omux shells, the app sets `OMUX_CTL` to the helper path and `OMUX_TERMINAL_ID` to the terminal ID. For example, run `"$OMUX_CTL" notify "$OMUX_TERMINAL_ID" "Build finished"` to add an alert. Use the helper’s `--help` output for screen, input, split, and status commands. The socket lives in the macOS user's private temporary directory.

Use `omuxctl browser list` to find tab IDs. Local web apps can be tested with the browser helper’s `inspect`, `click`, and `fill` commands. For build scripts, `omuxctl sidebar status build Compiling`, `omuxctl sidebar progress 0.5 Tests`, and `omuxctl sidebar log success "Build finished"` update the current workspace. Right-click its sidebar row to see **Build Status and Log**. Outside Omux, pass `--workspace <id>` to target a specific workspace.

`omuxctl hook-config <codex|claude>` prints lifecycle hook settings. `omuxctl hook-install <codex|claude> <settings.json>` merges the hooks into the JSON file you choose. **Notifications → Agent Inbox** supports resuming Codex, Claude Code, OpenCode, Pi, and Amp sessions by ID.

**Settings → Terminal → Import Profile** accepts Apple Terminal profiles, Ghostty configuration, and iTerm2 color presets. Omux imports supported ANSI colors, terminal text, background, cursor and selection colors, and available fixed-width fonts. See the [Terminal Appearance Import Walkthrough](terminal-appearance-import.md) for step-by-step instructions. **Settings → Shortcuts** supports remapping and two-step chords such as `ctrl+b, d` for the listed actions. [Ghostty configuration](https://ghostty.org/docs/config/reference/)

## Browser sign-in

When signed out, click the account icon in the Mac toolbar. Omux opens a temporary sign-in page in your default browser on this Mac at `127.0.0.1`. Choose **Continue with Google** and allow the browser to open Omux, or enter your existing Omnix email and verification code. Omux saves the session in Keychain and brings the desktop window forward. The sign-in attempt expires in ten minutes. If you close the tab, open Account, cancel the pending sign-in and start again.

**Create an account** opens registration in another tab. Return to the sign-in page after registration. Google requires the Supabase redirect allowlist entry `app.omux.desktop://auth/callback/*`. If the browser lands on the website, use the email-code option and check this setting.

The Omnix project is included in the app. If you use a custom Supabase project on the Mac, enable Google sign-in and register the redirect under **Supabase Project Settings**. [Google sign-in setup](https://supabase.com/docs/guides/auth/social-sign-in/auth-google) · [Redirect URLs](https://supabase.com/docs/guides/auth/redirect-urls)

## Pair a phone

On Android, open the [latest Omnix-App release](https://github.com/Omnix-hq/Omnix-App/releases/latest) and install the Android APK under **Assets**.

1. On the Mac, open **Mobile Access** and choose **Enable Mobile Access**.
2. Select the local network or Tailscale address the phone can reach. Choose **Current workspace only** for view-only access to that workspace, or choose access to all workspaces. Full control lets the phone run commands with your Mac account’s permissions.
3. Choose **Create Invitation**. In Omnix on the phone, use **Omux → Add device** to scan the QR code or paste the invitation.
4. Enter the six-digit code shown on the phone in **Mobile Access** on the Mac. Invitations expire after two minutes.

A signed-in account can show available Macs, and pairing still requires the code. Each paired phone has a separate credential. Use **Revoke** beside a phone or **Turn Off Mobile Access** to disconnect it. Locking the Mac pauses remote access and disconnects phones. Unlocking lets saved phones reconnect without a new invitation. Signing out or turning off Mobile Access revokes pairings.

Scroll terminal output with two fingers, or with one finger on Android. Use **Jump to latest** to follow new output again. Use **Expand command editor** to wrap long commands while editing. In a writable local terminal, use **Upload** to choose files, photos and videos up to 64 MB each with updated clients (16 MB with older versions). Omux saves them in the terminal’s folder or the existing subfolder you choose.

Command-Q waits for an in-progress session refresh and retries a pending Keychain save. If saving fails, cancel quitting and choose **Account → Save Sign-In Again**. Quitting ends live mobile connections. **Sign Out** removes the saved account.

On Windows 11 x64 previews with **Mobile access**, scan the PC invitation in Omnix on Android and confirm the matching code on Windows. Pair again after locking Windows or quitting. Full control enables uploads to the project folder, **Received** in Explorer, **Sent files** on Android and sharing a local development server for up to 15 minutes. Older Windows builds without this control support local workspaces only.

On Mac and Windows, choose **Received** to copy a path or reveal a file. **Open** previews supported files in the right panel. Double-click the filename to rename it in place. **Delete** asks before moving the file to Trash or the Recycle Bin. Clearing history keeps the files. The phone retains the original transfer path after desktop changes. On Android, open **Sessions → Sent files** or **Options → Sent files** inside a terminal. Select a file and choose **Copy path** or, inside a writable terminal, **Paste in terminal**. Review the pasted path before pressing Enter. The phone list is scoped to the current account and computer pairing. Pairing again with a new QR code can start a new list.

Each list keeps up to 200 recent paths from confirmed transfers. Upload saves to the active terminal directory or the existing subfolder you select. Temporary attachments use a private omux-mobile folder under the Mac temporary directory and last up to 15 minutes while access remains active. Clearing history on one device leaves files and the other device’s list untouched.

On Android, choose **Save and paste** to insert the saved Mac file path into the active terminal without pressing Enter. Check the path and add instructions before submitting to an agent that can read the file. Choose **Save only** to store the file without changing terminal input. The confirmation shows the final Mac path.

To handle a supported Codex command permission request from your phone, enable **Allow Codex approvals** for the phone in **Mobile Access → Paired Phones** on the Mac. On Android, tap **Reply** in the notification. On iOS, open the request from **Notifications** in Omnix App. Review the summary and choose **Allow** or **Disallow**. You can also use **Up**, **Down**, **Return**, and **Esc** in the terminal to navigate eligible Codex prompts. Sign-in prompts and other agents’ permission prompts require the Mac.

Update both apps and pair again when moving from the previous pairing protocol.

### Access away from home

Open the Omux menu bar icon for Mobile Access, paired device counts, remote connection controls and Quit. Local network addresses appear first. Choose the network before creating a QR code. To change networks, turn Mobile Access off and pair again.

Build the optional Mac integration with `OMUX_EMBEDDED=1 ./scripts/build-app.sh` using Go 1.27.5. In **Mobile Access**, enable access, leave the installed Tailscale toggle off and choose **Start Built-in Tailscale**. Sign in when prompted and select **Built-in Tailscale** in the network picker. The helper registers a separate private device named `omux-mac` and keeps its identity in `~/Library/Application Support/Omux/network`. Only Omux pairing and device listeners use it. Turning off Mobile Access or quitting Omux stops the helper. A separate Mac VPN remains under your control. Your remote phone still needs access to the same Tailscale network.

On an ARM64 Android build with the optional helper, open **Omux → Account → Remote access → Connect built-in Tailscale**. Confirm, sign in to the same private network as the Mac and wait for Connected. Pair using the numeric Tailscale address in the Mac QR code. This registers `omux-phone` and keeps its identity in app storage excluded from backup. It carries Omux traffic without changing Android’s VPN. Use **Disconnect built-in Tailscale** to stop it. Leaving Omux for Omnix or signing out also stops it. Switching to the browser for sign-in keeps it running. Starting again can reuse the device identity. Remove the device in Tailscale to revoke it. Existing system VPNs and their indicators remain under your control.

For the installed app option, set up and authorize Tailscale on both devices. Select the Mac’s Tailscale address before creating the invitation. Keep the Mac awake and unlocked, with Omux running and Mobile Access enabled. [Connect to devices with Tailscale](https://tailscale.com/docs/how-to/connect-to-devices)

- **Mac:** In **Mobile Access**, enable **Connect installed Tailscale while Omux is open**. Omux uses the installed Tailscale app and disconnects on quit if it started the connection.
- On Android, **Connect Tailscale for remote Macs** is optional. Omux requests a connection from the configured Tailscale app only when trying a Tailscale address and no active VPN is detected. Opening Omnix or pairing over local Wi-Fi leaves the VPN alone. Android shows VPN status. Disconnect in Tailscale when finished.
- **iPhone:** In Apple's Shortcuts app, create an **App** automation for Omnix. Run Tailscale **Connect** on **Is Opened** and choose **Run Immediately**. If you previously set up a **Disconnect** automation on **Is Closed**, disable it to keep the VPN available to your other apps. [Tailscale Shortcuts actions](https://tailscale.com/docs/features/mac-ios-shortcuts/#tailnet-management)

Disconnecting Tailscale can interrupt other apps using the same VPN. Always-on VPN and VPN On Demand have their own operating-system settings.

### Phone previews

With a full-control phone already paired, start an HTTP dev server on your Mac. In the workspace’s listening ports menu, choose **Share port with paired phones**. On Android, open **Omnix Control → Phone previews** in the Omnix app and choose the port to open it in your phone’s browser. The server can bind to Mac loopback. The connection uses your existing Omux pairing and works wherever that pairing is reachable.

Shared ports expire after 30 minutes and must be shared again if the listening service changes. You can also stop sharing a port from the Mac’s ports menu. In Omnix Control, use **Phone previews → Stop preview** to close the phone’s local connection. Sites that use absolute URLs should use relative URLs for resources that need to stay in the preview.

### Mobile builds

- **Android**. Omnix for Android requires Android 8.0 or later on an ARM64 device. See the [standalone Android build instructions](../Android/README.md) for local development.
- **iPhone**. See the [iPhone build instructions](../Mobile/README.md) for Xcode and device signing.

The Omnix Supabase project hosts the sign-in and private [device directory](../supabase/migrations/20261203000000_omux_account_devices.sql). The Mac and phone exchange terminal traffic directly over the encrypted connection.
