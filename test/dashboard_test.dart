import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sharkduck/app_strings.dart';
import 'package:sharkduck/discovery.dart';
import 'package:sharkduck/main.dart';
import 'package:sharkduck/robot_api.dart';
import 'package:sharkduck/robot_video.dart';
import 'package:sharkduck/touch_controls.dart';

void main() {
  _testLocales();
  final captureDir = Platform.environment['SHARKDUCK_SCREENSHOTS'];
  if (captureDir != null) {
    testWidgets('capture rendered Flutter dashboard preview', (tester) async {
      if (Platform.isWindows &&
          File(r'C:\Windows\Fonts\msyh.ttc').existsSync()) {
        final font = File(r'C:\Windows\Fonts\msyh.ttc').readAsBytesSync();
        await tester.runAsync(() async {
          final loader = FontLoader('Roboto');
          loader.addFont(Future.value(ByteData.sublistView(font)));
          await loader.load();
        });
      }
      final icons = Platform.environment['SHARKDUCK_MATERIAL_ICONS'];
      if (icons != null) {
        final bytes = File(icons).readAsBytesSync();
        await tester.runAsync(() async {
          final loader = FontLoader('MaterialIcons');
          loader.addFont(Future.value(ByteData.sublistView(bytes)));
          await loader.load();
        });
      }
      final harness = _Harness();
      await harness.open(tester, const Size(920, 560));
      await _capture(tester, captureDir, 'flutter-preview-disconnected.png');
      await harness.connect(tester);
      await _capture(tester, captureDir, 'flutter-preview-connected.png');
      await harness.pads(tester);
      await _capture(tester, captureDir, 'flutter-preview-controls.png');

      tester.view.physicalSize = const Size(640, 320);
      await tester.pumpAndSettle();
      await harness.pads(tester);
      expect(find.text('回中').hitTestable(), findsOneWidget);
      expect(find.byType(TouchStick).hitTestable(), findsNWidgets(2));
      await _capture(
        tester,
        captureDir,
        'flutter-preview-compact-controls.png',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      final typing = _Harness();
      await typing.open(tester, const Size(640, 320));
      final address = find.byKey(const Key('robot-address'));
      await tester.enterText(address, '192.168.1.50');
      tester.view.viewInsets = const FakeViewPadding(bottom: 135);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      await tester.ensureVisible(address);
      expect(address.hitTestable(), findsOneWidget);
      await _capture(tester, captureDir, 'flutter-preview-compact-insets.png');
    });
  }
  testWidgets('compact landscape keeps connection and stop reachable', (
    tester,
  ) async {
    final harness = _Harness();
    await harness.open(tester, const Size(640, 320));
    expect(find.text('SharkDuck · 鲨鱼鸭'), findsOneWidget);
    expect(
      find.byKey(const Key('robot-address')).hitTestable(),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await harness.connect(tester);
    expect(find.text('回中').hitTestable(), findsOneWidget);
    await tester.ensureVisible(find.byType(TouchStick).first);
    expect(find.byType(TouchStick), findsNWidgets(2));
    expect(find.text('回中').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'two simultaneous pointers drive independent axes and up releases only one',
    (tester) async {
      final harness = _Harness();
      await harness.open(tester, const Size(920, 510));
      await harness.connect(tester);
      final (left, right) = await harness.pads(tester);
      final leftPaint = find
          .descendant(
            of: find.byType(TouchStick).first,
            matching: find.byType(CustomPaint),
          )
          .first;
      final atRest = tester.widget<CustomPaint>(leftPaint).painter!;

      final leftFinger = await tester.startGesture(left, pointer: 11);
      await tester.pump();
      final pressed = tester.widget<CustomPaint>(leftPaint).painter!;
      expect(pressed.shouldRepaint(atRest), isTrue);
      expect(harness.frames, isEmpty);

      await leftFinger.moveTo(left + const Offset(0, -27));
      await tester.pump();
      final rightFinger = await tester.startGesture(right, pointer: 12);
      await rightFinger.moveTo(right + const Offset(29, 0));
      await tester.pump(const Duration(milliseconds: 120));
      expect(harness.frames.last.ly, lessThan(0));
      expect(harness.frames.last.rx, greaterThan(0));

      await rightFinger.up();
      await tester.pump(const Duration(milliseconds: 120));
      expect(harness.frames.last.ly, lessThan(0));
      expect(harness.frames.last.rx, isZero);
      await leftFinger.cancel();
      await tester.pump();
      expect(harness.released, 1);
    },
  );

  testWidgets(
    'a retained touch after a lifecycle reset needs a new down event',
    (tester) async {
      final harness = _Harness();
      await harness.open(tester, const Size(920, 510));
      await harness.connect(tester);
      final (left, _) = await harness.pads(tester);
      final oldFinger = await tester.startGesture(left, pointer: 21);
      await oldFinger.moveTo(left + const Offset(0, -29));
      await tester.pump();
      expect(harness.frames, isNotEmpty);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(harness.released, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      final stoppedAt = harness.frames.length;
      await oldFinger.moveTo(left + const Offset(0, 26));
      await tester.pump(const Duration(milliseconds: 130));
      expect(harness.frames, hasLength(stoppedAt));
      await oldFinger.up();
      final (newLeft, _) = await harness.pads(tester);
      final newFinger = await tester.startGesture(newLeft, pointer: 22);
      await newFinger.moveTo(newLeft + const Offset(0, 25));
      await tester.pump();
      expect(harness.frames.length, greaterThan(stoppedAt));
      await newFinger.up();
      await tester.pump();
    },
  );

  testWidgets(
    'foreground width crossing releases held input and requires a new touch',
    (tester) async {
      final harness = _Harness(language: AppLanguage.en);
      await harness.open(tester, const Size(640, 320));
      await harness.connect(tester);
      final (left, _) = await harness.pads(tester);
      final held = await tester.startGesture(left, pointer: 41);
      await held.moveTo(left + const Offset(0, -25));
      await tester.pump();
      expect(harness.frames.last.ly, lessThan(0));
      final beforeResize = harness.frames.length;

      tester.view.physicalSize = const Size(600, 320);
      await tester.pump();
      await held.moveTo(left + const Offset(0, 27));
      await held.up();
      await tester.pump(const Duration(milliseconds: 130));
      expect(
        harness.released,
        1,
        reason: 'Held input must release when the foreground dashboard changes layout',
      );
      expect(harness.frames, hasLength(beforeResize));
      expect(harness.connections, 1);
      expect(find.text('Stop input').hitTestable(), findsOneWidget);

      final (newLeft, _) = await harness.pads(tester);
      final next = await tester.startGesture(newLeft, pointer: 42);
      await next.moveTo(newLeft + const Offset(0, 25));
      await tester.pump();
      expect(harness.frames.length, greaterThan(beforeResize));
      expect(harness.frames.last.ly, greaterThan(0));
      await next.up();
      await tester.pump();
      expect(harness.released, 2);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('moving a side inset releases input even at the same width', (
    tester,
  ) async {
    final harness = _Harness();
    const initialInsets = FakeViewPadding(left: 36);
    tester.view.viewPadding = initialInsets;
    tester.view.padding = initialInsets;
    addTearDown(tester.view.resetViewPadding);
    addTearDown(tester.view.resetPadding);
    await harness.open(tester, const Size(640, 320));
    await harness.connect(tester);
    final (left, _) = await harness.pads(tester);
    final held = await tester.startGesture(left);
    await held.moveTo(left + const Offset(0, -25));
    await tester.pump();
    expect(harness.frames.last.ly, lessThan(0));
    final beforeInsets = harness.frames.length;

    const shiftedInsets = FakeViewPadding(right: 36);
    tester.view.viewPadding = shiftedInsets;
    tester.view.padding = shiftedInsets;
    await tester.pump();
    await held.up();
    await tester.pump(const Duration(milliseconds: 130));
    expect(harness.released, 1);
    expect(harness.frames, hasLength(beforeInsets));
    expect(harness.connections, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('keyboard insets preserve the active touch until pointer-up', (
    tester,
  ) async {
    final harness = _Harness();
    await harness.open(tester, const Size(640, 320));
    await harness.connect(tester);
    final (left, _) = await harness.pads(tester);
    final held = await tester.startGesture(left);
    await held.moveTo(left + const Offset(0, -25));
    await tester.pump();
    expect(harness.frames.last.ly, lessThan(0));
    final beforeInsets = harness.frames.length;

    tester.view.viewInsets = const FakeViewPadding(bottom: 132);
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    await held.moveTo(left + const Offset(0, -22));
    await tester.pump(const Duration(milliseconds: 130));
    expect(harness.released, 0);
    expect(harness.frames.length, greaterThan(beforeInsets));
    expect(harness.frames.last.ly, lessThan(0));

    await held.up();
    await tester.pump();
    expect(harness.released, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'keyboard control releases on Escape and requires key-up before repress',
    (tester) async {
      final harness = _Harness();
      await harness.open(tester, const Size(920, 510));
      await harness.connect(tester);
      final (left, _) = await harness.pads(tester);
      await tester.tapAt(left);
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyW);
      await tester.pump();
      expect(harness.frames.last.ly, -1);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(harness.released, 1);
      final stoppedAt = harness.frames.length;
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyW);
      await tester.pump(const Duration(milliseconds: 130));
      expect(harness.frames, hasLength(stoppedAt));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyW);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyW);
      await tester.pump();
      expect(harness.frames.length, greaterThan(stoppedAt));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyW);
      await tester.pump();
      expect(harness.released, 2);
    },
  );

  testWidgets('video failure and retry preserve the connected drive surface', (
    tester,
  ) async {
    final harness = _Harness();
    await harness.open(tester, const Size(920, 510));
    await harness.connect(tester);
    await tester.ensureVisible(find.text('打开视频'));
    await tester.tap(find.text('打开视频'));
    await tester.pumpAndSettle();
    expect(find.text('视频已断开'), findsOneWidget);
    expect(find.text('回中').hitTestable(), findsOneWidget);
    final (left, _) = await harness.pads(tester);
    final finger = await tester.startGesture(left);
    await finger.moveTo(left + const Offset(0, -28));
    await tester.pump();
    expect(harness.frames.last.ly, lessThan(0));
    await finger.up();
    await tester.pump();

    await tester.ensureVisible(find.text('重试视频'));
    await tester.tap(find.text('重试视频'));
    await tester.pumpAndSettle();
    final liveVideo = find.byKey(const Key('simulated-video'));
    expect(liveVideo, findsOneWidget);
    final frame = tester.getSize(liveVideo);
    expect(frame.width / frame.height, closeTo(16 / 9, .01));
    await tester.tap(find.byTooltip('旋转视频 90°'));
    await tester.pumpAndSettle();
    expect(harness.video.quarterTurns, 1);
    expect(harness.connections, 1);
  });

  testWidgets('回中 fences older touch events before the next rebuild', (
    tester,
  ) async {
    final harness = _Harness();
    await harness.open(tester, const Size(920, 510));
    await harness.connect(tester);
    final (left, _) = await harness.pads(tester);
    final held = await tester.startGesture(left, pointer: 25);
    await held.moveTo(left + const Offset(0, -27));
    await tester.pump();
    expect(harness.frames, isNotEmpty);

    await tester.tap(find.text('回中'), pointer: 26);
    final before = harness.frames.length;
    await held.moveTo(left + const Offset(0, 27));
    await held.up();
    await tester.pump(const Duration(milliseconds: 130));
    expect(harness.frames, hasLength(before));
    expect(tester.takeException(), isNull);
  });

  testWidgets('relax dialog cannot act after a new connection generation', (
    tester,
  ) async {
    final harness = _Harness();
    await harness.open(tester, const Size(920, 510));
    await harness.connect(tester);
    await tester.ensureVisible(find.text('卸力'));
    await tester.tap(find.text('卸力'));
    await tester.pumpAndSettle();
    expect(find.text('确认卸力'), findsOneWidget);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(harness.connections, 2);
    if (find.text('确认卸力').evaluate().isNotEmpty) {
      await tester.tap(find.text('确认卸力'));
      await tester.pumpAndSettle();
    }
    expect(harness.commands, isEmpty);
  });

  testWidgets('reduce motion removes expansion and confirmation transitions', (
    tester,
  ) async {
    final harness = _Harness(language: AppLanguage.en)
      ..skills = const ['sit_toggle', 'play_dead'];
    await harness.open(tester, const Size(640, 320));
    await harness.connect(tester);
    final tile = find.widgetWithText(ExpansionTile, 'Device actions');
    expect(
      tester.widget<ExpansionTile>(tile).expansionAnimationStyle?.duration,
      isNot(Duration.zero),
    );

    final dispatcher = tester.binding.platformDispatcher;
    dispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      disableAnimations: true,
      reduceMotion: true,
    );
    addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pump();
    final style = tester.widget<ExpansionTile>(tile).expansionAnimationStyle;
    expect(style?.duration, Duration.zero);
    expect(style?.reverseDuration, Duration.zero);
    await _press(tester, 'Device actions', settle: false);
    expect(find.text('Play dead'), findsOneWidget);

    await _press(tester, 'Release torque', settle: false);
    final dialog = find.byType(AlertDialog);
    expect(dialog, findsOneWidget);
    final route = ModalRoute.of(tester.element(dialog))!;
    expect(route.animation?.status, AnimationStatus.completed);
    expect(find.text('Confirm release').hitTestable(), findsOneWidget);
    await _press(tester, 'Cancel', settle: false);
    await tester.pump();
    expect(dialog, findsNothing);
    expect(harness.commands, isEmpty);

    harness.video.holdConnecting = true;
    await _press(tester, 'Open video', settle: false);
    expect(find.text('Waiting for video'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _capture(WidgetTester tester, String folder, String name) async {
  final node = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const Key('preview-boundary')),
  );
  await tester.runAsync(() async {
    final frame = await node.toImage(pixelRatio: 1.25);
    final bytes = await frame.toByteData(format: ui.ImageByteFormat.png);
    File('$folder/$name').writeAsBytesSync(bytes!.buffer.asUint8List());
    frame.dispose();
  });
}

class _Harness {
  _Harness({this.language = AppLanguage.zh});

  final AppLanguage language;

  final frames = <InputFrame>[];
  final commands = <RobotCommand>[];
  final video = _TestVideo();
  final samples = StreamController<RobotStatus>.broadcast(sync: true);
  DeviceDiscovery discovery = const _NoNearbyRobots();
  Future<RobotHello> Function()? connectRobot;
  RobotStatus status = _readyStatus();
  RobotCapabilities capabilities = const RobotCapabilities(
    commands: {
      RobotCommand.prepareHome,
      RobotCommand.stand,
      RobotCommand.relax,
    },
    jointStatus: true,
    timedInput: true,
  );
  List<String> skills = const ['sit_toggle'];
  ControlReply commandReply = const ControlReply(accepted: true);
  ControlReply releaseReply = const ControlReply(
    accepted: true,
    ownsInput: false,
    inputActive: false,
  );
  int released = 0, connections = 0;

  void receive(RobotStatus value) {
    status = value;
    samples.add(value);
  }

  Future<void> open(WidgetTester tester, Size size) async {
    addTearDown(samples.close);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      RepaintBoundary(
        key: const Key('preview-boundary'),
        child: SharkDuckApp(
          language: language,
          apiFactory: (endpoint) => _TestRobot(endpoint, this),
          discovery: discovery,
          videoFactory: () => video,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> connect(WidgetTester tester) async {
    await tester.enterText(
      find.byKey(const Key('robot-address')),
      '192.168.1.50',
    );
    final english = language == AppLanguage.en;
    await _press(tester, english ? 'Connect' : '连接');
    expect(find.text(english ? 'Robot online' : '机器人在线'), findsOneWidget);
  }

  Future<(Offset, Offset)> pads(WidgetTester tester) async {
    final sticks = find.byType(TouchStick);
    await tester.ensureVisible(sticks.first);
    await tester.pumpAndSettle();
    final left = find.descendant(
      of: sticks.at(0),
      matching: find.byType(CustomPaint),
    );
    final right = find.descendant(
      of: sticks.at(1),
      matching: find.byType(CustomPaint),
    );
    return (tester.getCenter(left.first), tester.getCenter(right.first));
  }
}

RobotStatus _readyStatus({
  bool physicalGamepad = false,
  bool controlled = false,
  bool online = true,
  bool jointStatusFresh = true,
  bool sitting = false,
}) => RobotStatus(
  online: online,
  mode: 'motion',
  phase: 'control',
  batteryVolts: 7.2,
  servoOnline: 15,
  servoTotal: 15,
  servoSampleFresh: true,
  sampleAgeMs: 0,
  imuReady: true,
  physicalGamepad: physicalGamepad,
  controlled: controlled,
  homed: true,
  policyEnabled: true,
  torqueState: 'on',
  torqueOffPending: false,
  sitting: sitting,
  jointStatusFresh: jointStatusFresh,
  rollDegrees: 0,
  pitchDegrees: 2.3,
  joints: const [JointReading(id: 1, name: 'hip', angleDegrees: 0)],
);

class _TestRobot implements RobotApi {
  _TestRobot(this.endpoint, this.harness);
  @override
  final RobotEndpoint endpoint;
  final _Harness harness;

  @override
  Future<RobotHello> connect() async {
    harness.connections++;
    final connect = harness.connectRobot;
    if (connect != null) return connect();
    return _testHello;
  }

  @override
  Future<RobotStatus> readStatus() async => harness.status;

  @override
  Stream<RobotStatus> watchStatus() => harness.samples.stream;

  @override
  Future<RobotCapabilities> readCapabilities() async => harness.capabilities;

  @override
  Future<List<String>> readSkills() async => harness.skills;

  @override
  Future<ControlReply> arm(
    String client,
    int seq, {
    InputCancellation? cancellation,
  }) async => ControlReply(accepted: true, permit: 'test-arm-$seq');

  @override
  Future<ControlReply> timedFrame(
    String client,
    int seq,
    String permit,
    InputFrame frame, {
    InputCancellation? cancellation,
  }) async {
    harness.frames.add(frame);
    return ControlReply(
      accepted: true,
      inputActive: !frame.isNeutral,
      ownsInput: !frame.isNeutral,
      permit: 'test-frame-$seq',
    );
  }

  @override
  Future<ControlReply> timedRelease(String client, int seq) async {
    harness.released++;
    return harness.releaseReply;
  }

  @override
  Future<ControlReply> perform(
    String client,
    int seq,
    String permit,
    RobotCommand command, {
    InputCancellation? cancellation,
  }) async {
    harness.commands.add(command);
    return harness.commandReply;
  }

  @override
  void close() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoNearbyRobots implements DeviceDiscovery {
  const _NoNearbyRobots();
  @override
  Future<List<RobotEndpoint>> scan() async => [];
  @override
  Future<void> cancel() async {}
}

class _TestVideo extends RobotVideo {
  @override
  VideoPhase phase = VideoPhase.idle;
  @override
  int quarterTurns = 0;
  @override
  String? get message => null;
  @override
  int? get width => 640;
  @override
  int? get height => 360;
  int starts = 0;
  bool holdConnecting = false;

  @override
  Future<void> start(RobotEndpoint endpoint) async {
    phase = holdConnecting
        ? VideoPhase.connecting
        : starts++ == 0
        ? VideoPhase.failed
        : VideoPhase.live;
    notifyListeners();
  }

  @override
  Future<void> stop() async {
    phase = VideoPhase.idle;
    notifyListeners();
  }

  @override
  void rotate() {
    quarterTurns = (quarterTurns + 1) % 4;
    notifyListeners();
  }

  @override
  Widget view() =>
      const ColoredBox(key: Key('simulated-video'), color: Colors.cyan);
}

void _testLocales() {
  for (final language in AppLanguage.values) {
    final english = language == AppLanguage.en;
    String label(String zh, String en) => english ? en : zh;

    testWidgets(
      '${language.name} idle and failed video leave standing reachable in portrait',
      (tester) async {
        final harness = _Harness(language: language);
        await harness.open(tester, const Size(360, 740));
        await harness.connect(tester);

        final stand = find.text(label('站立', 'Stand'));
        expect(find.text(label('视频待机', 'Video off')), findsOneWidget);
        expect(stand.hitTestable(), findsOneWidget);

        await _press(tester, label('打开视频', 'Open video'));
        expect(find.text(label('视频已断开', 'Video disconnected')), findsOneWidget);
        expect(find.text(label('机器人在线', 'Robot online')), findsOneWidget);
        expect(stand.hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '${language.name} wide landscape places camera left of the action controls',
      (tester) async {
        final harness = _Harness(language: language);
        await harness.open(tester, const Size(920, 460));
        await harness.connect(tester);

        final camera = find.text(label('打开视频', 'Open video'));
        final controls = find.text(label('站立', 'Stand'));
        expect(camera, findsOneWidget);
        expect(controls, findsOneWidget);
        final videoBounds = tester.getRect(camera);
        final standBounds = tester.getRect(controls);
        expect(
          videoBounds.left,
          lessThan(standBounds.left),
          reason: 'Open video at $videoBounds and Stand at $standBounds',
        );
        await tester.ensureVisible(controls);
        await tester.pumpAndSettle();
        expect(controls.hitTestable(), findsOneWidget);
        expect(
          find.text(label('回中', 'Stop input')).hitTestable(),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '${language.name} large text keeps narrow-screen navigation and stop reachable',
      (tester) async {
        final dispatcher = tester.binding.platformDispatcher;
        dispatcher.textScaleFactorTestValue = 1.25;
        addTearDown(dispatcher.clearTextScaleFactorTestValue);
        final harness = _Harness(language: language);
        const narrowSize = Size(360, 740);
        await harness.open(tester, narrowSize);
        await harness.connect(tester);

        final viewport = Offset.zero & narrowSize;
        final drive = label('驾驶', 'Drive');
        final telemetry = label('遥测', 'Telemetry');
        final diagnostics = label('诊断', 'Diagnostics');
        final stop = find.text(label('回中', 'Stop input'));
        for (final tab in [drive, telemetry, diagnostics]) {
          final finder = find.text(tab).first;
          expect(finder.hitTestable(), findsOneWidget);
          expect(viewport.contains(tester.getTopLeft(finder)), isTrue);
          expect(
            viewport.contains(
              tester.getBottomRight(finder) - const Offset(1, 1),
            ),
            isTrue,
          );
        }

        await _press(tester, telemetry, first: true);
        expect(find.text('7.2 V'), findsOneWidget);
        expect(stop.hitTestable(), findsOneWidget);
        await _press(tester, diagnostics, first: true);
        expect(find.byType(SelectableText), findsOneWidget);
        expect(stop.hitTestable(), findsOneWidget);
        await _press(tester, drive, first: true);
        expect(find.text(label('机器人在线', 'Robot online')), findsOneWidget);
        expect(stop.hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '${language.name} setup errors stay reachable with a keyboard',
      (tester) async {
        final dispatcher = tester.binding.platformDispatcher;
        dispatcher.localeTestValue = Locale(english ? 'zh' : 'en');
        addTearDown(dispatcher.clearLocaleTestValue);
        final discovery = _ScriptedDiscovery();
        final harness = _Harness(language: language)..discovery = discovery;
        await harness.open(tester, const Size(640, 320));
        final address = find.byKey(const Key('robot-address'));
        expect(
          Localizations.localeOf(tester.element(address)).languageCode,
          language.name,
        );
        expect(address.hitTestable(), findsOneWidget);
        expect(find.text(label('局域网 IP', 'LAN IPv4 address')), findsOneWidget);

        await tester.enterText(address, 'invalid-host');
        tester.view.viewInsets = const FakeViewPadding(bottom: 132);
        addTearDown(tester.view.resetViewInsets);
        await tester.pumpAndSettle();
        await tester.ensureVisible(address);
        expect(address.hitTestable(), findsOneWidget);
        await _press(tester, label('连接', 'Connect'));
        final invalid = find.text(
          label('请输入机器人局域网 IPv4 地址', 'Enter the robot’s LAN IPv4 address'),
        );
        await tester.ensureVisible(invalid);
        expect(invalid.hitTestable(), findsOneWidget);
        expect(harness.connections, 0);
        _expectLanguage(tester, english);

        tester.view.resetViewInsets();
        final pendingScan = Completer<List<RobotEndpoint>>();
        discovery.pending = pendingScan.future;
        await _press(tester, label('搜索附近鸭鸭', 'Search nearby'), settle: false);
        expect(find.text(label('取消搜索', 'Cancel search')), findsOneWidget);
        _expectLanguage(tester, english);
        await _press(tester, label('取消搜索', 'Cancel search'));
        pendingScan.complete([RobotEndpoint.parse('192.168.1.61')]);
        await tester.pumpAndSettle();
        expect(find.text('192.168.1.61'), findsNothing);
        expect(discovery.cancels, 1);
        discovery.pending = null;
        const errors = [
          (
            'permission',
            '附近设备权限未授予。可手动输入地址。',
            'Bluetooth permission was denied. You can enter the address manually.',
          ),
          (
            'disabled',
            '请开启蓝牙，或手动输入地址。',
            'Turn on Bluetooth or enter the address manually.',
          ),
          (
            'unexpected',
            '暂时无法搜索，可以手动输入地址。',
            'Could not search nearby devices. You can enter the address manually.',
          ),
        ];
        for (final (code, zh, en) in errors) {
          discovery.error = PlatformException(code: code);
          await _press(tester, label('搜索附近鸭鸭', 'Search nearby'));
          expect(find.text(label(zh, en)), findsOneWidget);
          _expectLanguage(tester, english);
        }
        discovery.error = null;
        await _press(tester, label('搜索附近鸭鸭', 'Search nearby'));
        expect(
          find.text(
            label(
              '附近暂无设备。也可以手动输入地址。',
              'No nearby devices found. You can enter the address manually.',
            ),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        _expectLanguage(tester, english);
      },
    );

    testWidgets(
      '${language.name} cancel, reconnect and background reset input',
      (tester) async {
        final first = Completer<RobotHello>();
        final resumed = Completer<RobotHello>();
        final harness = _Harness(language: language);
        harness.connectRobot = () async => switch (harness.connections) {
          1 => first.future,
          2 => throw const RobotException(RobotFailure.unauthorized),
          4 => resumed.future,
          _ => _testHello,
        };
        await harness.open(tester, const Size(640, 320));
        await tester.enterText(
          find.byKey(const Key('robot-address')),
          '192.168.1.50',
        );
        await _press(tester, label('连接', 'Connect'), settle: false);
        expect(find.text(label('正在连接', 'Connecting')), findsOneWidget);
        _expectLanguage(tester, english);
        await _press(tester, label('取消', 'Cancel'));
        first.complete(_testHello);
        await tester.pumpAndSettle();
        expect(
          find.text(label('连接鸭鸭', 'Connect to SharkDuck')),
          findsOneWidget,
        );
        expect(harness.connections, 1);

        await _press(tester, label('连接', 'Connect'), settle: false);
        expect(
          find.text(label('机器人会话已过期', 'Robot session expired')),
          findsOneWidget,
        );
        _expectLanguage(tester, english);
        await tester.pump(const Duration(milliseconds: 700));
        await tester.pumpAndSettle();
        expect(find.text(label('机器人在线', 'Robot online')), findsOneWidget);

        final (left, _) = await harness.pads(tester);
        final held = await tester.startGesture(left, pointer: 31);
        await held.moveTo(left + const Offset(0, -24));
        await tester.pump();
        expect(harness.frames.last.ly, lessThan(0));
        final before = harness.frames.length;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        expect(find.text(label('连接已暂停', 'Connection paused')), findsOneWidget);
        expect(harness.released, 1);
        _expectLanguage(tester, english);

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(find.text(label('正在重新连接', 'Reconnecting')), findsOneWidget);
        _expectLanguage(tester, english);
        resumed.complete(_testHello);
        await tester.pumpAndSettle();
        await held.moveTo(left + const Offset(0, 24));
        await held.up();
        await tester.pump(const Duration(milliseconds: 130));
        expect(harness.frames, hasLength(before));
        expect(
          find.text(label('回中', 'Stop input')).hitTestable(),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '${language.name} action confirmation and contested authority',
      (tester) async {
        final harness = _Harness(language: language)
          ..skills = const ['sit_toggle', 'play_dead', 'kick_left'];
        await harness.open(tester, const Size(640, 320));
        await harness.connect(tester);
        expect(
          find.text(label('站立控制就绪', 'Standing control ready')),
          findsOneWidget,
        );
        _expectLanguage(tester, english);

        harness.receive(_readyStatus(physicalGamepad: true));
        await tester.pump();
        expect(
          find.text(label('实体手柄已接管', 'Physical gamepad has control')),
          findsOneWidget,
        );
        _expectLanguage(tester, english);
        harness.receive(_readyStatus(controlled: true));
        await tester.pump();
        expect(
          find.text(label('另一会话正在控制', 'Another session has control')),
          findsWidgets,
        );
        _expectLanguage(tester, english);

        harness.receive(_readyStatus());
        await tester.pump();
        await _press(tester, label('卸力', 'Release torque'));
        expect(
          find.text(
            label(
              '舵机释放后鸭鸭可能倒下。扶稳机身，再确认卸力。',
              'Servos may go limp and the robot may fall. Support it before confirming.',
            ),
          ),
          findsOneWidget,
        );
        _expectLanguage(tester, english);
        await _press(tester, label('取消', 'Cancel'));
        expect(harness.commands, isEmpty);

        await _press(tester, label('卸力', 'Release torque'));
        await _press(tester, label('确认卸力', 'Confirm release'));
        expect(harness.commands, [RobotCommand.relax]);
        expect(
          find.text(
            label(
              '设备已受理，请查看状态回读',
              'The robot accepted the command. Check telemetry for the result.',
            ),
          ),
          findsOneWidget,
        );
        _expectLanguage(tester, english);
        harness.receive(_readyStatus());
        harness.commandReply = const ControlReply(accepted: false);
        await tester.pump();
        await _press(tester, label('站立', 'Stand'));
        expect(
          find.text(
            label('操作未获得设备确认', 'The robot did not confirm the command'),
          ),
          findsOneWidget,
        );
        _expectLanguage(tester, english);
        harness.receive(_readyStatus());
        harness.commandReply = const ControlReply(
          accepted: false,
          unknown: true,
        );
        await tester.pump();
        await _press(tester, label('站立', 'Stand'));
        expect(
          find.text(label('结果待确认，请查看状态回读', 'Result unknown. Check telemetry.')),
          findsOneWidget,
        );
        _expectLanguage(tester, english);
        await _press(tester, label('设备动作', 'Device actions'));
        expect(find.text(label('装死', 'Play dead')), findsOneWidget);
        expect(find.text(label('左脚踢', 'Left kick')), findsOneWidget);
        _expectLanguage(tester, english);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '${language.name} video, live and stale telemetry, and diagnostics',
      (tester) async {
        final harness = _Harness(language: language)
          ..releaseReply = const ControlReply(accepted: false);
        await harness.open(tester, const Size(920, 560));
        await _press(tester, label('诊断', 'Diagnostics'), first: true);
        final initialSummary = tester.widget<SelectableText>(
          find.byType(SelectableText),
        );
        expect(
          initialSummary.data,
          contains(label('连接状态 未连接', 'Connection state Disconnected')),
        );
        await _press(tester, label('驾驶', 'Drive'));
        await harness.connect(tester);
        expect(find.text(label('视频待机', 'Video off')), findsOneWidget);
        await _press(tester, label('打开视频', 'Open video'));
        expect(find.text(label('视频已断开', 'Video disconnected')), findsOneWidget);
        _expectLanguage(tester, english);
        await _press(tester, label('重试视频', 'Retry video'));
        expect(find.byKey(const Key('simulated-video')), findsOneWidget);
        _expectLanguage(tester, english);

        final (left, _) = await harness.pads(tester);
        final held = await tester.startGesture(left);
        await held.moveTo(left + const Offset(0, -24));
        await tester.pump();
        await held.cancel();
        await tester.pumpAndSettle();
        expect(
          find.text(
            label(
              '输入已回中，设备释放回执待确认。',
              'Input is neutral. The robot has not confirmed control release.',
            ),
          ),
          findsOneWidget,
        );
        _expectLanguage(tester, english);

        await _press(tester, label('遥测', 'Telemetry'), first: true);
        expect(find.text('7.2 V'), findsOneWidget);
        _expectLanguage(tester, english);
        await _press(tester, label('关节', 'Joints'));
        expect(find.text(label('关节 1', 'Joint 1')), findsOneWidget);
        expect(find.text('0.0°'), findsOneWidget);
        _expectLanguage(tester, english);
        harness.receive(_readyStatus(jointStatusFresh: false));
        await tester.pump();
        expect(find.text(label('已过期', 'Stale')), findsOneWidget);
        _expectLanguage(tester, english);
        await _press(tester, label('姿态', 'Pose'));
        expect(
          find.text(label('等待新样本', 'Waiting for a fresh sample')),
          findsWidgets,
        );
        _expectLanguage(tester, english);

        String? copiedText;
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = (call.arguments as Map)['text'] as String;
          }
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        harness.receive(_readyStatus(physicalGamepad: true));
        await tester.pump();
        await _press(tester, label('诊断', 'Diagnostics'), first: true);
        await _press(tester, label('复制摘要', 'Copy summary'));
        expect(
          copiedText,
          contains(label('连接状态 已连接', 'Connection state Connected')),
        );
        expect(
          copiedText,
          contains(
            label('控制权 实体手柄优先', 'Control authority Physical gamepad priority'),
          ),
        );
        if (english) expect(copiedText, isNot(matches(_han)));
        expect(
          find.text(label('已复制诊断摘要', 'Diagnostics summary copied')),
          findsOneWidget,
        );
        _expectLanguage(tester, english);
        expect(tester.takeException(), isNull);
      },
    );
  }
}

Future<void> _press(
  WidgetTester tester,
  String text, {
  bool settle = true,
  bool first = false,
}) async {
  final found = find.text(text);
  final target = first ? found.first : found;
  await tester.ensureVisible(target);
  await tester.tap(target.hitTestable());
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

final _han = RegExp(r'[\u3400-\u9fff\uf900-\ufaff]');

void _expectLanguage(WidgetTester tester, bool english) {
  if (!english) return;
  final visible = [
    for (final widget in tester.allWidgets)
      ...switch (widget) {
        Text(:final data, :final textSpan) => [
          data ?? textSpan?.toPlainText() ?? '',
        ],
        SelectableText(:final data, :final textSpan) => [
          data ?? textSpan?.toPlainText() ?? '',
        ],
        Tooltip(:final message) => [message ?? ''],
        Semantics(:final properties) => [
          properties.label ?? '',
          properties.hint ?? '',
        ],
        InputDecorator(:final decoration) => [
          decoration.labelText ?? '',
          decoration.hintText ?? '',
          decoration.errorText ?? '',
        ],
        _ => const <String>[],
      },
  ];
  expect(
    visible.where(_han.hasMatch).where((line) => line != 'SharkDuck · 鲨鱼鸭'),
    isEmpty,
  );
}

const _testHello = RobotHello(
  hostname: 'fixture-duck',
  version: '1.0.340',
  setupHotspot: false,
);

class _ScriptedDiscovery implements DeviceDiscovery {
  PlatformException? error;
  Future<List<RobotEndpoint>>? pending;
  int cancels = 0;

  @override
  Future<List<RobotEndpoint>> scan() async {
    final failure = error;
    if (failure != null) throw failure;
    final result = pending;
    if (result != null) return result;
    return const [];
  }

  @override
  Future<void> cancel() async {
    cancels++;
  }
}
