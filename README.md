# SharkDuck

Developed by haolin.

An Android control app for Microduck robots. SharkDuck supports the R3 Zero running kissqy V340 mobile control and `control.128`. It connects over the local network and provides Bluetooth discovery, video, and telemetry. Install the Zero extension to use the on-screen joysticks and action buttons.

## Download

Version 0.1.1 makes it easier to find your robot and reconnect. Both Chinese and English editions are available.

- [Chinese Android APK](https://github.com/haolin-ou/sharkduck/releases/download/v0.1.1/SharkDuck-zh-release.apk)
- [English Android APK](https://github.com/haolin-ou/sharkduck/releases/download/v0.1.1/SharkDuck-en-release.apk)
- [SHA-256 checksums](https://github.com/haolin-ou/sharkduck/releases/download/v0.1.1/SHA256SUMS)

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

1. Connect your phone and the Zero to the same Wi-Fi network. You can also connect the Zero to your phone's hotspot.
2. In SharkDuck, select **Search nearby**, then tap the robot's address. If Android asks for Bluetooth permissions, allow them to search for nearby robots.
3. After a successful connection, **Last connected** saves the robot's address on your phone. Tap it to reconnect and check that the device is reachable, or remove it to clear the saved address.
4. If discovery does not find the robot, select **Enter IP manually** and enter the Zero's current local IPv4 address.

If the Zero's own hotspot is active, join it from your phone. With the V340 mobile service installed, enter `10.42.0.1` in SharkDuck. For first-time Wi-Fi setup on that hotspot, open `http://10.42.0.1:8088` in a browser.

If SharkDuck cannot verify which controls the device supports, check the connection and select **Check control again**. The app shows the extension installation prompt once it confirms the extension is missing.

## Install the Zero extension

Copy all three Python files from `zero/` into the same directory on the Zero and run these commands from that directory. Make sure the robot is stationary and nobody is operating it before you begin. The installer verifies the original V340 files and restarts the mobile control service.

```sh
python3 -B install.py --check /opt/microduck-mobile/current
sudo python3 -B install.py --install
```

To restore the original V340 mobile control service, run `sudo python3 -B install.py --rollback`.

## Acknowledgments

Thanks to [kissqy](https://github.com/kissqy/Microduck-kissqy).
