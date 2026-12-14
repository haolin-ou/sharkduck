/// Languages supported by the app.
enum AppLanguage {
  zh('zh'),
  en('en');

  const AppLanguage(this.code);
  final String code;

  static AppLanguage fromSystemLanguage(String languageCode) =>
      languageCode.toLowerCase() == 'zh' ? AppLanguage.zh : AppLanguage.en;
}

typedef LocalizedAppMessage = String Function(AppStrings strings);

/// Presentation strings shared by the dashboard and its controllers.
class AppStrings {
  const AppStrings(this.language);

  static const zh = AppStrings(AppLanguage.zh);
  static const en = AppStrings(AppLanguage.en);

  final AppLanguage language;

  String _text(String zh, String en) => language == AppLanguage.en ? en : zh;

  String jointNumber(int id) => _text('关节 $id', 'Joint $id');

  String get appTitle => _text('SharkDuck · 鲨鱼鸭', 'SharkDuck');
  String get settings => _text('设置', 'Settings');
  String get languageSetting => _text('应用语言', 'App language');
  String get followSystem => _text('跟随系统', 'Follow system');
  String get languageSaveFailed =>
      _text('无法保存语言设置，请重试。', 'Could not save the language setting. Try again.');
  String get connectDuck => _text('连接鸭鸭', 'Connect to SharkDuck');
  String get disconnected => _text('未连接', 'Disconnected');
  String get connected => _text('已连接', 'Connected');
  String get connecting => _text('正在连接', 'Connecting');
  String get robotOnline => _text('机器人在线', 'Robot online');
  String get zeroConnected => _text('Zero 已连接', 'Zero connected');
  String get reconnecting => _text('正在重新连接', 'Reconnecting');
  String get connectionPaused => _text('连接已暂停', 'Connection paused');
  String get connectionFailed => _text('连接失败', 'Connection failed');
  String get disconnect => _text('断开', 'Disconnect');
  String get cancel => _text('取消', 'Cancel');
  String get lanAddress => _text('局域网 IP', 'LAN IPv4 address');
  String get lanHint => _text('例如 192.168.1.86', 'e.g. 192.168.1.86');
  String get connect => _text('连接', 'Connect');
  String get cancelSearch => _text('取消搜索', 'Cancel search');
  String get bleSetup => _text('蓝牙配网', 'Set up Wi-Fi over Bluetooth');
  String bleUnnamed(int number) => _text('附近鸭鸭 $number', 'Nearby duck $number');
  String get bleNeedsNetwork =>
      _text('未广播可用 IP', 'No Wi-Fi address advertised');
  String get bleDeviceBusy => _text(
    '鸭鸭暂不能接受蓝牙连接，请重新搜索。',
    'This duck is not accepting Bluetooth connections. Search again.',
  );
  String get bleWorking => _text('正在与鸭鸭通信…', 'Communicating with the duck…');
  String get bleReconnect => _text('重新连接蓝牙', 'Reconnect Bluetooth');
  String get blePin => _text('鸭鸭的 6 位蓝牙 PIN', 'Duck’s six-digit Bluetooth PIN');
  String get bleFactoryPin => _text('填入出厂 PIN', 'Use the factory PIN');
  String get bleAuthenticate => _text('验证 PIN', 'Verify PIN');
  String get bleUnencrypted => _text(
    '无法确认当前蓝牙链路已加密。PIN 和 Wi-Fi 密码可能以明文传输。系统自动配对也无法核实设备身份。可以使用有线连接或输入已知 IP。',
    'Bluetooth encryption is unverified. The PIN and Wi-Fi password may be sent in clear text. Automatic pairing cannot verify the duck’s identity. You can use a wired connection or enter a known IP.',
  );
  String get bleConsent => _text('我了解并继续', 'I understand and want to continue');
  String get bleChooseWifi => _text('为鸭鸭选择 Wi-Fi', 'Choose Wi-Fi for the duck');
  String get bleWifiScan => _text('搜索 Wi-Fi', 'Scan for Wi-Fi');
  String get bleNoWifi => _text(
    '附近没有 Wi-Fi 结果，可手输名称。',
    'No Wi-Fi networks found. You can enter a name manually.',
  );
  String get bleWifiSsid => _text('Wi-Fi 名称（SSID）', 'Wi-Fi name (SSID)');
  String get bleWifiPassword => _text(
    'Wi-Fi 密码（开放网络留空）',
    'Wi-Fi password (leave blank for an open network)',
  );
  String get bleWifiJoin => _text('让鸭鸭加入 Wi-Fi', 'Join Wi-Fi on the duck');
  String get bleCheckWifi => _text('核对 Wi-Fi 状态', 'Check Wi-Fi status');
  String get bleConnectCurrent => _text('连接这只鸭鸭', 'Connect to this duck');
  String get bleAbandonJoin =>
      _text('结束核对，改选网络', 'Stop checking and choose a network');
  String get bleJoinTimedOut => _text(
    '鸭鸭未能在规定时间内加入 Wi-Fi。可重新输入密码，或改选网络。',
    'The duck could not join Wi-Fi in time. Reenter the password or choose a different network.',
  );
  String get bleJoinStillRunning => _text(
    '鸭鸭仍在配网，或暂时无法报告状态。请稍后核对。',
    'The duck is still joining or cannot report its status. Check again shortly.',
  );
  String get bleProfileReplacement => _text(
    '加入 Wi-Fi 可能替换鸭鸭保存的网络配置，并中断当前连接。',
    'Joining Wi-Fi may replace a network saved on the duck and interrupt its current connection.',
  );
  String get bleJoinWait => _text(
    '鸭鸭正在尝试联网。取消会停止手机上的验证，已提交的配网可能继续。',
    'The duck is trying to join. Cancel stops checks on the phone. A submitted join may continue.',
  );
  String get bleVerifyWifi => _text(
    '配网结果尚未确认。请核对 Wi-Fi 状态。蓝牙断开时，可重新验证同一只鸭鸭。',
    'The join is unconfirmed. Check Wi-Fi status. If Bluetooth disconnected, verify the same duck again.',
  );
  String get bleNetworkUnsupported => _text(
    '鸭鸭不支持此 Wi-Fi 安全类型或密码格式。',
    'The duck does not support this Wi-Fi security or password format.',
  );
  String get bleIdentityMismatch => _text(
    '设备身份与选择的鸭鸭不一致。请重新搜索并核对。',
    'The device identity did not match the selected duck. Search again and verify your selection.',
  );
  String get bleBluetoothTimeout =>
      _text('蓝牙或配网响应超时。', 'Bluetooth or Wi-Fi setup timed out.');
  String get bleBluetoothLost => _text('蓝牙已断开。', 'Bluetooth disconnected.');
  String get bleUnsupported => _text(
    '该设备不支持此 API 40 蓝牙配网。',
    'This device does not support API 40 Bluetooth setup.',
  );
  String get blePinRejected =>
      _text('PIN 有误。请核对后再试。', 'Incorrect PIN. Verify it and try again.');
  String get bleWifiBadKey => _text(
    '鸭鸭未能通过 Wi-Fi 验证，请核对密码。',
    'The duck could not authenticate to Wi-Fi. Check the password.',
  );
  String get bleWifiNotFound =>
      _text('鸭鸭找不到这个 Wi-Fi。', 'The duck could not find this Wi-Fi network.');
  String get bleNoAddress =>
      _text('尚未取得可用的局域网 IP。', 'A usable LAN address is still unavailable.');
  String get bleSetupFailed => _text('蓝牙配网失败。', 'Bluetooth setup failed.');
  String get bleUnsupportedChoice => _text('不支持此网络', 'Unsupported network');
  String get searchNearby => _text('搜索附近鸭鸭', 'Search nearby');
  String get nearbySetup =>
      _text('开启蓝牙，靠近鸭鸭', 'Move closer with Bluetooth\u00a0on');
  String get nearbyPickDevice =>
      _text('点选地址，确认能连上鸭鸭。', 'Tap an address to connect.');
  String get manualSetup => _text('手动输入 IP', 'Enter IP manually');
  String get recentConnection => _text('最近连接', 'Last connected');
  String get removeRecent => _text('移除最近设备', 'Remove recent device');
  String get recentStorageUnavailable =>
      _text('无法更新本机的最近设备记录。', 'Could not update recent devices on this phone.');
  String get manualNetworkHint =>
      _text('手动连接时，手机和鸭鸭需在同一网络。', 'Use the same network on both devices.');
  String get networkSetupTitle => _text('网络连接帮助', 'Network connection help');
  String get networkSetupDetails => _text(
    '让手机和鸭鸭连同一个 Wi-Fi，或让鸭鸭连手机热点。\n'
        '如果鸭鸭开着自己的热点，先让手机连上。已安装 V340 手机中控时，可在 App 手输默认 IP 10.42.0.1。'
        '首次设置 Wi-Fi 时，请在浏览器打开 http://10.42.0.1:8088。',
    'Join the same Wi-Fi on both devices, or connect the duck to your phone’s hotspot.\n'
        'If the duck’s own hotspot is on, join it. With the V340 mobile service installed, '
        'enter the default IP 10.42.0.1 in the app. For first-time Wi-Fi setup, '
        'open http://10.42.0.1:8088 in a browser.',
  );
  String get manualAddressHelp => _text(
    '可从路由器的已连接设备中查找 IP。V340 也会在蓝牙名称 kissqy 后显示 IP。',
    'Look up the IP in your router’s connected devices. V340 also shows it after kissqy in the Bluetooth name.',
  );
  String get retryConnection => _text('立即重试', 'Retry now');
  String get connectionNextStep => _text(
    '确认鸭鸭已开机、手机和鸭鸭在同一网络。若刚换过网络，重新搜索获取当前 IP。',
    'Check that the duck is on and both devices are on the same network. Search again for its current IP if the network changed.',
  );
  String get videoIdle => _text('视频待机', 'Video off');
  String get videoConnecting => _text('正在等待画面', 'Waiting for video');
  String get videoLive => _text('实时画面', 'Live video');
  String get videoDisconnected => _text('视频已断开', 'Video disconnected');
  String get camera => _text('摄像头', 'Camera');
  String get closeVideo => _text('关闭视频', 'Close video');
  String get retryVideo => _text('重试视频', 'Retry video');
  String get openVideo => _text('打开视频', 'Open video');
  String get rotateVideo => _text('旋转视频 90°', 'Rotate video 90°');
  String get servosRelaxed => _text('舵机已卸力', 'Servo torque released');
  String get standingReady => _text('站立控制就绪', 'Standing control ready');
  String get homeConfirmed => _text('HOME 已确认', 'HOME position confirmed');
  String get robotSitting => _text('鸭鸭已坐下', 'Robot is sitting');
  String get waitingForPose => _text('等待姿态回读', 'Waiting for pose feedback');
  String get gamepadTakeover =>
      _text('实体手柄已接管', 'Physical gamepad has control');
  String get otherSession => _text('另一会话正在控制', 'Another session has control');
  String get stockReadOnly => _text(
    '未找到控制适配入口。安装设备对应的 Zero 适配后可操控。',
    'Control adapter not found. Install the Zero adapter for this device to enable control.',
  );
  String get api40ReadOnlyBadge => _text('API 40 · 只读', 'API 40 · view only');
  String get api40ReadOnly => _text(
    '已连接内置摄像头和遥测。摇杆和动作需要设备端控制适配。',
    'Built-in camera and telemetry are available. Sticks and actions need the device-side control adapter.',
  );
  String get control40Fault => _text(
    '设备控制通道故障，回中未确认。需要在设备端安全恢复控制。',
    'Device control link fault. Neutral input is unconfirmed. Recover control on the device.',
  );
  String get api40JointNote => _text(
    '关节角度来自设备遥测。此接口不报告逐关节反馈的新鲜度。',
    'Joint angles come from the device telemetry. Per-joint feedback freshness is unavailable on this interface.',
  );
  String get policyConfigured => _text('策略配置', 'Policy configured');
  String get fallenState => _text('倾倒状态', 'Fall state');
  String get fallen => _text('检测到倾倒', 'Fall detected');
  String get noFall => _text('未检测到倾倒', 'No fall detected');
  String get waitingForStatus =>
      _text('等待最新设备状态', 'Waiting for fresh device status');
  String get connectToDrive =>
      _text('连接鸭鸭后才能操控', 'Connect to SharkDuck to enable control');
  String get prepareToDrive => _text(
    '完成准备与站立后启用摇杆',
    'Complete power-on prep and stand to enable the sticks',
  );
  String get headStickHint =>
      _text('左摇杆俯仰与转头', 'Left stick controls head pitch and yaw');
  String get walkStickHint =>
      _text('左摇杆平移 · 右摇杆转向', 'Left stick moves · Right stick turns');
  String get controls => _text('动作与摇杆', 'Actions and sticks');
  String get powerOnPrep => _text('上电准备', 'Power-on prep');
  String get stand => _text('站立', 'Stand');
  String get releaseTorque => _text('卸力', 'Release torque');
  String get rise => _text('起身', 'Rise');
  String get sit => _text('坐下', 'Sit');
  String get releasePending => _text(
    '输入已回中，设备释放回执待确认。',
    'Input is neutral. The robot has not confirmed control release.',
  );
  String get head => _text('头部', 'Head');
  String get walk => _text('行走', 'Walk');
  String get headPitchYaw => _text('俯仰 / 摇头', 'Pitch / Yaw');
  String get forwardStrafe => _text('前后 / 平移', 'Forward / Strafe');
  String get neckRoll => _text('颈部 / 侧倾', 'Neck / Roll');
  String get turnLeftRight => _text('左转 / 右转', 'Turn left / right');
  String get shortQuack => _text('短叫', 'Short quack');
  String get holdLongQuack => _text('按住长叫', 'Hold to quack');
  String get deviceActions => _text('设备动作', 'Device actions');
  String get playDead => _text('装死', 'Play dead');
  String get groundPick => _text('低头捡取', 'Pick up from ground');
  String get forwardRoll => _text('前滚翻', 'Forward roll');
  String get kickLeft => _text('左脚踢', 'Left kick');
  String get kickRight => _text('右脚踢', 'Right kick');
  String get rollerStand => _text('滑轮站立', 'Roller stand');
  String get getUp => _text('起身动作', 'Get up');
  String get noJointData => _text(
    '当前设备未提供实测关节数据。',
    'The device did not provide measured joint data.',
  );
  String get expired => _text('已过期', 'Stale');
  String get roll => _text('横滚', 'Roll');
  String get pitch => _text('俯仰', 'Pitch');
  String get waitingForSample => _text('等待新样本', 'Waiting for a fresh sample');
  String get homePosition => _text('归位', 'Home position');
  String get homed => _text('已归位', 'Homed');
  String get notHomed => _text('未归位', 'Not homed');
  String get sitting => _text('坐姿', 'Sitting');
  String get notSitting => _text('非坐姿', 'Not sitting');
  String get policy => _text('策略', 'Policy');
  String get enabled => _text('已启用', 'Enabled');
  String get disabled => _text('停用', 'Disabled');
  String get torque => _text('扭矩', 'Torque');
  String get torqueOn => _text('使能', 'On');
  String get torqueOff => _text('卸力', 'Released');
  String get unknown => _text('未知', 'Unknown');
  String get battery => _text('电池', 'Battery');
  String get boardTemp => _text('主控温度', 'Board temperature');
  String get maxServoTemp => _text('舵机最高温', 'Hottest servo');
  String get servosOnline => _text('舵机在线', 'Servos online');
  String get ready => _text('就绪', 'Ready');
  String get notReady => _text('未就绪', 'Not ready');
  String get deviceState => _text('设备状态', 'Device state');
  String get telemetry => _text('遥测', 'Telemetry');
  String get operation => _text('运行', 'Run');
  String get joints => _text('关节', 'Joints');
  String get pose => _text('姿态', 'Pose');
  String get diagnostics => _text('诊断', 'Diagnostics');
  String get copiedSummary => _text('已复制诊断摘要', 'Diagnostics summary copied');
  String get copySummary => _text('复制摘要', 'Copy summary');
  String get controlAvailable => _text('可领取控制', 'Control available');
  String get localControl => _text('本机正在控制', 'This device has control');
  String get physicalPriority => _text('实体手柄优先', 'Physical gamepad priority');
  String get controlUnavailable => _text('控制未就绪', 'Control unavailable');
  String get driveFocus => _text('驾驶控制', 'Driving controls');
  String get noNearbyDevice => _text(
    '附近暂无设备。也可以手动输入地址。',
    'No nearby devices found. You can enter the address manually.',
  );
  String get bluetoothPermissionDenied => _text(
    '附近设备权限未授予。可手动输入地址。',
    'Bluetooth permission was denied. You can enter the address manually.',
  );
  String get bluetoothDisabled => _text(
    '请开启蓝牙，或手动输入地址。',
    'Turn on Bluetooth or enter the address manually.',
  );
  String get bluetoothUnavailable => _text(
    '暂时无法搜索，可以手动输入地址。',
    'Could not search nearby devices. You can enter the address manually.',
  );
  String get bluetoothBusy => _text('正在搜索附近设备', 'Searching nearby devices');
  String get noNearbyNextStep => _text(
    '确认鸭鸭已开机，打开手机蓝牙并靠近鸭鸭后再搜。可以在鸭鸭联网前使用蓝牙配网。',
    'Turn on the duck and your phone’s Bluetooth, then move closer and search again. You can set up Wi-Fi over Bluetooth while the duck is offline.',
  );
  String get bluetoothPermissionNextStep => _text(
    '在系统设置的 SharkDuck 应用权限中允许“附近设备”（旧版 Android 为“位置”），然后重试。',
    'In Android settings, allow Nearby devices for SharkDuck (Location on older Android), then search again.',
  );
  String get bluetoothNextStep => _text(
    '在系统快捷设置中开启蓝牙，再搜索附近鸭鸭。',
    'Turn on Bluetooth in Android Quick Settings, then search again.',
  );
  String get bluetoothBusyNextStep => _text(
    '先完成系统权限提示，再重试搜索。',
    'Finish the Android permission prompt, then search again.',
  );
  String get bluetoothSearchNextStep => _text(
    '可稍后再搜索，或从路由器的已连接设备中查找鸭鸭的 IP。',
    'Try again later, or look up the duck’s IP in your router’s connected devices.',
  );
  String get releaseWarning => _text(
    '舵机释放后鸭鸭可能倒下。扶稳机身，再确认卸力。',
    'Servos may go limp and the robot may fall. Support it before confirming.',
  );
  String get confirmRelease => _text('确认卸力', 'Confirm release');
  String get stopInput => _text('回中', 'Stop input');
  String get drive => _text('驾驶', 'Drive');
  String get checkingCapabilities =>
      _text('正在检查设备控制能力', 'Checking device control support');
  String get capabilitiesUnavailable => _text(
    '暂时无法确认设备的控制能力。检查连接后重试。',
    'Could not verify control support. Check the connection and try again.',
  );
  String get retryCapabilities => _text('重新检查控制能力', 'Check control again');
  String get timedControlUnavailable => _text(
    '已识别适配，但设备当前未提供遥控。',
    'Adapter detected. The device does not currently offer remote control.',
  );
  String get telemetryLost => _text('遥测已失联', 'Telemetry connection lost');
  String get robotUnreachable => _text('机器人服务不可达', 'Could not reach the robot');
  String get inputStopped =>
      _text('操控已停止，请重新按下', 'Input stopped. Press again to resume.');
  String get commandAccepted => _text(
    '设备已受理，请查看状态回读',
    'The robot accepted the command. Check telemetry for the result.',
  );
  String get commandUnknown =>
      _text('结果待确认，请查看状态回读', 'Result unknown. Check telemetry.');
  String get commandUnconfirmed =>
      _text('操作未获得设备确认', 'The robot did not confirm the command');
  String get connectionState => _text('连接状态', 'Connection state');
  String get telemetryReceived => _text('收到', 'Received');
  String get telemetryStale => _text('缺失或过期', 'Missing or stale');
  String get authority => _text('控制权', 'Control authority');
  String get controlProtocol => _text('控制协议', 'Control protocol');
  String get unavailable => _text('不可用', 'Unavailable');
  String get connectionAttempts => _text('连接尝试', 'Connection attempts');
  String get samplesReceived => _text('遥测接收', 'Telemetry samples received');
  String get inputFramesReceived => _text('输入帧接收', 'Input frames accepted');
  String get unconfirmedReleases => _text('释放未确认', 'Unconfirmed releases');
  String get invalidAddress =>
      _text('请输入机器人局域网 IPv4 地址', 'Enter the robot’s LAN IPv4 address');
  String get invalidPort =>
      _text('端口范围为 1–65535', 'Port must be between 1 and 65535');
  String get connectionClosed => _text('连接已关闭', 'Connection closed');
  String get connectionTimeout => _text('连接超时', 'Connection timed out');
  String get sessionExpired => _text('机器人会话已过期', 'Robot session expired');
  String get incompatibleResponse =>
      _text('机器人响应格式不兼容', 'Incompatible response from the robot');
  String get requestRejected =>
      _text('机器人拒绝了请求', 'The robot rejected the request');
  String get videoTimeout => _text(
    '等待视频超时。检查摄像头服务和局域网。',
    'Timed out waiting for video. Check the camera service and local network.',
  );
  String get videoNegotiationFailed =>
      _text('视频协商未完成', 'Video negotiation did not complete');
  String get videoSignalingDisconnected =>
      _text('视频信令已断开', 'Video signaling disconnected');
  String get videoSignalingUnavailable =>
      _text('无法连接视频信令', 'Could not connect to video signaling');
  String get videoCameraUnavailable => _text(
    '无法连接视频信令。确认设备已启用摄像头。',
    'Could not connect to video signaling. Check that the camera is enabled on the device.',
  );
  String get videoTransportLost =>
      _text('视频传输已断开', 'The video stream was disconnected');
  String get videoSessionEnded =>
      _text('设备结束了视频会话', 'The device ended the video session');
  String get motionMode => _text('运动', 'Motion');
  String get controlPhase => _text('控制', 'Control');
  String get calibrationMode => _text('标定', 'Calibration');
  String get maintenanceMode => _text('维护', 'Maintenance');
}
