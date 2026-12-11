# SharkDuck

Developed by haolin.

SharkDuck is an Android app for Microduck robots. It connects over the local network and provides Bluetooth discovery, video, and telemetry.

| Microduck software | Direct connection | On-screen controls |
| --- | --- | --- |
| kissqy V164 / control.40 / API 40 | Video and read-only telemetry through the robot's built-in services | The [API 40 control bridge](zero/control40/README.md) is included for evaluation. Deployment and physical control are pending on-robot validation. |
| kissqy V340 / control.128 / R3 | Video and telemetry through the V340 mobile service | Install the V340 extension below. |

## Download

[SharkDuck v0.1.2](https://github.com/haolin-ou/sharkduck/releases/tag/v0.1.2) is a prerelease.

- [Chinese Android APK](https://github.com/haolin-ou/sharkduck/releases/download/v0.1.2/SharkDuck-zh-release.apk)
- [English Android APK](https://github.com/haolin-ou/sharkduck/releases/download/v0.1.2/SharkDuck-en-release.apk)
- [SHA-256 checksums](https://github.com/haolin-ou/sharkduck/releases/download/v0.1.2/SHA256SUMS)

The APKs use a development signing key and support arm64-v8a and x86_64. The editions install side by side and use their own display language.

## Connect to your robot

1. Connect your phone and robot to the same Wi-Fi network. You can also connect the robot to your phone's hotspot.
2. In SharkDuck, select **Search nearby**, grant Bluetooth permissions if prompted, and tap the robot's address. Use **Enter IP manually** if discovery does not find it.
3. Use **Last connected** to reconnect to a robot you have already reached. This address is saved on your phone and can be cleared.

API 40 can connect directly to the robot's built-in service and supports nearby discovery when the robot advertises a usable IPv4 address. If your robot provides its own hotspot, join it and enter the robot's hotspot address. V340 uses 10.42.0.1 by default and offers first-time Wi-Fi setup at http://10.42.0.1:8088.

## Build the Android app

Install Flutter 3.47.7, Java 17, Android SDK platforms 35 and 36, Android Build Tools 36, CMake 3.22.1, and NDK 28.2.13676358. Run these commands from the repository root.

    flutter pub get
    flutter build apk --release --flavor zh --target-platform android-arm64,android-x64
    flutter build apk --release --flavor en --target-platform android-arm64,android-x64

The APKs are available under build/app/outputs/flutter-apk/ as app-zh-release.apk and app-en-release.apk. The default flavor is zh.

## Install the V340 Zero extension

Copy zero/install.py, zero/sharkduck_extension.py, and zero/sharkduck_timed_input.py into the same directory on the Zero. Make sure the robot is stationary and nobody is operating it before running these commands from that directory.

    python3 -B install.py --check /opt/microduck-mobile/current
    sudo python3 -B install.py --install

To restore the original V340 mobile control service, run:

    sudo python3 -B install.py --rollback

## Acknowledgments

Thanks to [kissqy](https://github.com/kissqy/Microduck-kissqy). See [Third-Party Notices](THIRD_PARTY_NOTICES.md) for licenses and source references.
