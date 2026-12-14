# SharkDuck · 鲨鱼鸭

Developed by haolin · 由 haolin 开发

SharkDuck is a bilingual Android app for connecting to a kissqy Microduck over a local network. It supports Bluetooth discovery, Wi-Fi setup on API 40, live video, telemetry and on-screen controls on compatible robots.

SharkDuck 是面向 kissqy Microduck 的中英文 Android 应用，支持蓝牙发现、API 40 配网、局域网视频与遥测。具备相应设备端支持时，可使用手机操控。

## Download · 下载

[SharkDuck v0.2.0](https://github.com/haolin-ou/sharkduck/releases/tag/v0.2.0) · Android versionCode 12 · arm64-v8a / x86_64

- [Android APK · 安装包](https://github.com/haolin-ou/sharkduck/releases/download/v0.2.0/SharkDuck-release.apk)
- [SHA-256 checksums · 文件校验](https://github.com/haolin-ou/sharkduck/releases/download/v0.2.0/SHA256SUMS)

One development-signed APK includes English and Simplified Chinese. Open **Settings → App language** to change the saved preference. Matching signatures allow upgrades from the original Chinese edition. The previous standalone English edition remains separate.

一个开发证书签名的安装包包含简体中文和英文。首次启动跟随系统，可在「设置 → 应用语言」切换并保存选择。签名相同时可覆盖原中文版，旧独立英文版仍单独管理。

## Connect and drive

1. Turn on the duck and move close with Bluetooth on. With permission, SharkDuck searches automatically on first launch. Otherwise tap **Add a duck** to allow discovery. Select your duck. Use **Advanced settings** to enter a known IP address and port.
2. Use the same Wi-Fi network, or connect the duck to your phone’s hotspot. For an API 40 duck without a usable address, tap its Wi-Fi setup action, verify the PIN and choose a network. Bluetooth may be unencrypted. Proceed only if you accept sending the PIN and Wi-Fi credentials over that link. The app does not store the Wi-Fi password. If the duck provides its own hotspot, join it first. V340 uses 10.42.0.1 by default and offers initial setup at http://10.42.0.1:8088.
3. If a reliable API 40 serial was saved, SharkDuck checks the previous address on startup or reconnection. If needed, it checks up to five discovered addresses with existing Bluetooth permission. Select manually if the identity cannot be verified, including after upgrading an older record without a serial. You can remove the recent device on your phone.
4. After automatic connection or resume, **Start controlling** unlocks local controls only. It does not request ownership, power the servos or resume movement. Check telemetry and your surroundings before operating. Physical gamepads have priority. **Stop input** ends phone input. If stopping is unconfirmed, verify the duck has stopped before reconnecting.
5. Open live video and tap **Full-screen drive** for landscape dual sticks and walk/head modes. Exit with the full-screen exit button or Android Back. Losing focus stops input. An ended video track or two seconds without verifiable frame progress disables full-screen driving. Repeated frames or a frozen display may escape detection when counters advance.

The meters show video state, reported battery voltage and the most recent status request time (HTTP) or health query time (native API 40), including response parsing. These timings do not measure video latency. Missing or stale values display as **—**.

Use the camera or record button on either live view for JPEG photos or silent H.264 MP4 clips. Files contain only the remote video and appear in **Pictures/SharkDuck** or **Movies/SharkDuck**. Android 7–9 may request storage access. Recording stops on focus loss, backgrounding or stream interruption. Check the gallery if saving is unconfirmed. Very short clips, low storage or unsupported encoders can prevent saving.

## 连接与驾驶

1. 打开鸭鸭的电源和手机蓝牙，靠近鸭鸭。已有权限时首次启动会自动搜索。未授权时点「添加鸭鸭」允许搜索，再选择设备。已知 IP 和端口也可在「高级设置」中手动连接。
2. 让手机和鸭鸭连同一 Wi-Fi，或让鸭鸭使用手机热点。API 40 设备尚无可用地址时，可点按设备设置 Wi-Fi，验证 PIN 后选择网络。蓝牙可能未加密，请确认接受 PIN 和 Wi-Fi 凭据明文传输风险后再操作。应用不保存 Wi-Fi 密码。若鸭鸭已开启热点，先让手机加入。V340 默认地址为 10.42.0.1，首次配网可访问 http://10.42.0.1:8088。
3. 保存可靠的 API 40 序列号后，应用会在启动或重连时先核对原地址，必要时利用已有蓝牙权限搜索并核对前 5 个可用地址。旧记录缺少序列号或无法确认身份时，请手动选择。最近设备记录可在本机移除。
4. 自动连接或恢复后，点「开始操控」仅启用本机操作，不申请控制权、不上电、不恢复动作。请先检查遥测和周围环境。实体手柄优先。点「回中」停止手机输入。若回中未确认，请先确认鸭鸭已停稳再重连。
5. 打开实时视频后点「全屏驾驶」，可横屏使用双摇杆并切换行走和头部模式。点退出按钮或系统返回键退出。失焦会停止输入。视频轨结束或连续 2 秒无法确认帧数增长时，全屏驾驶会停用。若帧计数仍增长，重复画面或显示端冻结可能无法检出。

仪表显示视频状态、设备回报的电池电压和最近一次状态请求（HTTP）或健康查询（原生 API 40）的往返耗时，包含解析时间。该耗时不代表视频延迟。读数缺失或过期时显示「—」。

普通和全屏直播均可拍照或录制无声视频。JPEG 和 H.264 MP4 仅包含鸭鸭画面，分别保存到系统相册的 Pictures/SharkDuck 和 Movies/SharkDuck。Android 7–9 可能要求存储权限。失焦、切到后台或断流时会尝试停录保存。录像过短、空间不足或编码器不兼容可能导致保存失败。若未确认保存，请先检查相册。

## Compatibility and validation · 兼容性与验证范围

- **kissqy V164 / control.40 / API 40** provides built-in video and read-only telemetry. The [API 40 control bridge](zero/control40/README.md) is included for evaluation. On-robot deployment, motion and rollback remain unverified. 原生支持视频和只读遥测。控制桥供评估，设备部署、实体动作和回滚仍待现场验证。
- **kissqy V340 / control.128 / R3** uses the V340 mobile service. On-screen controls require the Zero extension below. 视频和遥测依赖 V340 手机中控，操控需安装下方 Zero 扩展。
- Android API 36 emulator tests with a test stream covered JPEG and silent MP4 capture, gallery storage and decoding. Real-device Bluetooth provisioning, address changes, physical driving, video stall handling, recording performance and legacy storage permissions still require field verification. API 36 模拟器已用测试视频验证拍照、无声录像、相册保存和解码。实体蓝牙配网、换址重连、实际操控、视频停滞保护、录像性能及旧版存储权限仍待现场验证。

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
