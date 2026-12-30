# 鸭鸭遥控 3.6 源代码

横屏的安卓遥控器，通过 Wi-Fi 控制装了 kissqy 中控的鸭子。

## 怎么打包

需要 JDK 17 和 Android SDK 35（装 Android Studio 就都有）。最低支持 Android 8。

1. 用 Android Studio 打开这个文件夹，它会自己找到 SDK。
2. 或者用命令行（要先设好 `ANDROID_HOME`）：`./gradlew assembleRelease`
3. 安装包在 `app/build/outputs/apk/release/app-release.apk`

测试：`./gradlew testReleaseUnitTest` 和 `node --test app/src/test/js/remote.test.mjs`

## 签名（重要）

安装包用打包那台电脑的 `~/.android/debug.keystore` 签名。换一台电脑打包，签名会不一样，
手机上要先卸载旧版才能装。想一直能直接升级，请备份好这个文件，不要发给别人。
要上架应用商店，请换成自己的正式签名。

## 文件夹

- `app/src/main/java`：安卓部分，负责找鸭子、打开遥控页面、把照片和录像存进相册
- `app/src/main/assets/pad`：遥控界面。`app.js` 是总控，`remote.js` 发送摇杆和停止，
  `mini-box.js` 是姿态小图，`run-time.js` 估算剩余时间，`words.js` 和 `english.js` 是三种语言
- `app/src/test`：测试
- `duck-side`：装在鸭子上的小程序，只读取动作给姿态小图用，不会控制鸭子。
  安装：`bash duck-side/install.sh 用户名@鸭子的地址`。鸭子升级后可能要重装
- `tools`：画图标、压缩 3D 模型用的脚本

## 用到别人的东西

- 鸭子 3D 模型：Pollen Robotics，CC BY-NC-SA，**不能商用**，改动后要用同样的许可
- `pose.js` 来自 kissqy 的中控，通信协议也是 kissqy 的。公开发布前请先看它的许可或问作者
- Three.js：MIT 许可
