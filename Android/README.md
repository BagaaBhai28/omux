# Omux for Android

For the public phone app, [download the latest Omnix Android APK](https://github.com/Omnix-hq/Omnix-App/releases/latest) and choose **Omux** inside Omnix to connect to your Mac. This directory contains the standalone Omux Android companion for local development and CI.

In this standalone Android companion, choose **Queued questions** while Codex is waiting for an answer. Sending text types it into the current question. Use the return key to submit it. In a Trusted Session, unlock with biometrics and tap again to send. If the prompt changes, refresh before retrying. Strict Mode still asks for desktop approval.

On an ARM64 Android build with the optional helper, open **Omux → Account → Remote access → Connect built-in Tailscale**. Confirm, sign in to the same private network as the Mac and wait for Connected. Pair using the numeric Tailscale address in the Mac QR code. This registers `omux-phone` and keeps its identity in app storage excluded from backup. It carries Omux traffic without changing Android’s VPN. Use **Disconnect built-in Tailscale** to stop it. Leaving Omux for Omnix or signing out also stops it. Switching to the browser for sign-in keeps it running. Starting again can reuse the device identity. Remove the device in Tailscale to revoke it. Existing system VPNs and their indicators remain under your control.

For the installed app option, **Connect Tailscale for remote Macs** is optional. Omux requests a connection from the configured Tailscale app only when trying a Tailscale address and no active VPN is detected. Opening Omnix or pairing over local Wi-Fi leaves the VPN alone. Android shows VPN status. Disconnect in Tailscale when finished.

## Build and install

Install JDK 17 or later, Android SDK Platform 36, and Android SDK Platform-Tools. Set `ANDROID_HOME` or configure the SDK path in `Android/local.properties` through Android Studio. On macOS, the default SDK location is usually `$HOME/Library/Android/sdk`.

Run these commands from the `Android` directory.

```sh
./gradlew :app:assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

Use Android 8.0 or later. If more than one device is connected, run `adb devices` and select the intended device with `adb -s <serial>`.

On the Mac, enable **Mobile Access**. In Android, choose **Add Device** and scan the QR code or paste the pairing link. Enter the code displayed on Android in Mobile Access on your Mac. For account discovery, sign in to the same Omnix account on both devices. See [pairing and access away from home](../docs/user-guide.md#pair-a-phone).

## Run unit tests

From the `Android` directory, run the same JVM unit tests as the Android CI job. They don’t require an emulator or signing credentials.

```sh
./gradlew :app:testDebugUnitTest
```

On Windows, use `gradlew.bat :app:testDebugUnitTest`. The updater tests use synthetic release metadata, local byte streams, and fake package information. They need no emulator, live release, or signing keys.

## Run on an Android emulator

You do not need a phone to try the app. Create a virtual device in Android Studio, install the debug APK on it, and open Omux without pairing anything.

In Android Studio, open **Tools → Device Manager** and click **Create Virtual Device**. Pick a phone hardware profile, such as Pixel, then choose a system image. An API 36 image matches the SDK the app builds against; any image from Android 8.0 (API 26) up also works, because that is the app's minimum. Download the image from the picker if it is not installed yet, then click **Finish**. Click the **Play** icon next to the device to start it.

With the emulator running, list the attached devices and copy its serial.

```sh
adb devices
```

The emulator appears with a serial such as `emulator-5554`. Build the debug APK and install it on that serial.

```sh
./gradlew :app:assembleDebug
adb -s emulator-5554 install -r app/build/outputs/apk/debug/app-debug.apk
```

Open **omux** from the launcher, or start the main activity from the command line.

```sh
adb -s emulator-5554 shell am start -n app.omux.android/.MainActivity
```

The app opens on the **Devices** screen with an **Add Device** button and an Omnix sign-in option. That screen is the final check: the APK installed and launched, and no Mac pairing is needed to see it.

## Optional built-in networking

Use Go 1.27.5 and set `ANDROID_NDK_HOME` to your NDK root. From the Omux checkout containing `NetworkHelper`, run the following before building either Android app from the same shell.

```sh
export OMUX_NETWORK_LIBS="$(mktemp -d)"
./scripts/build-android-network.sh
```

Build for ARM64 with the normal Gradle commands. The helper must be packaged as `lib/arm64-v8a/libomuxnet.so` and extracted at install time. Leave `OMUX_NETWORK_LIBS` unset for the standard build. Use a fresh directory for each build and only package libraries compiled from trusted source. The app offers the built-in connection when the packaged executable is available.
