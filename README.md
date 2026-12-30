# SharkDuck 3.6 · Duck Remote

Android controls for a Microduck running the kissqy console. Connect over local Wi-Fi, drive with two sticks, watch the camera feed and compare it with a live 3D pose.

**[Download the Android APK](https://raw.githubusercontent.com/haolin-ou/sharkduck/v3.6/downloads/SharkDuck-3.6.apk)** · [SHA-256](downloads/SHA256SUMS) · [3.6 source](duck-remote/) · [Previous Flutter version](README-v0.2.1.md)

| Phone screen · Camera and pose | First-person view · Phone and robot |
| :---: | :---: |
| [![Live camera with pose inset](demo/live.gif)](demo/live.mp4) | <a href="demo/bench.mp4"><img src="demo/bench.gif" width="144" alt="Moving the robot beside the phone"></a> |

[Connection and controls · 19 s](demo/dashboard.mp4) · [Camera and sticks · 31 s](demo/live.mp4) · [Pose changes · 23 s](demo/pose.mp4) · [Physical demonstration · 31 s](demo/bench.mp4)

**Two views of the same trial.** The phone screen recording shows the dashboard, live camera and 3D pose. The operator’s first-person recording shows the handset and physical robot together, including manual handling. The silent excerpts have separate timelines.

[Watch the fall and leg inspection](https://github.com/haolin-ou/microduck-mechanism-study/tree/main/media/field-36). The builder later reattached the leg. No post-repair footage is included here.

## Install and connect

Android 8 or later. Version 3.6 (build 27) uses `com.duckremote.app`. It installs alongside the older `com.sharkduck.sharkduck` app. The supplied build configuration uses a debug signing key for sideloading. A local rebuild with another key cannot update that installation in place.

Join the same trusted Wi-Fi network as the robot. Open Duck Remote and select the robot or enter its address. The console uses local HTTP. Camera recording, photo capture and estimated runtime are available in the app. Following a person requires support on the robot. Use Stop to end a behavior.

The optional [read-only pose service](duck-remote/duck-side/) streams 15 joint values, gravity and yaw over port 8092. The robot runs the movement controller.

## Build and test

Open [duck-remote](duck-remote/) in Android Studio with JDK 17 and SDK 35. The root Flutter project is the earlier implementation. From the 3.6 directory run:

```sh
./gradlew assembleRelease
./gradlew testReleaseUnitTest
node --test app/src/test/js/remote.test.mjs
(cd duck-side && python3 -m unittest test_duck_pose)
```

Use Linux for the pose service tests. [Original build and installation notes](duck-remote/BUILD.zh.md)

## Credits

Developed by haolin. The duck model by Pollen Robotics was simplified for display and is credited under CC BY-NC-SA. The console protocol and pose.js come from kissqy. Three.js is distributed under the MIT license. See [component notices](THIRD_PARTY_NOTICES.md).
