# SharkDuck

An Android control app for Microduck robots. SharkDuck supports the R3 Zero running kissqy V340 mobile control and `control.128`. It connects over the local network and provides Bluetooth discovery, video, and telemetry. Install the Zero extension to use the on-screen joysticks and action buttons.

## Build the Android app

Install Flutter 3.47.7, Java 17, Android SDK platforms 35 and 36, Android Build Tools 36, CMake 3.22.1, and NDK 28.2.13676358. Run these commands from the repository root.

```sh
flutter pub get
flutter build apk --debug --target-platform android-arm64,android-x64
```

The APK is available at `build/app/outputs/flutter-apk/app-debug.apk`. After installing it, connect your phone and the Zero to the same Wi-Fi network, or connect your phone directly to the robot's Wi-Fi hotspot. Use the nearby robot search in the app or enter the Zero's local IP address manually. The default address on the robot's hotspot is `10.42.0.1`.

## Install the Zero extension

Copy all three Python files from `zero/` into the same directory on the Zero and run these commands from that directory. Make sure the robot is stationary and nobody is operating it before you begin. The installer verifies the original V340 files and restarts the mobile control service.

```sh
python3 -B install.py --check /opt/microduck-mobile/current
sudo python3 -B install.py --install
```

To restore the original V340 mobile control service, run `sudo python3 -B install.py --rollback`.

## Acknowledgments

Thanks to [kissqy](https://github.com/kissqy/Microduck-kissqy).
