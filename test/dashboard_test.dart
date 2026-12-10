import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sharkduck/discovery.dart';
import 'package:sharkduck/main.dart';
import 'package:sharkduck/robot_api.dart';
import 'package:sharkduck/robot_video.dart';
import 'package:sharkduck/touch_controls.dart';

void main() {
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

      final leftFinger = await tester.startGesture(left, pointer: 11);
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
    expect(find.byKey(const Key('simulated-video')), findsOneWidget);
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
  final frames = <InputFrame>[];
  final commands = <RobotCommand>[];
  final video = _TestVideo();
  int released = 0, connections = 0;

  Future<void> open(WidgetTester tester, Size size) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      RepaintBoundary(
        key: const Key('preview-boundary'),
        child: SharkDuckApp(
          apiFactory: (endpoint) => _TestRobot(endpoint, this),
          discovery: const _NoNearbyRobots(),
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
    await tester.tap(find.text('连接'));
    await tester.pumpAndSettle();
    expect(find.text('机器人在线'), findsOneWidget);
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

class _TestRobot implements RobotApi {
  _TestRobot(this.endpoint, this.harness);
  @override
  final RobotEndpoint endpoint;
  final _Harness harness;

  @override
  Future<RobotHello> connect() async {
    harness.connections++;
    return const RobotHello(
      hostname: '测试鸭鸭',
      version: '1.0.340',
      setupHotspot: false,
    );
  }

  @override
  Future<RobotStatus> readStatus() async => const RobotStatus(
    online: true,
    mode: 'motion',
    phase: 'control',
    batteryVolts: 7.2,
    servoOnline: 15,
    servoTotal: 15,
    servoSampleFresh: true,
    sampleAgeMs: 0,
    imuReady: true,
    physicalGamepad: false,
    controlled: false,
    homed: true,
    policyEnabled: true,
    torqueState: 'on',
    torqueOffPending: false,
    sitting: false,
    jointStatusFresh: true,
  );

  @override
  Stream<RobotStatus> watchStatus() => const Stream.empty();
  @override
  Future<RobotCapabilities> readCapabilities() async => const RobotCapabilities(
    commands: {
      RobotCommand.prepareHome,
      RobotCommand.stand,
      RobotCommand.relax,
    },
    jointStatus: true,
    timedInput: true,
  );

  @override
  Future<List<String>> readSkills() async => const ['sit_toggle'];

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
    return const ControlReply(
      accepted: true,
      ownsInput: false,
      inputActive: false,
    );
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
    return const ControlReply(accepted: true);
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

  @override
  Future<void> start(RobotEndpoint endpoint) async {
    phase = starts++ == 0 ? VideoPhase.failed : VideoPhase.live;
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
