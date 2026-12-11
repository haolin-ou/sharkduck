# Third-Party Notices

The SharkDuck project implements the Dart client, Android Bluetooth bridge, app icon, and Zero extension. The Gradle setup comes from Flutter's official empty app template, and Flutter generates the plugin registration code.

- The Flutter framework and Android engine use the BSD 3-Clause License. Flutter's license resources retain the notices for bundled components. See the [Flutter license](https://github.com/flutter/flutter/blob/master/LICENSE).
- `flutter_webrtc 1.7.0` uses the MIT License reproduced below. Its Android build uses `io.github.webrtc-sdk:android:150.7871.09` from Maven. The native WebRTC dependency retains its upstream notices. See the [WebRTC SDK for Android](https://github.com/webrtc-sdk/android).
- `pubspec.lock` records the versions and hashes of the Dart dependencies. Gradle resolves the Android dependencies.
- Install the kissqy Zero distribution and firmware separately. The installer preserves the original distribution on the device along with the original authors' licenses, official licenses, and third-party licenses. The integration is pinned to [V340 source commit a8973f2](https://github.com/kissqy/Microduck-kissqy/tree/a8973f2f19857a2f39c3f60c15f157d33d333c06/versions/v340). The patch anchors in `zero/install.py` quote a few lines from `console/zero_web.py`, `console/zero_robot.py`, `console/remote_input.py`, and `console/input_channel.py` at that commit.
- The API 40 client and control bridge implement the interfaces described by the V164/control.40 source retained in the V167 archive at the same upstream commit. Bluetooth discovery and Wi-Fi setup implement the service UUID, IPv4 advertisement layout, and GATT framing from duck-ble, and the API 40 authentication and network methods from duck-ipc-proto at that commit. See the [upstream license index](https://github.com/kissqy/Microduck-kissqy/blob/a8973f2f19857a2f39c3f60c15f157d33d333c06/LICENSE) for the firmware, web interface, and model licenses.

## flutter_webrtc 1.7.0


MIT License

Copyright (c) 2018 湖北捷智云技术有限公司

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
