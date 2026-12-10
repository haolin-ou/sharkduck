# SharkDuck

Developed by haolin.

An Android control app for Microduck robots. SharkDuck supports the R3 Zero running kissqy V340 mobile control and `control.128`. It connects over the local network and provides Bluetooth discovery, video, and telemetry. Install the Zero extension to use the on-screen joysticks and action buttons.

## Download

Added an English interface alongside the Chinese version and refined the cockpit layout and controls.

- [Chinese Android APK](https://github.com/haolin-ou/sharkduck/releases/download/v0.1.0-bilingual/SharkDuck-zh-release.apk)
- [English Android APK](https://github.com/haolin-ou/sharkduck/releases/download/v0.1.0-bilingual/SharkDuck-en-release.apk)
- [SHA-256 checksums](https://github.com/haolin-ou/sharkduck/releases/download/v0.1.0-bilingual/SHA256SUMS)

These optimized APKs are signed with a development key. The two editions can be installed side by side. Each opens in its own language regardless of Android's system language.

## Build the Android app

Install Flutter 3.47.7, Java 17, Android SDK platforms 35 and 36, Android Build Tools 36, CMake 3.22.1, and NDK 28.2.13676358. Run these commands from the repository root.

```sh
flutter pub get
flutter build apk --release --flavor zh --target-platform android-arm64,android-x64
flutter build apk --release --flavor en --target-platform android-arm64,android-x64
```

The APKs are available under `build/app/outputs/flutter-apk/` as `app-zh-release.apk` and `app-en-release.apk`. The default build flavor is `zh`.

## Connect to your robot

After installing the app, connect your phone and the Zero to the same Wi-Fi network, or connect your phone directly to the robot's Wi-Fi hotspot. Use the nearby robot search in the app or enter the Zero's local IP address manually. The default address on the robot's hotspot is `10.42.0.1`.

## Install the Zero extension

Copy all three Python files from `zero/` into the same directory on the Zero and run these commands from that directory. Make sure the robot is stationary and nobody is operating it before you begin. The installer verifies the original V340 files and restarts the mobile control service.

```sh
python3 -B install.py --check /opt/microduck-mobile/current
sudo python3 -B install.py --install
```

To restore the original V340 mobile control service, run `sudo python3 -B install.py --rollback`.

## Acknowledgments

Thanks to [kissqy](https://github.com/kissqy/Microduck-kissqy).
