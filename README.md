# SharkDuck · 鲨鱼鸭

鸭子的软件控制（安卓版）

适用于运行 kissqy V340 手机中控和 `control.128` 的 R3 Zero。支持局域网连接、蓝牙发现、视频和遥测。安装 Zero 扩展后可使用手机摇杆和动作按钮。

## 构建 Android 应用

准备 Flutter 3.47.7、Java 17、Android SDK API 35 和 36、Build Tools 36、CMake 3.22.1 和 NDK 28.2.13676358。在项目根目录运行 `flutter pub get`，再运行以下命令。

```sh
flutter build apk --debug --target-platform android-arm64,android-x64
```

APK 位于 `build/app/outputs/flutter-apk/app-debug.apk`。安装后，让手机与 Zero 连接同一 Wi-Fi，或让手机连接鸭鸭热点。打开「搜索附近鸭鸭」，也可手动输入 Zero 的局域网地址。连接鸭鸭热点时，默认地址为 `10.42.0.1`。

## 安装 Zero 扩展

将 `zero/` 下的三个 Python 文件放在 Zero 的同一目录。先确认鸭鸭已停稳且没有操作者。以下命令会验证原版 V340 文件并重启手机中控服务。

```sh
python3 -B install.py --check /opt/microduck-mobile/current
sudo python3 -B install.py --install
```

执行 `sudo python3 -B install.py --rollback` 可恢复原版 V340 手机中控。

## 感谢

感谢 [kissqy](https://github.com/kissqy/Microduck-kissqy)。
