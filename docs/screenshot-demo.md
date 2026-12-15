# Repeatable screenshot demo

Use the bundled loopback server when recreating the Omux workspace or phone-terminal screenshots. It has no dependencies, keeps no state, and uses only fictional sample data. A live Omnix account is not needed for direct device pairing.

## 1. Build the apps

From a clean checkout, build and open Omux with the existing [macOS build guide](user-guide.md#build-and-run). For a physical companion, follow the [Android build instructions](../Android/README.md) or [iPhone build instructions](../Mobile/README.md).

The demo itself needs only Python 3 from the macOS command-line tools and can run from the repository root:

```sh
git clone https://github.com/Omnix-hq/omux.git
cd omux
python3 --version
```

## 2. Start the loopback server

Run this in an Omux terminal so the same session can be opened on the paired phone:

```sh
python3 scripts/screenshot_demo.py --port 8765
```

The terminal prints:

```text
Omux screenshot demo: http://127.0.0.1:8765/
Serving loopback only. Press Ctrl-C to stop.
```

If port `8765` is occupied, ask the system to choose a free port and use the printed URL in the steps below.

```sh
python3 scripts/screenshot_demo.py --port 0
```

To check the JSON response from another terminal:

```sh
curl -s http://127.0.0.1:8765/api/status
```

The page polls `/api/status` every two seconds, and each request is written to the terminal. There is no database or account state to seed or reset.

## 3. Arrange the desktop view

1. Open the repository workspace in Omux.
2. Keep the terminal running the server visible.
3. Add a browser tab or right split and open `http://127.0.0.1:8765/`. The [desktop controls](user-guide.md#desktop-controls) list the browser shortcuts.
4. Wait until the page shows `status: ok`, then reload once or twice to produce a few request-log lines.

For the cleanest screenshot, use the fictional **Acme API** page and keep only the demo terminal and browser panes in frame.

## 4. Show the same terminal on a phone

1. On the Mac, open **Mobile Access** and enable sharing.
2. Pair directly with the Android or iPhone app using the current QR code or pairing link. Account discovery is optional; do not sign in merely for this demo.
3. Select the terminal running `screenshot_demo.py`.
4. Reload the desktop page and confirm that the request logs appear on the phone.

For a phone-browser image as well as the phone terminal, use **Share port with paired phones** and the existing [phone previews guide](user-guide.md#phone-previews). Shared ports expire after 30 minutes and can be stopped from the Mac ports menu.

## 5. Screenshot checklist

Before capturing:

- [ ] The desktop shows the local sample page and terminal request logs.
- [ ] The phone shows the same live terminal session.
- [ ] The URL is `127.0.0.1` or a temporary shared-preview URL, not a private production host.
- [ ] No pairing QR code, pairing link, account email, token, notification, real customer data, or private repository content is visible.
- [ ] The window and terminal sizes match the intended README or documentation placement.

Record the actual test setup in the pull request or screenshot notes:

```text
Mac: macOS <version>, <chip>, Omux <version or commit>
Phone: <model>, <Android/iOS version>, Omux <version or commit>
Connection: direct pairing / account discovery
Captured: <date>
```

## 6. Stop and clean up

1. Press **Ctrl-C** in the demo terminal.
2. Close the demo browser tab and stop any shared phone preview.
3. Run `clear` in the terminal if the request log should not remain in scrollback.
4. Delete temporary captures, for example:

   ```sh
   rm -f /tmp/omux-demo-macos.png /tmp/omux-demo-phone.png
   ```

To reset the demo while working, stop and restart the server and reload the page. No files or database records are created by the server.
