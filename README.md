<p align="center">
  <img src="docs/branding/omux-icon.png" width="108" height="108" alt="Omux app icon">
</p>

<h1 align="center">Omux</h1>

## 0.2 preview workflow

1. Open a repository. Use GitHub to browse issues, Changes to review a diff, or Omnix to share tasks, decisions and initiatives with Android.
2. Pair a phone and choose View Only, Strict Mode or a time-limited Trusted Session. Strict Mode asks on desktop for each input or upload. Open Received to locate transferred files.
3. In installed Windows and Linux previews, choose **Quit and keep sessions** to leave shells and agents running locally. Phone access stops. Reopen the same profile to reconnect. **End sessions and quit** stops the processes. Rebooting or stopping the helper ends continuity.

These features describe the development build. Check [published assets](https://github.com/Omnix-hq/omux/releases) before installing.

<p align="center">A native macOS terminal workspace with split panes, local web previews, and paired mobile access.</p>

<p align="center">
  <a href="https://github.com/Omnix-hq/omux/actions/workflows/build.yml"><img alt="Build and test workflow" src="https://github.com/Omnix-hq/omux/actions/workflows/build.yml/badge.svg?branch=main"></a>
  <a href="https://github.com/Omnix-hq/omux/releases"><img alt="Omux release version" src="https://img.shields.io/github/v/release/Omnix-hq/omux?include_prereleases"></a>
  <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/badge/license-MIT-blue"></a>
</p>

<p align="center">
  <a href="https://omux.site">Website</a> ·
  <a href="#get-started">Get started</a> ·
  <a href="#workflows">Workflows</a> ·
  <a href="#architecture">Architecture</a> ·
  <a href="#build-and-release-automation">Build and release</a> ·
  <a href="#community">Community</a>
</p>

## Part of the Omnix ecosystem

Omux hosts terminals on your Mac. Pair it with [Omnix App](https://github.com/Omnix-hq/Omnix-App) to reach them from your phone. You can run [Omnix CLI](https://omnix-cli.site) in an Omux terminal and optionally link the CLI to the [hosted Omnix workspace](https://www.omni-x.co.in/). [Explore the Omnix ecosystem](https://www.omni-x.co.in/ecosystem).

## Explore Omux

Keep a shell, the browser preview it serves, and the files you’re editing in one workspace. When you step away, open a paired Android phone or iPhone to see what’s running and respond to terminal prompts.

![Omux on macOS with the Acme API running in a terminal beside its response in the built-in browser](docs/screenshots/macos-workspace.jpg)

See the [macOS editor and Files panel](docs/user-guide.md#desktop-controls) in the user guide. Recreating the documentation images? Use the [repeatable screenshot demo](docs/screenshot-demo.md).

## Get started

| Platform | Download or build | Requirements |
| --- | --- | --- |
| Windows preview | [Install Omux and open your first workspace](Windows/README.md) | Windows 11 x64. PowerShell, Command Prompt, WSL, and a collapsible Windows sidebar with branch, activity and folder details. |
| Linux preview | [Install the Linux desktop app](Windows/README.md#linux-x64) | x86-64, glibc, GTK 3, desktop keyring recommended |
| macOS | [Download the preview ZIP](https://github.com/Omnix-hq/omux/releases) or build below | macOS 14+. The preview ZIP is Apple Silicon. |
| Android | [Get the Android app on GitHub][omnix-mobile-latest] ![Latest Omnix Android version][omnix-mobile-version] | Android 8.0+ on ARM64 |
| iPhone | [Build and run the Xcode project](Mobile/README.md) | iOS 17+, compatible Xcode, and device signing |

The 0.1.0 and 0.1.1 Mac downloads use ad-hoc signing and were released without notarization. [Omux release notes and checksums](https://github.com/Omnix-hq/omux/releases)

Starting with v0.2.0, update-enabled desktop builds announce new releases and keep a download button at the bottom left. Enable automatic downloads from the **Omux** menu on Mac or **Updates** on Windows and Linux. Save work before installing and restarting. [In-app updates](docs/app-updates.md)

[omnix-mobile-latest]: https://github.com/Omnix-hq/Omnix-App/releases/latest
[omnix-mobile-version]: https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Fapi.github.com%2Frepos%2FOmnix-hq%2FOmnix-App%2Freleases%2Flatest&query=%24.tag_name&label=Omnix%20Android

<details>
<summary>Build the Mac app from source</summary>

Install Swift 6.2 or later.

```sh
git clone https://github.com/Omnix-hq/omux.git
cd omux
./scripts/build-app.sh
open dist/omux.app
```

The build fetches SwiftTerm through Swift Package Manager. Use `./scripts/build-app.sh release` for an optimized build. See the [build and signing guide](docs/user-guide.md#build-and-run).

</details>

## Organize terminal workspaces

On Mac, automatic names follow the focused local terminal’s repository, including linked worktrees. Duplicate names get numbers in creation order. A custom name takes priority. Closing a workspace with a detected job or open agent asks for confirmation. Drag to select output and press Command-C to copy while the terminal updates.

After a local rebuild, macOS may ask for Keychain access to restore your saved sign-in. Verify the app before granting access.

Command-Q waits for an in-progress session refresh and retries a pending Keychain save. If saving fails, cancel quitting and choose **Account → Save Sign-In Again**. Quitting ends live mobile connections. **Sign Out** removes the saved account.

On Mac and Windows, choose **Received** to copy a path or reveal a file. **Open** previews supported files in the right panel. Double-click the filename to rename it in place. **Delete** asks before moving the file to Trash or the Recycle Bin. Clearing history keeps the files. The phone retains the original transfer path after desktop changes. On Android, open **Sessions → Sent files** or **Options → Sent files** inside a terminal. Select a file and choose **Copy path** or, inside a writable terminal, **Paste in terminal**. Review the pasted path before pressing Enter. The phone list is scoped to the current account and computer pairing. Pairing again with a new QR code can start a new list.

Each list keeps up to 200 recent paths from confirmed transfers. Upload saves to the active terminal directory or the existing subfolder you select. Temporary attachments use a private omux-mobile folder under the Mac temporary directory and last up to 15 minutes while access remains active. Clearing history on one device leaves files and the other device’s list untouched.

On Mac, open the listening ports menu and share a port with paired phones. In Android **Sessions → Previews**, select the shared port. Stop sharing from the same Mac menu.

On Android, choose **Save and paste** to insert the saved Mac file path into the active terminal without pressing Enter. Check the path and add instructions before submitting to an agent that can read the file. Choose **Save only** to store the file without changing terminal input. The confirmation shows the final Mac path. Shared phone previews support local servers on IPv4 and IPv6 loopback. Share the port again after restarting Omux.

On Mac, right-click a workspace in the sidebar to rename it or move it up or down. The sidebar shows activity, the folder and available Git details. The paired phone and `omuxctl workspaces` follow the Mac sidebar order, including pinned workspaces, as soon as the workspace window appears. Updated clients and hosts accept files, photos and videos up to 64 MB each in writable local terminals.

The [Windows preview](Windows/README.md#start-a-workspace) saves workspace names and order locally. Builds with **Mobile access** can pair one Android phone per session, share a development server and receive uploads. See [Windows setup](Windows/README.md#connect-android-to-windows).

## Agent tools in local preview builds

Open the command palette with **Cmd+Shift+P** on Mac or **Ctrl+Shift+P** on Windows and Linux. In the workspace folder, save an optional `omux.json` file with single-line commands.

```json
{"commands":[{"name":"Tests","command":"npm test"}]}
```

Choose **Project · Tests**, review the text and destination, then choose **Insert**. Omux does not press Return. Only insert commands into a clean shell prompt in a project you trust. Configuration files are limited to 64 KiB and the first 48 entries.

- **Attention**. On Mac, the left sidebar shows a bell and alert summary beside the workspace. Visiting that workspace or clicking its terminal clears its unread indicator. Notifications keeps the history. Windows and Linux show terminal bells in the sidebar. Select the workspace to clear its badge and open the toolbar bell for recent alerts. Pin workspaces with the pin button.
- **Claude Code Teams**. Choose this palette action in a local terminal. On Mac you can also run `omuxctl claude-teams`. This starts Claude Code in its experimental in-process teammate mode. Claude Code must be installed. Teammates share the lead terminal.
- **Appearance**. Use **Use Ghostty** in Mac terminal settings, or the Ghostty command for this session on Windows and Linux. These read supported colors and font settings from `~/.config/ghostty/config`. Mac also offers opt-in Metal rendering for new SwiftTerm views.
- **Review on Mac**. Choose **Changes** in the workspace sidebar. Switch between staged and unstaged files, select a file, and use the comment icon beside a diff line. Open **Review History** to see the file and diff line for new comments. Review is limited to the first 256 KB. Use **Agent** to prepare a prompt for your coding agent. Check it for private information before sharing. **Pull Request Status** shows failed checks and PR feedback. On Windows and Linux use **Git · Review** for temporary notes.
- **Commit and publish on Mac**. Stage files in GitHub Desktop first. Choose **Changes → Commit** to review all staged files in this repository, even when viewing a single file. Paste an agent draft or enter your own title and description. Confirm to commit locally. Publish or push your branch yourself in GitHub Desktop. Choose **Changes → Draft PR** to compare that published branch with the repository default branch, then confirm to create a draft on GitHub. Omux does not push the branch. Sign into the GitHub CLI with `gh auth login` for GitHub actions.
- **Windows and Linux**. The sidebar includes GitHub, Changes and Omnix work lists. Background phone approvals require an explicit decision in Strict Mode. In installed builds, choose **Quit and keep sessions** to exit the desktop and phone access while a local helper keeps shells and agents running. Reopen Omux to reconnect, or choose **End sessions and quit** to stop the shells. See the [desktop guide](Windows/README.md#agent-preview-on-windows-and-linux).
- **Tasks on Mac**. Click **GitHub** in the sidebar to open issues for the current repository. Select All, Open or Closed, load more results and filter loaded pages by title or number. Choose a folder for a workspace or review an agent prompt.
- **Omnix**. Open Omnix from the Mac sidebar with your signed-in Omnix account. Pick a workspace or subspace and browse Tasks, Decisions or Initiatives. Filter by title or choose Assigned to me for tasks. Click a title to open it in Omnix or choose Workspace on a task to start work in a local folder.
- **Background approvals**. On an unlocked Mac, Omux brings one-time phone approval requests forward even when another app is active. Inspect the terminal and action before choosing Allow once. Return denies the request, and unanswered prompts expire after 90 seconds. Locked sessions remain suspended.
- **Paired Android review**. In **GitHub**, **Omnix** or **Changes**, select **Share with phone**. Check the content before sharing. The selected diff or filtered results become readable for ten minutes by all currently paired phones authorized for this workspace. Stop sharing to prevent future reads. Existing copies remain on devices. In Android Sessions choose GitHub, Omnix or Changes and select the workspace. To update the snapshot share again on Mac and refresh on Android. A writable device can send text from Changes. In the corresponding Mac commit or draft PR editor choose **Import phone draft** and review before confirming. Resharing Changes or expiration clears pending drafts.
- **Design Mode**. In a nonprivate Mac localhost browser tab choose **Design Mode · Pick Element**. In Windows or Linux Web Preview choose **Pick**. Select an element, check the selector, filtered markup and computed styles for private content, then copy. Escape cancels.
- **History on Mac**. Open Browser Bookmarks → History to load a Chrome history export, Firefox session JSON or newline-separated URLs into one new tab. Up to 40 HTTP(S) entries are kept without queries or fragments. This does not restore logins or read installed browser profiles.

## Workflows

| What you want to do | How it works |
| --- | --- |
| Keep related work together | Open a workspace for a project, split the terminal with **⌘D**, and add browser or editor tabs. |
| Review a local web app | Run the server in a terminal, then open its localhost URL in the workspace browser. |
| Return to a running session | Quit and reopen Omux to reattach to a live shell and recover recent output. Sessions last until the shell exits or the Mac restarts. |
| Work on a remote project | Use **File → Connect a Workspace** for SSH, local tmux, or tmux over SSH. |
| Work with Git or Codex | Inspect changes and pull request status, or drop an image into a local Codex session. |
| Connect your own tools | Use `omuxctl` to list workspaces, control panes, or send a notification. |

[Desktop controls](docs/user-guide.md#desktop-controls) · [Native windows and remote workspaces](docs/user-guide.md#native-windows-and-remote-workspaces) · [Local command line](docs/user-guide.md#local-command-line)

### Connect a phone

1. On the Mac, open **Mobile Access** and enable sharing.
2. In Omnix on the phone, choose **Omux → Add device** and scan the pairing QR code or paste its link. Enter the code shown on the phone in Mobile Access on the Mac.
3. Select a terminal to read its output and send input.

<p align="center">
  <img src="docs/screenshots/android-terminals.png" width="240" alt="Android app listing the terminal on the paired Mac">
  <img src="docs/screenshots/android-terminal.png" width="240" alt="Android companion showing live terminal output and command input">
</p>

These screenshots show the Android app paired to the Mac workspace above. For access away from home, keep Omux running on an awake, unlocked Mac and connect both devices through a reachable private network such as Tailscale. [Mobile access guide](docs/user-guide.md#pair-a-phone)

Open the Omux menu bar icon for Mobile Access, paired device counts, remote connection controls and Quit. Local network addresses appear first. Choose the network before creating a QR code. To change networks, turn Mobile Access off and pair again.

Build the optional Mac integration with `OMUX_EMBEDDED=1 ./scripts/build-app.sh` using Go 1.27.5. In **Mobile Access**, enable access, leave the installed Tailscale toggle off and choose **Start Built-in Tailscale**. Sign in when prompted and select **Built-in Tailscale** in the network picker. The helper registers a separate private device named `omux-mac` and keeps its identity in `~/Library/Application Support/Omux/network`. Only Omux pairing and device listeners use it. Turning off Mobile Access or quitting Omux stops the helper. A separate Mac VPN remains under your control. Your remote phone still needs access to the same Tailscale network.

On an ARM64 Android build with the optional helper, open **Omux → Account → Remote access → Connect built-in Tailscale**. Confirm, sign in to the same private network as the Mac and wait for Connected. Pair using the numeric Tailscale address in the Mac QR code. This registers `omux-phone` and keeps its identity in app storage excluded from backup. It carries Omux traffic without changing Android’s VPN. Use **Disconnect built-in Tailscale** to stop it. Leaving Omux for Omnix or signing out also stops it. Switching to the browser for sign-in keeps it running. Starting again can reuse the device identity. Remove the device in Tailscale to revoke it. Existing system VPNs and their indicators remain under your control.

For the installed app option, **Connect Tailscale for remote Macs** is optional. Omux requests a connection from the configured Tailscale app only when trying a Tailscale address and no active VPN is detected. Opening Omnix or pairing over local Wi-Fi leaves the VPN alone. Android shows VPN status. Disconnect in Tailscale when finished.

See the [Android helper build instructions](Android/README.md#optional-built-in-networking).

## Architecture

```mermaid
flowchart LR
    Shell["Shell or CLI program"] <-->|"PTY input and output"| Host["Omux PTY helper"]
    Host <-->|"Live stream and replay"| Desktop["Omux on macOS"]
    Desktop <-->|"Local control socket"| CLI["omuxctl"]
    Desktop <-->|"Paired TLS · terminal input and output"| Phone["Android or iPhone"]
    Desktop -->|"Optional sign-in and device registration"| Directory["Omnix / Supabase"]
    Phone -->|"Optional account discovery"| Directory
```

Account discovery lists available Macs. Pairing is confirmed on the Mac, and each phone authenticates with its own device key. Terminal traffic goes directly between the Mac and phone.

| Component | Source |
| --- | --- |
| macOS workspace and terminal view | [Sources/Omux](Sources/Omux) |
| Persistent terminals and local controls | [Sources/OmuxPTY](Sources/OmuxPTY), [Sources/OmuxControl](Sources/OmuxControl) |
| Session transport and account integrations | [Sources/OmuxSessions](Sources/OmuxSessions), [Supabase](supabase) |
| Mobile companions | [Android](Android), [iPhone](Mobile) |

## Build and release automation

```mermaid
flowchart LR
    PR["Pull request, main push, or manual run"] --> CI["Build and test"]
    CI --> Mac["Build and test macOS app"]
    CI --> Win["Build and test Windows x64 installer"]
    CI --> APK["Build Android debug APK and run unit tests"]
    CI --> iOS["Build iPhone app for Simulator"]
    CI --> Pair["Check pairing with Omnix App"]
    Tag["Version tag v*"] --> Pack["Package notarized Mac ZIP and signed appcast"]
    Tag --> Installer["Build and test Windows x64 installer"]
    Pack --> Verify["Checksum desktop release files"]
    Installer --> Verify
    Mobile["Latest Omnix-App release"] --> Draft
    Verify --> Draft["Draft GitHub prerelease"]
    Draft --> Review["Maintainer reviews and publishes"]
```

| Workflow | Trigger | Output |
| --- | --- | --- |
| [Build and test](.github/workflows/build.yml) | Pull requests, pushes to `main`, or manual run | macOS app and Swift tests, Windows x64 installer and verification record, [iPhone simulator build](Mobile/README.md#simulator-build), Android debug APK and unit tests, and Omnix App pairing compatibility |
| [Security regressions](.github/workflows/security-regressions.yml) | Pull requests, pushes to `main`, or manual run | Account-isolation SQL tests and offline push delivery tests |
| [Dependency review](.github/workflows/dependency-review.yml) | Pull requests | Blocks new dependencies with moderate or higher known vulnerabilities |
| [CodeQL](.github/workflows/codeql.yml) | Pull requests to `main`, pushes to `main`, weekly, or manual run | Swift, Java/Kotlin, and JavaScript/TypeScript code scanning |
| [Package preview release](.github/workflows/release.yml) | A pushed `v*` tag | Notarized Apple Silicon ZIP, signed macOS appcast, Windows and Linux x64 installers, signed desktop update manifest, checksums, and a link to the latest Omnix-App release |

For a local iPhone build, follow the [manual simulator build instructions](Mobile/README.md#simulator-build).

For new, attested Omux Mac ZIPs, use `gh attestation verify <file> --repo Omnix-hq/omux`. For an older attestation, verify against its original signing repository and provenance; the repository transfer does not re-sign existing archives. Ad-hoc previews without attestations must be checked against their published checksums. Use the checksums published with the [Omnix-App release][omnix-mobile-latest] to verify its APK.

## Community

- **Ask a question** in [GitHub Discussions Q&A](https://github.com/Omnix-hq/omux/discussions/14).
- **Propose a decision** in the [project decision log](https://github.com/Omnix-hq/omux/discussions/13). Include the problem, proposed behavior, trade-offs, and verification.
- **Pick an issue** from the [contributor backlog](https://github.com/Omnix-hq/omux/issues), including [good first issues](https://github.com/Omnix-hq/omux/labels/good%20first%20issue).
- **Send a patch** using the [contributing guide](CONTRIBUTING.md) and [code of conduct](CODE_OF_CONDUCT.md).
- **Report a vulnerability privately** using the [security policy](SECURITY.md).

## Thanks to our contributors

Thanks to everyone who has contributed a merged pull request to Omux.

[View contributor credits and merged PR totals](https://github.com/Omnix-hq/omux/blob/contributor-credits/CONTRIBUTORS.md).

## License and credits

Omux is available under the [MIT License](LICENSE). The macOS terminal uses [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm).

### v0.2.0 security and distribution

On Mac, select **Account** to open the Omnix sign-in page in your default browser. Choose Google or verify an existing account by email code. If you close the tab, select **Account → Reopen Sign-In Page** while sign-in is pending. After verification, Omux returns to the foreground. **Create an account** opens registration in a separate tab. For Google, allow the Supabase callback `app.omux.desktop://auth/callback/*`. On Windows and Linux, use the email code under **Account**. A desktop account alone does not authorize a phone. Keep access view-only unless you need to send input. In Strict Mode, keep Omux in front and approve each input or upload on the desktop. The desktop rejects remote overwrite requests and certain ambiguous inputs. Review even a single return key against the visible terminal because it can submit earlier text. A local approval cannot guarantee that an arbitrary script is safe.

**Trusted Session** is optional for a phone paired in **Strict Mode**. In Mobile Access, select that phone and choose 15 minutes, 1 hour or 8 hours. On Mac, turn off Current workspace only before pairing for control. On Android 11 or later, tap Unlock, verify with a strong biometric, then tap again to send. Returning from the background requires verification again. If unavailable, choose End trust now on the desktop to return to Strict Mode. Older clients still need desktop approval.

In the standalone Android and iPhone companions, choose **Queued questions** while Codex is waiting for an answer. Sending text types it into the current question. Use the return key to submit it. In a Trusted Session, unlock with biometrics and tap again to send. If the prompt changes, refresh before retrying. Strict Mode still asks for desktop approval.

Trust allows commands as your desktop user across all open terminals. The biometric check is local to the Android app. A compromised phone could send commands during the grant. File uploads and explicit permission decisions still require desktop review. Shell text can perform sensitive actions that Omux cannot identify. Expiry or End trust now returns to per-action review. Revoke or disconnect to remove access entirely. Locking the desktop or quitting ends trust. Running jobs continue.

Standalone downloads use the in-app update mechanism. Managed builds use Microsoft Store or APT for updates. [Store and Debian packaging](Windows/README.md#managed-distribution)
