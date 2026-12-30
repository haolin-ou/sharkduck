# SharkDuck · 鲨鱼鸭

Developed by haolin · 由 haolin 开发

SharkDuck is a bilingual Android app for connecting to a kissqy Microduck over a local network. It supports Bluetooth discovery, Wi-Fi setup on API 40, live video, telemetry and on-screen controls on compatible robots.

SharkDuck 是面向 kissqy Microduck 的中英文 Android 应用，支持蓝牙发现、API 40 配网、局域网视频与遥测。具备相应设备端支持时，可使用手机操控。

## Download · 下载

[SharkDuck v0.2.1](https://github.com/haolin-ou/sharkduck/releases/tag/v0.2.1) · Android versionCode 14 · arm64-v8a / x86_64

- [Android APK · 安装包](https://github.com/haolin-ou/sharkduck/releases/download/v0.2.1/SharkDuck-release.apk)
- [SHA-256 checksums · 文件校验](https://github.com/haolin-ou/sharkduck/releases/download/v0.2.1/SHA256SUMS)

One development-signed APK includes English and Simplified Chinese. Open **Settings → App language** to change the saved preference. Matching signatures allow upgrades from the original Chinese edition. The previous standalone English edition remains separate.

一个开发证书签名的安装包包含简体中文和英文。首次启动跟随系统，可在「设置 → 应用语言」切换并保存选择。签名相同时可覆盖原中文版，旧独立英文版仍单独管理。

## Connect and drive

1. **Duck hotspot.** Join the duck’s own hotspot in Android Wi-Fi settings, then tap **Connect via duck hotspot**. The app uses 10.42.0.1 automatically. If it fails, check which hotspot your phone joined and retry. For first-time V340 setup, you can also open http://10.42.0.1:8088.
2. **Home Wi-Fi or phone hotspot.** Turn on Bluetooth and move close. Tap **Add a duck** to grant nearby access if needed, then choose your duck. For a phone hotspot, turn on 2.4 GHz sharing first. On supported devices, verify the PIN and choose a network. Bluetooth may send credentials in clear text. Continue only if you accept that risk. The app does not save the Wi-Fi password.
3. **Switch networks.** Tap **Change network** in Drive for instructions. Once the duck has stopped, tap **Disconnect**. For a new Wi-Fi network, search again and select **Change Wi-Fi or hotspot**. For a known address and port, use **Advanced settings**.
4. **Verify the duck.** A saved API 40 serial lets SharkDuck check the previous address and up to five discovered addresses with existing Bluetooth permission. If the duck hotspot reports a different serial or omits the saved one, the app refuses the connection. To choose another duck, select it over Bluetooth and verify its PIN. After an interrupted or failed first connection, or when no reliable serial is available, retry manually.
5. After automatic connection or resume, **Start controlling** unlocks local controls only. It does not request ownership, power the servos or resume movement. Check telemetry and your surroundings before operating. Physical gamepads have priority. **Stop input** ends phone input. If stopping is unconfirmed, verify the duck has stopped before reconnecting.
6. Open live video and tap **Full-screen drive** for landscape dual sticks and walk/head modes. Exit with the full-screen exit button or Android Back. Losing focus stops input. An ended video track or two seconds without verifiable frame progress disables full-screen driving. Repeated frames or a frozen display may escape detection when counters advance.

The meters show video state, reported battery voltage and the most recent status request time (HTTP) or health query time (native API 40), including response parsing. These timings do not measure video latency. Missing or stale values display as **—**.

Use the camera or record button on either live view for JPEG photos or silent H.264 MP4 clips. Files contain only the remote video and appear in **Pictures/SharkDuck** or **Movies/SharkDuck**. Android 7–9 may request storage access. Recording stops on focus loss, backgrounding or stream interruption. Check the gallery if saving is unconfirmed. Very short clips, low storage or unsupported encoders can prevent saving.

## 连接与驾驶

1. **鸭鸭自建热点**。先在手机 Wi-Fi 设置中加入鸭鸭发出的热点，再回到应用点「连接鸭鸭热点」，无需输入默认地址 10.42.0.1。连接失败时，请核对手机当前连接的热点后重试。V340 首次设置也可访问 http://10.42.0.1:8088。
2. **家中 Wi-Fi 或手机共享热点**。打开蓝牙，靠近鸭鸭。未授权时点「添加鸭鸭」允许查找附近设备，然后选择鸭鸭。使用手机热点时，先开启 2.4 GHz 共享。兼容设备可通过蓝牙验证 PIN 并选择网络。蓝牙可能明文传输凭据，请确认接受风险后再继续。应用不保存 Wi-Fi 密码。
3. **换网络**。点驾驶页的「换网络」查看步骤。确认鸭鸭停稳后点「断开」。改用其他 Wi-Fi 时，重新搜索鸭鸭并点「更换 Wi-Fi 或热点」。已知地址和端口时也可在「高级设置」中手动连接。
4. **核对设备**。保存可靠的 API 40 序列号后，应用会先核对原地址，必要时利用已有蓝牙权限核对前 5 个可用地址。若鸭鸭热点返回的序列号与记录不符或缺失，应用会拒绝连接。更换鸭鸭时，请通过蓝牙选择新设备并验证 PIN。首次连接失败、验证中断或设备无法提供可靠序列号时，请手动重试。
5. 自动连接或恢复后，点「开始操控」仅启用本机操作，不申请控制权、不上电、不恢复动作。请先检查遥测和周围环境。实体手柄优先。点「回中」停止手机输入。若回中未确认，请先确认鸭鸭已停稳再重连。
6. 打开实时视频后点「全屏驾驶」，可横屏使用双摇杆并切换行走和头部模式。点退出按钮或系统返回键退出。失焦会停止输入。视频轨结束或连续 2 秒无法确认帧数增长时，全屏驾驶会停用。若帧计数仍增长，重复画面或显示端冻结可能无法检出。

仪表显示视频状态、设备回报的电池电压和最近一次状态请求（HTTP）或健康查询（原生 API 40）的往返耗时，包含解析时间。该耗时不代表视频延迟。读数缺失或过期时显示「—」。

普通和全屏直播均可拍照或录制无声视频。JPEG 和 H.264 MP4 仅包含鸭鸭画面，分别保存到系统相册的 Pictures/SharkDuck 和 Movies/SharkDuck。Android 7–9 可能要求存储权限。失焦、切到后台或断流时会尝试停录保存。录像过短、空间不足或编码器不兼容可能导致保存失败。若未确认保存，请先检查相册。

## Compatibility and validation · 兼容性与验证范围

- **kissqy V164 / control.40 / API 40** provides built-in video and read-only telemetry. The [API 40 control bridge](zero/control40/README.md) is included for evaluation. On-robot deployment, motion and rollback remain unverified. 原生支持视频和只读遥测。控制桥供评估，设备部署、实体动作和回滚仍待现场验证。
- **kissqy V340 / control.128 / R3** uses the V340 mobile service. On-screen controls require the Zero extension below. 视频和遥测依赖 V340 手机中控，操控需安装下方 Zero 扩展。
- API 36 emulator checks covered launch, hotspot failure and retry. Successful connections and serial checks used simulated devices. Physical switching between home Wi-Fi, phone and duck hotspots remains unverified. API 36 模拟器已验证首启、热点失败和重试。成功连接与序列号核对使用模拟设备，三种网络间的实机切换仍待验证。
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
