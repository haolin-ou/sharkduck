# 第三方组件

SharkDuck 的 Dart 客户端、Android 蓝牙桥、图标与 Zero 扩展为本项目实现。Flutter 的 Gradle 基础文件来自官方空项目模板，插件注册代码由 Flutter 生成。

- Flutter 框架和 Android engine 使用 BSD-3-Clause，参见 [Flutter LICENSE](https://github.com/flutter/flutter/blob/master/LICENSE)。Flutter 自带的组件声明通过构建的许可证资源保留。
- `flutter_webrtc 1.7.0` 使用 MIT，许可证如下。其 Android 构建通过 Maven 使用 `io.github.webrtc-sdk:android:150.7871.09`。WebRTC 原生依赖保留其上游声明，参见 [WebRTC SDK Android](https://github.com/webrtc-sdk/android)。
- Dart 依赖的具体版本和摘要见 `pubspec.lock`。Android 依赖由 Gradle 解析。
- kissqy 的 Zero 发行目录和固件另行安装。安装器在设备上保留原版发行目录及原作者、官方和第三方许可证。接入固定于 [V340 源码 a8973f2](https://github.com/kissqy/Microduck-kissqy/tree/a8973f2f19857a2f39c3f60c15f157d33d333c06/versions/v340)。`zero/install.py` 的安装锚点引用该版本 `console/zero_web.py`、`console/zero_robot.py`、`console/remote_input.py` 和 `console/input_channel.py` 的少量原行。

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
