/// The selected app edition, independent of the phone's language.
enum AppLanguage {
  zh('zh'),
  en('en');

  const AppLanguage(this.code);
  final String code;

  static AppLanguage fromFlavor(String? flavor) =>
      flavor == 'en' ? AppLanguage.en : AppLanguage.zh;
}

/// Presentation strings shared by the dashboard and its controllers.
class AppStrings {
  const AppStrings(this.language);

  static const zh = AppStrings(AppLanguage.zh);

  final AppLanguage language;

  String _text(String zh, String en) => language == AppLanguage.en ? en : zh;

  String jointNumber(int id) => _text('关节 $id', 'Joint $id');

  String get appTitle => _text('SharkDuck · 鲨鱼鸭', 'SharkDuck');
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
  String get searchNearby => _text('搜索附近鸭鸭', 'Search nearby');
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
    '连接了原版 V340。安装 Zero 适配后可操控。',
    'Stock V340 connected. Install the Zero adapter to enable control.',
  );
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
  String get releaseWarning => _text(
    '舵机释放后鸭鸭可能倒下。扶稳机身，再确认卸力。',
    'Servos may go limp and the robot may fall. Support it before confirming.',
  );
  String get confirmRelease => _text('确认卸力', 'Confirm release');
  String get stopInput => _text('回中', 'Stop input');
  String get drive => _text('驾驶', 'Drive');
  String get capabilitiesUnavailable =>
      _text('设备能力暂不可用', 'Device capabilities are temporarily unavailable');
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
