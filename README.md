# SharkDuck

Developed by haolin.

SharkDuck is an Android app for Microduck robots. It connects over the local network and provides Bluetooth discovery, Wi-Fi setup for API 40, video, and telemetry.

| Microduck software | Direct connection | On-screen controls |
| --- | --- | --- |
| kissqy V164 / control.40 / API 40 | Video and read-only telemetry through the robot's built-in services | The [API 40 control bridge](zero/control40/README.md) is included for evaluation. On-robot deployment and physical control validation are pending. |
| kissqy V340 / control.128 / R3 | Video and telemetry through the V340 mobile service | Install the V340 extension below. |

## Download

[SharkDuck v0.1.4](https://github.com/haolin-ou/sharkduck/releases/tag/v0.1.4) includes one Android APK with Chinese and English.

- [Android APK](https://github.com/haolin-ou/sharkduck/releases/download/v0.1.4/SharkDuck-release.apk)
- [SHA-256 checksums](https://github.com/haolin-ou/sharkduck/releases/download/v0.1.4/SHA256SUMS)

Open **Settings → App language** and choose **Follow system**, **简体中文**, or **English**. Your choice takes effect immediately and is saved across restarts. Follow system uses Simplified Chinese when Android's language is Chinese and English for other system languages.

The APK supports arm64-v8a and x86_64 and uses a development signing key. It updates the original Chinese edition when signed with the same key. Android manages the previous standalone English edition separately.

## Connect to your robot

1. Connect your phone and robot to the same Wi-Fi network. You can also connect the robot to your phone's hotspot.
2. In SharkDuck, select **Search nearby**, grant Bluetooth permissions if prompted, and tap the robot's address. Use **Enter IP manually** if discovery does not find it.
3. Use **Last connected** to reconnect to a robot you have already reached. This address is saved on your phone and can be cleared.

### Set up Wi-Fi over Bluetooth on API 40

In **Search nearby**, tap the Wi-Fi setup action on your robot's result. A compatible robot can appear before it has an IP address. Enter its PIN to verify the selected robot, then choose a Wi-Fi network and enter its password. SharkDuck checks the reported Wi-Fi status and verifies the robot's identity on the local network before connecting.

The robot's default Bluetooth connection may be unencrypted. Only continue if you accept sending the Wi-Fi credentials over that connection. SharkDuck does not save the Wi-Fi password or write it to app logs. Bluetooth setup does not send movement commands. Setup on physical hardware has not been verified for this prerelease.

For a robot already on Wi-Fi, select the discovered address or enter it manually. If your robot provides its own hotspot, join it and enter the hotspot address. V340 uses 10.42.0.1 by default and offers first-time Wi-Fi setup at http://10.42.0.1:8088.

## Build the Android app

Install Flutter 3.47.7, Java 17, Android SDK platforms 35 and 36, Android Build Tools 36, CMake 3.22.1, and NDK 28.2.13676358. Run these commands from the repository root.

    flutter pub get
    flutter build apk --release --target-platform android-arm64,android-x64

The APK is available at `build/app/outputs/flutter-apk/app-release.apk`.

## Install the V340 Zero extension

Copy `zero/install.py`, `zero/sharkduck_extension.py`, and `zero/sharkduck_timed_input.py` into the same directory on the Zero. Make sure the robot is stationary and nobody is operating it before running these commands from that directory.

    python3 -B install.py --check /opt/microduck-mobile/current
    sudo python3 -B install.py --install

To restore the original V340 mobile control service, run the rollback command.

    sudo python3 -B install.py --rollback

## Acknowledgments

Thanks to [kissqy](https://github.com/kissqy/Microduck-kissqy). See [Third-Party Notices](THIRD_PARTY_NOTICES.md) for licenses and source references.
