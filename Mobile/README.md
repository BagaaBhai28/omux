# Omux for iPhone

The iPhone companion connects to a Mac running Omux so you can view terminal output and send input.

On iPhone, choose **Queued questions** while Codex is waiting for an answer. Sending text types it into the current question. Use the return key to submit it. In a Trusted Session, unlock with biometrics and tap again to send. If the prompt changes, refresh before retrying. Strict Mode still asks for desktop approval.

## Build and run

1. Open [OmuxMobile.xcodeproj](OmuxMobile.xcodeproj) in Xcode 26 or later.
2. Select the **OmuxMobile** scheme and choose your team in **Signing & Capabilities**.
3. Select an iPhone running iOS 17 or later and use **Product → Run**.
4. Enable **Mobile Access** on the Mac. Scan the QR code or paste the pairing link. Enter the code displayed on the iPhone in Mobile Access on your Mac.

If Xcode requires a different bundle identifier for your team, check the project’s URL scheme before testing account sign-in. The configured OAuth redirect must match the callback scheme used by the app.

[Mobile access guide](../docs/user-guide.md#connect-using-your-omnix-account) · [Android companion](../Android/README.md)

## Simulator build

The **iPhone simulator build** job in [Build and test](../.github/workflows/build.yml) uses the default Xcode 26 toolchain on GitHub's `macos-26-intel` runner. The job logs the exact Xcode and iOS Simulator SDK versions for each run.

Run the same command from the repository root with Xcode 26 or later and the iOS Simulator SDK installed. It builds the shared scheme without signing credentials or a booted simulator.

```sh
xcodebuild -project Mobile/OmuxMobile.xcodeproj -scheme OmuxMobile \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```
