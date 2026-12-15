# Publishing in-app updates

On update-enabled builds from v0.2.0, a new stable release triggers a desktop notification when permitted. The bottom-left download stays available until the update is ready. Save work before choosing **Install and Relaunch**.

- **Mac** — Open **Omux → Check for Updates…** or turn on **Automatically Download Updates**. Sparkle can finish a background update when you quit.
- **Windows and Linux** — Open **Updates** at the bottom left to check manually or enable background downloads. Omux checks at startup and every six hours while running. Automatic downloads do not force a restart.

Older builds without a compatible updater need one manual installation from the release page. Local test builds using a temporary key need a manual switch to production builds as well.

## macOS

Before tagging the first update-enabled release, configure these repository secrets in GitHub Actions. [Release workflow](../.github/workflows/release.yml)

| Secret | Value |
| --- | --- |
| `MACOS_DEVELOPER_ID_P12_BASE64` | Base64-encoded `.p12` export of the Developer ID Application certificate and private key |
| `MACOS_DEVELOPER_ID_P12_PASSWORD` | Password for that `.p12` export |
| `MACOS_NOTARY_KEY_BASE64` | Base64-encoded `.p8` App Store Connect team API key with access to notarization |
| `MACOS_NOTARY_KEY_ID` | ID of the API key |
| `MACOS_NOTARY_ISSUER_ID` | Issuer ID for the App Store Connect team |
| `OMUX_UPDATE_PRIVATE_KEY` | Text from Sparkle’s private key export, made with `generate_keys -x` |

Create and back up a dedicated EdDSA key with Sparkle’s `generate_keys` tool. Set the repository Actions **variable** `OMUX_UPDATE_PUBLIC_KEY` to the matching public key from `generate_keys -p`. Keep using the same Sparkle key and Developer ID identity for subsequent releases. Store the private key in the signing environment and a secure backup. [Sparkle signing guide](https://sparkle-project.org/documentation/#3-segue-for-security-concerns)

1. Tag the release to run the packaging workflow. It signs and notarizes the Mac app, generates and verifies `appcast.xml`, and builds and tests the Windows installer from the same tag. The draft contains all three desktop packages, the signed desktop manifest, the appcast, the Windows verification record, and checksums. The appcast points to the Mac ZIP for that specific tag. [Apple’s notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
2. Test the download on a clean Mac. To test the update before exposing it to users, build a copy of the preceding release with an isolated HTTPS feed. Serve the candidate ZIP and a signed appcast that points to it on that HTTPS host. Verify the bottom-left download action, deferring, downloading, and relaunching before promoting the public draft.
3. When ready to offer the update to installed copies, open the GitHub release draft, confirm it contains `appcast.xml` and `omux-macos-arm64.zip`, clear **Set as a pre-release**, select **Set as the latest release**, and publish. The app checks `/releases/latest/download/appcast.xml` on the repository. Drafts and prereleases stay outside that feed. [GitHub release links](https://docs.github.com/en/repositories/releasing-projects-on-github/linking-to-releases)

For a build using your own HTTPS feed, supply the URL and key explicitly. Keep the build number increasing across releases. [Sparkle publishing guide](https://sparkle-project.org/documentation/publishing/)

```sh
OMUX_VERSION=0.2.0 OMUX_BUILD_NUMBER=2 \
  OMUX_CODESIGN_IDENTITY="Developer ID Application: Your Team" \
  OMUX_UPDATE_FEED_URL="$FEED_URL" OMUX_UPDATE_PUBLIC_KEY="$PUBLIC_KEY" \
  OMUX_UPDATE_REQUIRE_SIGNED_FEED=1 \
  ./scripts/build-app.sh release
```

### Repository ownership transfer

New release builds derive their feed URL from the current GitHub repository: `https://github.com/Omnix-hq/omux/releases/latest/download/appcast.xml`. Keep the original repository redirect, Developer ID identity, Sparkle key pair, bundle identifier and increasing build numbers. Before publishing an update, test an older installed update-enabled build against the redirected feed as well as the new feed. Do not re-sign or replace historical release assets simply because ownership changed.

For a custom feed, publish the signed appcast and the exact notarized ZIP it references at the configured HTTPS URLs.

## Windows and Linux

Match the stable tag (for example `v0.2.0`) to the version in `Windows/package.json` and its lockfile. Both x64 builds embed the same `OMUX_UPDATE_PUBLIC_KEY` as the Mac build. The release workflow signs the version, names, lengths and SHA-256 hashes of both installers using `OMUX_UPDATE_PRIVATE_KEY`. Include `desktop-updates.json` alongside both installers in the same stable release. Clients verify the signature before downloading and recheck the installer before starting it. Keep the signing identity stable across releases.

On Linux test the installer as a normal desktop user, including a terminal, keyring access, notification, upgrade and restart. [Linux instructions](../Windows/README.md#linux-x64)

### Windows preview

Confirm the draft includes the Windows x64 setup executable and that its SHA-256 matches the corresponding line in `SHA256SUMS.txt`. Test install, launch, workspace restore, and uninstall on a clean Windows 11 x64 machine using the [Windows verification guide](../Windows/README.md#verify-the-preview). The preview installer is unsigned. The signed update manifest authenticates in-app downloads separately from Windows publisher signing.

## Mobile downloads

Omnix-App publishes the mobile app separately. [Get the Android app on GitHub](https://github.com/bibek200620/Omnix-App/releases/latest) and choose the Android APK under **Assets**. Open **Omux** inside the app to pair with your Mac.

When drafting an Omux release, the workflow looks up the current Omnix-App version and checks for an uploaded `omnix-android.apk` or `omnix-android-debug.apk`. The release notes show a version badge and link to the rolling latest-release page. Publish the APK on Omnix-App before preparing the Omux draft so the link leads to a downloadable app.

Omux release assets and checksums cover the desktop packages and their supporting files. The [standalone Android build](../Android/README.md) is available for local development and CI.

If you installed a standalone Omux APK from an older release, install Omnix separately and pair it with your Mac. The apps have different Android package IDs. Older standalone builds that require an exact pre-transfer GitHub asset URL may reject canonical post-transfer update metadata; use the documented Omnix App download path instead. Do not relax package-signature or checksum verification.

## iPhone

The source-build iPhone companion uses Xcode for installation. A public release would receive app updates through Apple distribution, such as the App Store or TestFlight.
