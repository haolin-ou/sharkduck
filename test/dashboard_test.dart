import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sharkduck/app_strings.dart';
import 'package:sharkduck/ble_provisioning.dart';
import 'package:sharkduck/discovery.dart';
import 'package:sharkduck/language_preference.dart';
import 'package:sharkduck/main.dart';
import 'package:sharkduck/recent_device.dart';
import 'package:sharkduck/robot_api.dart';
import 'package:sharkduck/robot_video.dart';
import 'package:sharkduck/touch_controls.dart';

void main() {
  _hotspotTests();
  _automaticTests();
  _driveMetersTests();
  _controlStatusTests();
  _fullscreenTests();
  _captureTests();
  _firstDiscoveryTests();
  _testLocales();
  _testLanguageSettings();
  _testBluetoothProvisioning();
  for (final language in AppLanguage.values) {
    testWidgets(
      '${language.name} API 40 bridge fault keeps telemetry and disables controls',
      (tester) async {
        final english = language == AppLanguage.en;
        final harness = _Harness(language: language);
        harness.connectRobot = () async => const RobotHello(
          hostname: 'fixture-bridge40',
          version: 'fixture',
          setupHotspot: false,
          protocol: RobotProtocol.api40Bridge,
        );
        await harness.open(tester, const Size(640, 320));
        await harness.connect(tester);
        final sticks = find.byType(TouchStick);
        expect(
          tester.widgetList<TouchStick>(sticks).every((stick) => stick.enabled),
          isTrue,
        );
        final (left, _) = await harness.pads(tester);
        final finger = await tester.startGesture(left);
        await finger.moveBy(const Offset(0, -25));
        await tester.pump();
        expect(harness.frames.any((frame) => !frame.isNeutral), isTrue);

        harness.receive(_readyStatus(controlFault: true));
        await tester.pumpAndSettle();
        expect(
          find.text(AppStrings(language).controlFaultLabel),
          findsOneWidget,
        );
        final reason = find.text(
          english
              ? 'Device control link fault. Neutral input is unconfirmed. Recover control on the device.'
              : '设备控制通道故障，回中未确认。需要在设备端安全恢复控制。',
        );
        await tester.ensureVisible(reason);
        await tester.pumpAndSettle();
        expect(reason.hitTestable(), findsOneWidget);
        expect(find.text(english ? 'Robot online' : '机器人在线'), findsOneWidget);
        expect(
          tester
              .widgetList<TouchStick>(sticks)
              .every((stick) => !stick.enabled),
          isTrue,
        );
        final frameCount = harness.frames.length;
        await finger.moveBy(const Offset(0, -20));
        await tester.pump(const Duration(milliseconds: 500));
        await finger.up();
        expect(harness.frames.length, frameCount);
        expect(tester.takeException(), isNull);
      },
    );
    testWidgets(
      '${language.name} native API 40 is readable and sends no input',
      (tester) async {
        final english = language == AppLanguage.en;
        final harness = _Harness(language: language);
        harness.connectRobot = () async => const RobotHello(
          hostname: 'fixture-api40',
          version: 'fixture',
          setupHotspot: false,
          protocol: RobotProtocol.api40,
        );
        harness.status = const RobotStatus(online: true, fallen: false);
        harness.capabilities = const RobotCapabilities();
        await harness.open(tester, const Size(640, 320));
        await harness.connect(tester);
        final statusLabel = english ? 'Robot online' : '机器人在线';
        expect(find.textContaining('API 40'), findsNothing);
        expect(find.text(AppStrings(language).controlReadOnly), findsOneWidget);
        final reason = find.text(
          english
              ? 'Built-in camera and telemetry are available. Sticks and actions need the device-side control adapter.'
              : '已连接内置摄像头和遥测。摇杆和动作需要设备端控制适配。',
        );
        await tester.ensureVisible(reason);
        await tester.pumpAndSettle();
        expect(reason.hitTestable(), findsOneWidget);
        expect(
          tester
              .widgetList<TouchStick>(find.byType(TouchStick))
              .map((stick) => stick.enabled),
          [false, false],
        );
        final stand = find.widgetWithText(
          FilledButton,
          english ? 'Stand' : '站立',
        );
        expect(tester.widget<FilledButton>(stand).onPressed, isNull);
        await _press(tester, english ? 'Open video' : '打开视频');
        expect(tester.takeException(), isNull, reason: 'compact video failure');
        expect(find.text(statusLabel), findsOneWidget);
        await _press(tester, english ? 'Retry video' : '重试视频');
        expect(tester.takeException(), isNull, reason: 'compact video retry');
        expect(find.byKey(const Key('simulated-video')), findsOneWidget);

        final (left, _) = await harness.pads(tester);
        final finger = await tester.startGesture(left);
        await finger.moveBy(const Offset(0, -25));
        await finger.up();
        await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(harness.frames, isEmpty);
        expect(harness.commands, isEmpty);
        expect(harness.released, 0);
        expect(tester.takeException(), isNull);
      },
    );
  }
  final captureDir = Platform.environment['SHARKDUCK_SCREENSHOTS'];
  for (final language in AppLanguage.values) {
    for (final (name, size, scale) in [
      ('phone', const Size(390, 844), 1.0),
      ('narrow', const Size(320, 640), 1.0),
      ('large', const Size(360, 740), 1.3),
      ('landscape', const Size(920, 560), 1.0),
      ('compact', const Size(640, 320), 1.0),
    ]) {
      testWidgets('balanced actions ${language.name} $name', (tester) async {
        if (captureDir != null) await _loadPreviewFonts(tester);
        final dispatcher = tester.binding.platformDispatcher;
        dispatcher.textScaleFactorTestValue = scale;
        addTearDown(dispatcher.clearTextScaleFactorTestValue);
        final app = _Harness(language: language)
          ..languageStore = _LanguageStore(
            language == AppLanguage.en
                ? LanguagePreference.en
                : LanguagePreference.zh,
          );
        await app.open(tester, size);
        final strings = AppStrings(language);
        final prefix = '${language.name}-$name';
        expect(find.byKey(const Key('open-settings')), findsOneWidget);
        if (captureDir != null) {
          await _capture(tester, captureDir, '$prefix.png');
        }
        await app.connect(tester);
        if (captureDir != null) {
          await _capture(tester, captureDir, '$prefix-connected.png');
        }
        Rect button(String label) => tester.getRect(
          find.ancestor(
            of: find.text(label),
            matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
          ),
        );
        final actions = [
          strings.powerOnPrep,
          strings.stand,
          strings.releaseTorque,
          strings.sit,
        ].map(button).toList();
        for (final rect in actions) {
          expect(rect.shortestSide, greaterThanOrEqualTo(48));
        }
        expect(actions[0].top, actions[1].top);
        expect(actions[2].top, actions[3].top);
        if (actions[0].top != actions[2].top) {
          expect(actions[0].left, actions[2].left);
          expect(actions[1].left, actions[3].left);
          expect(actions[2].top - actions[0].bottom, greaterThanOrEqualTo(8));
        }
        if (name == 'narrow' && language == AppLanguage.en) {
          expect(actions[2].top, greaterThan(actions[0].top));
        }
        expect(button(strings.walk).width, button(strings.head).width);
        final short = button(strings.shortQuack);
        final hold = tester.getRect(find.byType(HoldSound));
        expect(short.width, hold.width);
        expect(short.top, hold.top);
        expect(short.height, hold.height);
        await app.pads(tester);
        expect(find.byType(TouchStick).hitTestable(), findsNWidgets(2));
        expect(find.text(strings.stopInput).hitTestable(), findsOneWidget);
        if (captureDir != null) {
          await _capture(tester, captureDir, '$prefix-pads.png');
        }
        await tester.ensureVisible(find.byType(HoldSound));
        await tester.pumpAndSettle();
        expect(find.byType(HoldSound).hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }
  if (captureDir != null) {
    testWidgets('capture rendered Flutter dashboard preview', (tester) async {
      await _loadPreviewFonts(tester);
      final phone = _Harness();
      await phone.open(tester, const Size(390, 844));
      await _capture(tester, captureDir, 'flutter-preview-phone.png');
      await phone.connect(tester);
      await _capture(tester, captureDir, 'flutter-preview-phone-connected.png');
      await tester.pumpWidget(const SizedBox.shrink());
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
      await _showManual(tester);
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
      find.byKey(const Key('search-nearby')).hitTestable(),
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
      await _tapControl(tester, 'start-control');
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
    final rotate = find.byTooltip('旋转视频 90°');
    await tester.ensureVisible(rotate);
    await tester.pumpAndSettle();
    await tester.tap(rotate.hitTestable());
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

Future<void> _loadPreviewFonts(WidgetTester tester) async {
  if (Platform.isWindows && File(r'C:\Windows\Fonts\msyh.ttc').existsSync()) {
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
  BleProvisioner? bleProvisioner;
  RecentDeviceStore? recentStore;
  LanguagePreferenceStore? languageStore;
  final connectedEndpoints = <RobotEndpoint>[];
  Future<RobotHello> Function()? connectRobot;
  int arms = 0;
  final statusReads = <RobotEndpoint>[];
  Future<RobotStatus> Function()? readRobotStatus;
  Future<RobotCapabilities> Function()? readRobotCapabilities;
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
  Future<ControlReply>? delayedRelease;
  ControlReply releaseReply = const ControlReply(
    accepted: true,
    ownsInput: false,
    inputActive: false,
  );
  int released = 0, connections = 0, closes = 0;

  void receive(RobotStatus value) {
    status = value;
    samples.add(value);
  }

  Future<void> open(
    WidgetTester tester,
    Size size, {
    bool settle = true,
  }) async {
    addTearDown(samples.close);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      RepaintBoundary(
        key: const Key('preview-boundary'),
        child: SharkDuckApp(
          language: languageStore == null ? language : null,
          languagePreferenceStore:
              languageStore ?? const AndroidLanguagePreferenceStore(),
          apiFactory: (endpoint) => _TestRobot(endpoint, this),
          discovery: discovery,
          bleProvisioner: bleProvisioner,
          recentDeviceStore: recentStore,
          videoFactory: () => video,
        ),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump();
    }
  }

  Future<void> connect(WidgetTester tester) async {
    await _showManual(tester);
    await tester.enterText(
      find.byKey(const Key('robot-address')),
      '192.168.1.50',
    );
    await tester.pump();
    final address = find.byKey(const Key('robot-address'));
    final english =
        Localizations.localeOf(tester.element(address)).languageCode == 'en';
    await _tapControl(tester, 'manual-connect');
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
  double? volts = 7.2,
  bool physicalGamepad = false,
  bool controlFault = false,
  bool controlled = false,
  bool online = true,
  bool jointStatusFresh = true,
  bool sitting = false,
}) => RobotStatus(
  online: online,
  mode: 'motion',
  phase: 'control',
  batteryVolts: volts,
  servoOnline: 15,
  servoTotal: 15,
  servoSampleFresh: true,
  sampleAgeMs: 0,
  imuReady: true,
  physicalGamepad: physicalGamepad,
  controlFault: controlFault,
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
    harness.connectedEndpoints.add(endpoint);
    final connect = harness.connectRobot;
    if (connect != null) return connect();
    return _testHello;
  }

  @override
  Future<RobotStatus> readStatus() async {
    harness.statusReads.add(endpoint);
    final read = harness.readRobotStatus;
    return read == null ? harness.status : await read();
  }

  @override
  Stream<RobotStatus> watchStatus() => harness.samples.stream;

  @override
  Future<RobotCapabilities> readCapabilities() async {
    final read = harness.readRobotCapabilities;
    return read == null ? harness.capabilities : await read();
  }

  @override
  Future<List<String>> readSkills() async => harness.skills;

  @override
  Future<ControlReply> arm(
    String client,
    int seq, {
    InputCancellation? cancellation,
  }) async {
    harness.arms++;
    return ControlReply(accepted: true, permit: 'test-arm-$seq');
  }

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
    return await harness.delayedRelease ?? harness.releaseReply;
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
  void close() => harness.closes++;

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
  String? get captureTrackId => 'fixture-track';
  @override
  String? get capturePeerId => 'fixture-peer';
  void dropStream() {
    phase = VideoPhase.failed;
    notifyListeners();
  }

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
      '${language.name} hotspot help separates app connection from first Wi-Fi setup on a small screen',
      (tester) async {
        final dispatcher = tester.binding.platformDispatcher;
        dispatcher.textScaleFactorTestValue = 1.25;
        addTearDown(dispatcher.clearTextScaleFactorTestValue);
        final harness = _Harness(language: language);
        const size = Size(360, 640);
        await harness.open(tester, size);

        final help = find.textContaining('http://10.42.0.1:8088');
        final toggle = label('网络连接帮助', 'Network connection help');
        expect(help, findsNothing);
        await _showManual(tester);
        expect(find.byKey(const Key('robot-address')), findsOneWidget);
        expect(
          find.text(
            label(
              '手动连接时，手机和鸭鸭需在同一网络。',
              'Use the same network on both devices.',
            ),
          ),
          findsOneWidget,
        );
        await _press(tester, toggle);
        expect(help, findsOneWidget);
        final copy = tester.widget<Text>(help).data!;
        final hotspot = label(
          '如果鸭鸭开着自己的热点，先让手机连上。',
          'If the duck’s own hotspot is on, join it.',
        );
        final service = label(
          '已安装 V340 手机中控时',
          'With the V340 mobile service installed',
        );
        final application = label(
          '可在 App 手输默认 IP 10.42.0.1。',
          'enter the default IP 10.42.0.1 in the app.',
        );
        final browser = label(
          '首次设置 Wi-Fi 时，请在浏览器打开 http://10.42.0.1:8088。',
          'For first-time Wi-Fi setup, open http://10.42.0.1:8088 in a browser.',
        );
        final clauses = [
          hotspot,
          service,
          application,
          browser,
        ].map(copy.indexOf).toList();
        expect(clauses.first, greaterThanOrEqualTo(0));
        expect(clauses[1], greaterThan(clauses[0]));
        expect(clauses[2], greaterThan(clauses[1]));
        expect(clauses[3], greaterThan(clauses[2]));
        expect(tester.widget<Text>(help).maxLines, isNull);
        await tester.ensureVisible(help);
        await tester.pumpAndSettle();
        final viewport = Offset.zero & size;
        final bounds = tester.getRect(help);
        expect(viewport.contains(bounds.topLeft), isTrue);
        expect(
          viewport.contains(bounds.bottomRight - const Offset(1, 1)),
          isTrue,
        );
        expect(harness.connections, 0);
        await _press(tester, toggle);
        expect(help, findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '${language.name} first launch finds devices and ignores a canceled scan result',
      (tester) async {
        final store = _RecentStore();
        final firstScan = Completer<List<RobotEndpoint>>();
        final secondScan = Completer<List<RobotEndpoint>>();
        final discovery = _ScriptedDiscovery()..pending = firstScan.future;
        final harness = _Harness(language: language)
          ..recentStore = store
          ..discovery = discovery;
        await harness.open(tester, const Size(390, 740));

        final search = find.byKey(const Key('search-nearby'));
        expect(tester.widget(search), isA<FilledButton>());
        expect(find.byKey(const Key('recent-device-connect')), findsNothing);
        expect(find.byKey(const Key('robot-address')), findsNothing);
        expect(find.text(label('添加鸭鸭', 'Add a duck')), findsOneWidget);
        expect(find.byKey(const Key('advanced-settings')), findsOneWidget);
        expect(harness.connections, 0);

        await _tapControl(tester, 'search-nearby', settle: false);
        await _press(tester, label('取消搜索', 'Cancel search'));
        discovery.pending = secondScan.future;
        await _tapControl(tester, 'search-nearby', settle: false);

        final canceled = RobotEndpoint.parse('192.168.1.80');
        final selected = RobotEndpoint.parse('192.168.1.61');
        firstScan.complete([canceled]);
        await tester.pump();
        expect(find.byKey(ValueKey('nearby-device-$canceled')), findsNothing);
        expect(harness.connections, 0);

        secondScan.complete([selected]);
        await tester.pumpAndSettle();
        expect(find.byKey(ValueKey('nearby-device-$selected')), findsOneWidget);
        expect(store.saves, isEmpty);
        await _tapControl(tester, 'nearby-device-$selected');
        expect(harness.connectedEndpoints, [selected]);
        expect(store.saves.single.endpoint, selected);
        expect(store.saves.single.nickname, 'fixture-duck');
        _expectLanguage(tester, english);
      },
    );

    testWidgets(
      '${language.name} late BLE permission denial leaves the current scan active',
      (tester) async {
        final earlier = Completer<List<RobotEndpoint>>();
        final later = Completer<List<RobotEndpoint>>();
        final discovery = _ScriptedDiscovery()..pending = earlier.future;
        final harness = _Harness(language: language)..discovery = discovery;
        await harness.open(tester, const Size(390, 740));

        await _tapControl(tester, 'search-nearby', settle: false);
        await _press(tester, label('取消搜索', 'Cancel search'));
        discovery.pending = later.future;
        await _tapControl(tester, 'search-nearby', settle: false);
        earlier.completeError(PlatformException(code: 'permission'));
        await tester.pump();
        expect(find.text(label('取消搜索', 'Cancel search')), findsOneWidget);
        expect(
          find.text(AppStrings(language).bluetoothPermissionDenied),
          findsNothing,
        );

        final endpoint = RobotEndpoint.parse('192.168.137.207');
        later.complete([endpoint]);
        await tester.pumpAndSettle();
        expect(find.byKey(ValueKey('nearby-device-$endpoint')), findsOneWidget);
        await _showManual(tester);
        await _press(tester, AppStrings(language).networkSetupTitle);
        expect(
          find.text(AppStrings(language).manualAddressHelp),
          findsOneWidget,
        );
        expect(harness.connections, 0);
        expect(discovery.cancels, 1);
        _expectLanguage(tester, english);
      },
    );

    testWidgets(
      '${language.name} remembers the verified device across cold launches and can remove it',
      (tester) async {
        final store = _RecentStore();
        final first = _Harness(language: language)..recentStore = store;
        await first.open(tester, const Size(390, 740));
        await first.connect(tester);
        expect(store.loads, 1);
        expect(store.value?.endpoint, RobotEndpoint.parse('192.168.1.50'));
        expect(store.value?.nickname, 'fixture-duck');

        await tester.pumpWidget(const SizedBox.shrink());
        final second = _Harness(language: language)..recentStore = store;
        await second.open(tester, const Size(390, 740));
        expect(store.loads, 2);
        expect(second.connections, 0);
        expect(find.text('fixture-duck'), findsWidgets);
        await _tapControl(tester, 'recent-device-connect');
        expect(second.connectedEndpoints, [
          RobotEndpoint.parse('192.168.1.50'),
        ]);
        await _press(tester, label('断开', 'Disconnect'));
        await _tapControl(tester, 'recent-device-remove');
        expect(store.clears, 1);
        expect(store.value, isNull);
        expect(find.byKey(const Key('recent-device-connect')), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        final third = _Harness(language: language)..recentStore = store;
        await third.open(tester, const Size(390, 740));
        expect(store.loads, 3);
        expect(find.byKey(const Key('recent-device-connect')), findsNothing);
        expect(third.connections, 0);
      },
    );

    testWidgets(
      '${language.name} failed endpoint verification keeps the previous device until retry succeeds',
      (tester) async {
        final previous = RecentDevice(
          endpoint: RobotEndpoint.parse('192.168.1.70'),
          nickname: 'Last Duck',
        );
        final store = _RecentStore(previous);
        final harness = _Harness(language: language)..recentStore = store;
        final invalid = Completer<RobotStatus>();
        harness.readRobotStatus = () async =>
            harness.connections == 1 ? invalid.future : _readyStatus();
        await harness.open(tester, const Size(390, 740));
        await _showManual(tester);
        await tester.enterText(
          find.byKey(const Key('robot-address')),
          '192.168.1.50',
        );
        await tester.pump();
        await _tapControl(tester, 'manual-connect', settle: false);
        expect(store.value, same(previous));
        expect(store.saves, isEmpty);
        invalid.completeError(
          const RobotException(RobotFailure.invalidResponse),
        );
        await tester.pump();
        expect(
          find.text(AppStrings(language).connectionNextStep),
          findsOneWidget,
        );
        expect(store.value, same(previous));
        expect(store.saves, isEmpty);
        await _tapControl(tester, 'retry-connection');
        expect(
          harness.connectedEndpoints,
          List.filled(2, RobotEndpoint.parse('192.168.1.50')),
        );
        expect(
          store.saves.single.endpoint,
          RobotEndpoint.parse('192.168.1.50'),
        );
        expect(store.saves.single.nickname, 'fixture-duck');
      },
    );

    testWidgets(
      '${language.name} an offline Zero is remembered only after its robot comes online',
      (tester) async {
        final previous = RecentDevice(
          endpoint: RobotEndpoint.parse('192.168.1.70'),
          nickname: 'Last Duck',
        );
        final store = _RecentStore(previous);
        final harness = _Harness(language: language)
          ..recentStore = store
          ..status = _readyStatus(online: false);
        await harness.open(tester, const Size(390, 740));
        await _showManual(tester);
        await tester.enterText(
          find.byKey(const Key('robot-address')),
          '192.168.1.50',
        );
        await tester.pump();
        await _tapControl(tester, 'manual-connect');
        expect(find.text(AppStrings(language).zeroConnected), findsOneWidget);
        expect(store.value, same(previous));
        expect(store.saves, isEmpty);

        harness.receive(_readyStatus());
        await tester.pumpAndSettle();
        expect(find.text(label('机器人在线', 'Robot online')), findsOneWidget);
        expect(harness.connections, 1);
        expect(
          store.saves.single.endpoint,
          RobotEndpoint.parse('192.168.1.50'),
        );
      },
    );

    testWidgets(
      '${language.name} a recent-device storage failure does not gate connecting or control',
      (tester) async {
        final store = _RecentStore()
          ..failLoad = true
          ..failSave = true;
        final harness = _Harness(language: language)..recentStore = store;
        await harness.open(tester, const Size(390, 740));
        expect(store.loads, 1);
        await harness.connect(tester);
        expect(store.saves, hasLength(1));
        expect(store.value, isNull);
        expect(
          find.text(label('回中', 'Stop input')).hitTestable(),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '${language.name} only a missing capability response presents adapter install guidance',
      (tester) async {
        final harness = _Harness(language: language);
        final pending = Completer<RobotCapabilities>();
        int attempted = 0;
        harness.readRobotCapabilities = () async {
          return attempted++ == 0 ? pending.future : const RobotCapabilities();
        };
        await harness.open(tester, const Size(390, 740));
        await harness.connect(tester);
        final strings = AppStrings(language);
        final unsupported = find.text(strings.stockReadOnly);
        expect(find.text(strings.checkingCapabilities), findsOneWidget);
        final retry = find.byKey(const Key('retry-capabilities'));
        expect(unsupported, findsNothing);
        expect(retry, findsNothing);
        _expectLanguage(tester, english);

        pending.completeError(const RobotException(RobotFailure.unavailable));
        await tester.pumpAndSettle();
        expect(find.text(strings.capabilitiesUnavailable), findsOneWidget);
        expect(unsupported, findsNothing);
        expect(retry, findsOneWidget);
        _expectLanguage(tester, english);
        await _tapControl(tester, 'retry-capabilities');
        expect(harness.connections, 1);
        expect(unsupported, findsOneWidget);
        expect(retry, findsNothing);
        _expectLanguage(tester, english);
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
        await _showManual(tester);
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
        await _tapControl(tester, 'search-nearby', settle: false);
        expect(find.text(label('取消搜索', 'Cancel search')), findsOneWidget);
        _expectLanguage(tester, english);
        await _press(tester, label('取消搜索', 'Cancel search'));
        pendingScan.complete([RobotEndpoint.parse('192.168.1.61')]);
        await tester.pumpAndSettle();
        expect(find.text('192.168.1.61'), findsNothing);
        expect(discovery.cancels, 1);
        discovery.pending = null;
        final strings = AppStrings(language);
        final errors = [
          (
            'permission',
            '附近设备权限未授予。',
            'Bluetooth permission was denied.',
            strings.bluetoothPermissionNextStep,
          ),
          (
            'disabled',
            '蓝牙尚未开启。',
            'Bluetooth is off.',
            strings.bluetoothNextStep,
          ),
          (
            'unexpected',
            '暂时无法搜索。',
            'Could not search nearby devices.',
            strings.bluetoothSearchNextStep,
          ),
        ];
        for (final (code, zh, en, nextStep) in errors) {
          discovery.error = PlatformException(code: code);
          await _tapControl(tester, 'search-nearby');
          expect(find.text(label(zh, en)), findsOneWidget);
          expect(find.text(nextStep), findsOneWidget);
          _expectLanguage(tester, english);
        }
        discovery.error = null;
        await _tapControl(tester, 'search-nearby');
        expect(
          find.text(label('附近暂无设备。', 'No nearby devices found.')),
          findsOneWidget,
        );
        expect(find.text(strings.noNearbyNextStep), findsOneWidget);
        expect(tester.takeException(), isNull);
        _expectLanguage(tester, english);
      },
    );

    testWidgets(
      '${language.name} cancel, reconnect and background reset input',
      (tester) async {
        final first = Completer<RobotHello>();
        final resumed = Completer<RobotHello>();
        final store = _RecentStore();
        final harness = _Harness(language: language)..recentStore = store;
        harness.connectRobot = () async => switch (harness.connections) {
          1 => first.future,
          2 => throw const RobotException(RobotFailure.unauthorized),
          4 => resumed.future,
          _ => _testHello,
        };
        await harness.open(tester, const Size(640, 320));
        await _showManual(tester);
        await tester.enterText(
          find.byKey(const Key('robot-address')),
          '192.168.1.50',
        );
        await tester.pump();
        await _tapControl(tester, 'manual-connect', settle: false);
        expect(find.text(label('正在连接', 'Connecting')), findsOneWidget);
        _expectLanguage(tester, english);
        await _press(tester, label('取消', 'Cancel'));
        expect(store.saves, isEmpty);
        expect(
          find.text(label('连接鸭鸭', 'Connect to SharkDuck')),
          findsOneWidget,
        );
        expect(harness.connections, 1);

        await _showManual(tester);
        await _tapControl(tester, 'manual-connect', settle: false);
        expect(
          find.text(label('机器人会话已过期', 'Robot session expired')),
          findsOneWidget,
        );
        _expectLanguage(tester, english);
        await tester.pump(const Duration(milliseconds: 700));
        await tester.pumpAndSettle();
        expect(find.text(label('机器人在线', 'Robot online')), findsOneWidget);
        first.complete(
          const RobotHello(
            hostname: 'Stale duck',
            version: '1.0.340',
            setupHotspot: false,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Stale duck'), findsNothing);
        expect(store.saves.single.nickname, 'fixture-duck');

        expect(harness.arms, 0);
        await _tapControl(tester, 'start-control');
        expect(harness.arms, 0);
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
        expect(find.text(AppStrings(language).releasePending), findsOneWidget);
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

void _testBluetoothProvisioning() {
  for (final language in AppLanguage.values) {
    testWidgets(
      '${language.name} configures an explicitly selected anonymous duck and verifies LAN before remembering',
      (tester) async {
        final captureDir = Platform.environment['SHARKDUCK_PROVISIONING_SHOTS'];
        if (captureDir != null) await _loadPreviewFonts(tester);
        final ble = _ProvisioningFixture();
        final recent = _RecentStore();
        final harness = _Harness(language: language)
          ..discovery = const _ProvisionableDiscovery()
          ..bleProvisioner = ble
          ..recentStore = recent
          ..connectRobot = _provisioningHello;
        final firstStatus = Completer<RobotStatus>();
        harness.readRobotStatus = () => firstStatus.future;
        await harness.open(tester, const Size(360, 640));
        await _tapControl(tester, 'search-nearby');
        expect(find.byKey(const Key('ble-device-fixture-a')), findsOneWidget);
        expect(find.byKey(const Key('ble-device-fixture-b')), findsOneWidget);
        expect(ble.opens, isEmpty);
        await _tapControl(tester, 'ble-device-fixture-b');
        expect(ble.opens, ['fixture-b']);
        expect(ble.session.pins, isEmpty);
        if (captureDir != null) {
          await _capture(
            tester,
            captureDir,
            'provisioning-${language.name}-consent.png',
          );
        }
        await tester.enterText(find.byKey(const Key('ble-pin')), '034679');
        await tester.pump();
        expect(ble.session.pins, isEmpty);
        final authorize = find.byKey(const Key('ble-authenticate'));
        expect(tester.widget<FilledButton>(authorize).onPressed, isNull);
        expect(
          find.textContaining(
            language == AppLanguage.zh ? '明文传输' : 'clear text',
          ),
          findsOneWidget,
        );
        expect(find.byKey(const Key('ble-cleartext-consent')), findsOneWidget);
        expect(find.byKey(const Key('ble-wifi-password')), findsNothing);
        await _tapControl(tester, 'ble-cleartext-consent');
        await _tapControl(tester, 'ble-authenticate');
        expect(ble.session.pins, ['034679']);
        expect(harness.connections, 0);

        await _tapControl(tester, 'ble-wifi-scan');
        expect(ble.session.scans, 1);
        final ssid = find.byKey(const Key('ble-wifi-ssid'));
        final password = find.byKey(const Key('ble-wifi-password'));
        await tester.ensureVisible(ssid);
        await tester.enterText(ssid, 'Fixture private');
        await tester.pump();
        await tester.ensureVisible(password);
        await tester.enterText(password, 'Fixture-only-4811');
        tester.view.viewInsets = const FakeViewPadding(bottom: 230);
        addTearDown(tester.view.resetViewInsets);
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(password).obscureText, isTrue);
        final join = find.byKey(const Key('ble-wifi-join'));
        final provisioningScroll = find
            .descendant(
              of: find.byType(ListView).last,
              matching: find.byType(Scrollable),
            )
            .first;
        await tester.scrollUntilVisible(
          join,
          90,
          scrollable: provisioningScroll,
        );
        await tester.pumpAndSettle();
        expect(join.hitTestable(), findsOneWidget);
        if (captureDir != null) {
          await _capture(
            tester,
            captureDir,
            'provisioning-${language.name}-small-screen.png',
          );
        }
        await _tapControl(tester, 'ble-wifi-join', settle: false);
        await tester.pump(const Duration(milliseconds: 400));
        expect(ble.session.joins, [('Fixture private', 'Fixture-only-4811')]);
        expect(recent.saves, isEmpty);
        expect(harness.frames, isEmpty);
        tester.view.resetViewInsets();
        await tester.pump();
        firstStatus.complete(_readyStatus());
        await tester.pumpAndSettle();
        expect(harness.connectedEndpoints, [_provisioningEndpoint]);
        expect(recent.saves.map((entry) => entry.endpoint), [
          _provisioningEndpoint,
        ]);
        expect(find.byKey(const Key('ble-pin')), findsNothing);
        expect(find.byKey(const Key('ble-wifi-password')), findsNothing);
        expect(ble.session.closed, isTrue);
      },
    );
  }

  testWidgets(
    'a same-name same-serial V340 LAN endpoint cannot replace a BLE-selected API 40 robot',
    (tester) async {
      final ble = _ProvisioningFixture()
        ..session.status = BleWifiStatus(
          state: 'connected',
          ssid: 'Fixture private',
          endpoint: _provisioningEndpoint,
        );
      final recent = _RecentStore();
      var statusReads = 0;
      final harness = _Harness(language: AppLanguage.en)
        ..discovery = const _ProvisionableDiscovery()
        ..bleProvisioner = ble
        ..recentStore = recent;
      harness.connectRobot = () async => const RobotHello(
        hostname: 'fixture-duck',
        serial: 'fixture-serial',
        version: '1.0.340',
        setupHotspot: false,
        protocol: RobotProtocol.mobileV340,
      );
      harness.readRobotStatus = () async {
        statusReads++;
        return _readyStatus();
      };
      await harness.open(tester, const Size(400, 740));
      await _tapControl(tester, 'search-nearby');
      await _tapControl(tester, 'ble-device-fixture-a');
      await _factoryPin(tester);
      await _tapControl(tester, 'ble-connect-current');
      expect(harness.connectedEndpoints, [_provisioningEndpoint]);
      expect(statusReads, 0);
      expect(recent.saves, isEmpty);
      expect(find.text('Robot online'), findsNothing);
      expect(harness.frames, isEmpty);
    },
  );

  testWidgets('an unverified saved Wi-Fi profile still requires its password', (
    tester,
  ) async {
    final ble = _ProvisioningFixture();
    final harness = _Harness(language: AppLanguage.en)
      ..discovery = const _ProvisionableDiscovery()
      ..bleProvisioner = ble;
    await harness.open(tester, const Size(430, 800));
    await _tapControl(tester, 'search-nearby');
    await _tapControl(tester, 'ble-device-fixture-a');
    await _factoryPin(tester);
    await _tapControl(tester, 'ble-wifi-scan');
    await _press(tester, 'Fixture saved');
    final join = find.byKey(const Key('ble-wifi-join'));
    expect(tester.widget<FilledButton>(join).onPressed, isNull);
    final password = find.byKey(const Key('ble-wifi-password'));
    await tester.ensureVisible(password);
    await tester.enterText(password, 'Fixture-only-6611');
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(join).onPressed, isNotNull);
    expect(ble.session.joins, isEmpty);
    expect(harness.connections, 0);
  });

  testWidgets(
    'an explicit Wi-Fi timeout can retry on the same GATT link with a newly entered password',
    (tester) async {
      final ble = _ProvisioningFixture();
      final typedTimeout = BleProvisioningFailure.values.firstWhere(
        (kind) => kind.name == 'joinTimedOut',
        orElse: () => BleProvisioningFailure.timedOut,
      );
      ble.session.joinFailure = BleProvisioningException(typedTimeout);
      final harness = _Harness(language: AppLanguage.en)
        ..discovery = const _ProvisionableDiscovery()
        ..bleProvisioner = ble
        ..connectRobot = _provisioningHello;
      await harness.open(tester, const Size(430, 800));
      await _tapControl(tester, 'search-nearby');
      await _tapControl(tester, 'ble-device-fixture-a');
      await _factoryPin(tester);
      final ssid = find.byKey(const Key('ble-wifi-ssid'));
      final password = find.byKey(const Key('ble-wifi-password'));
      await tester.ensureVisible(ssid);
      await tester.enterText(ssid, 'Fixture private');
      await tester.ensureVisible(password);
      await tester.enterText(password, 'Fixture-only-7130');
      await tester.pumpAndSettle();
      await _tapControl(tester, 'ble-wifi-join');
      expect(ble.session.joins, [('Fixture private', 'Fixture-only-7130')]);
      expect(ble.session.closed, isFalse);
      expect(find.byKey(const Key('ble-check-wifi')), findsNothing);
      expect(tester.widget<TextField>(password).controller!.text, isEmpty);
      expect(harness.connections, 0);

      ble.session.joinFailure = null;
      await tester.enterText(password, 'Fixture-only-8742');
      await tester.pumpAndSettle();
      // The timeout guidance can push Join beyond the ListView's build cache.
      await tester.dragUntilVisible(
        find.byKey(const Key('ble-wifi-join')),
        find.byType(ListView),
        const Offset(0, -100),
        maxIteration: 10,
      );
      await _tapControl(tester, 'ble-wifi-join');
      expect(ble.session.joins, [
        ('Fixture private', 'Fixture-only-7130'),
        ('Fixture private', 'Fixture-only-8742'),
      ]);
      expect(ble.opens, ['fixture-a']);
      expect(harness.connectedEndpoints, [_provisioningEndpoint]);
    },
  );

  testWidgets(
    'an unknown join stays in verification until the user abandons it',
    (tester) async {
      final ble = _ProvisioningFixture();
      ble.session.joinFailure = const BleProvisioningException(
        BleProvisioningFailure.noAddress,
      );
      final harness = _Harness(language: AppLanguage.en)
        ..discovery = const _ProvisionableDiscovery()
        ..bleProvisioner = ble;
      await harness.open(tester, const Size(430, 800));
      await _tapControl(tester, 'search-nearby');
      await _tapControl(tester, 'ble-device-fixture-a');
      await _factoryPin(tester);
      final ssid = find.byKey(const Key('ble-wifi-ssid'));
      await tester.ensureVisible(ssid);
      await tester.enterText(ssid, 'Fixture open');
      await tester.pumpAndSettle();
      await _tapControl(tester, 'ble-wifi-join');
      expect(ble.session.joins, [('Fixture open', null)]);
      expect(find.byKey(const Key('ble-wifi-join')), findsNothing);
      await _tapControl(tester, 'ble-check-wifi');
      expect(ble.session.joins, [('Fixture open', null)]);
      expect(harness.connections, 0);

      await _tapControl(tester, 'ble-abandon-join');
      expect(find.byKey(const Key('ble-wifi-join')), findsOneWidget);
      expect(ble.session.joins, [('Fixture open', null)]);
    },
  );

  testWidgets(
    'stock BLE credential consent is required even when prior bonding is indicated',
    (tester) async {
      final ble = _ProvisioningFixture()..session.bonded = true;
      final harness = _Harness(language: AppLanguage.en)
        ..discovery = const _ProvisionableDiscovery()
        ..bleProvisioner = ble;
      await harness.open(tester, const Size(430, 800));
      await _tapControl(tester, 'search-nearby');
      await _tapControl(tester, 'ble-device-fixture-a');
      await _tapControl(tester, 'ble-factory-pin');
      final authenticate = find.byKey(const Key('ble-authenticate'));
      expect(tester.widget<FilledButton>(authenticate).onPressed, isNull);
      expect(find.textContaining('clear text'), findsOneWidget);
      expect(ble.session.pins, isEmpty);
    },
  );

  testWidgets(
    'wrong LAN identity cannot become the connected or recent device',
    (tester) async {
      final ble = _ProvisioningFixture()
        ..session.status = BleWifiStatus(
          state: 'connected',
          ssid: 'Fixture private',
          endpoint: _provisioningEndpoint,
        );
      final recent = _RecentStore();
      var statusReads = 0;
      final harness = _Harness(language: AppLanguage.en)
        ..discovery = const _ProvisionableDiscovery()
        ..bleProvisioner = ble
        ..recentStore = recent;
      harness.connectRobot = () async => const RobotHello(
        hostname: 'fixture-duck',
        serial: 'different-lan-serial',
        protocol: RobotProtocol.api40,
        version: '40',
        setupHotspot: false,
      );
      harness.readRobotStatus = () async {
        statusReads++;
        return _readyStatus();
      };
      await harness.open(tester, const Size(400, 740));
      await _tapControl(tester, 'search-nearby');
      await _tapControl(tester, 'ble-device-fixture-a');
      await _factoryPin(tester);
      await _tapControl(tester, 'ble-connect-current');
      expect(harness.connectedEndpoints, [_provisioningEndpoint]);
      expect(statusReads, 0);
      expect(recent.saves, isEmpty);
      expect(find.text('Robot online'), findsNothing);
      expect(harness.frames, isEmpty);
    },
  );

  testWidgets(
    'BLE loss after Wi-Fi submission requires explicit same-device verification without PSK resend',
    (tester) async {
      final ble = _ProvisioningFixture();
      ble.session.joinFailure = const BleProvisioningException(
        BleProvisioningFailure.disconnected,
      );
      final rejoined = _ProvisioningSessionFixture()
        ..status = BleWifiStatus(
          state: 'connected',
          ssid: 'Fixture private',
          endpoint: _provisioningEndpoint,
        );
      ble.nextSession = rejoined;
      final harness = _Harness(language: AppLanguage.en)
        ..discovery = const _ProvisionableDiscovery()
        ..bleProvisioner = ble
        ..recentStore = _RecentStore()
        ..connectRobot = _provisioningHello;
      await harness.open(tester, const Size(430, 800));
      await _tapControl(tester, 'search-nearby');
      await _tapControl(tester, 'ble-device-fixture-a');
      await _factoryPin(tester);
      final ssid = find.byKey(const Key('ble-wifi-ssid'));
      final password = find.byKey(const Key('ble-wifi-password'));
      await tester.ensureVisible(ssid);
      await tester.enterText(ssid, 'Fixture private');
      await tester.ensureVisible(password);
      await tester.enterText(password, 'Fixture-only-3199');
      await tester.pumpAndSettle();
      await _tapControl(tester, 'ble-wifi-join');
      expect(find.text('Bluetooth disconnected.'), findsOneWidget);
      expect(ble.session.joins, [('Fixture private', 'Fixture-only-3199')]);
      expect(find.byKey(const Key('ble-wifi-password')), findsNothing);
      expect(harness.connections, 0);
      expect(ble.opens, ['fixture-a']);

      await _tapControl(tester, 'ble-reconnect');
      expect(rejoined.pins, isEmpty);
      expect(harness.connections, 0);
      expect(find.byKey(const Key('ble-wifi-password')), findsNothing);
      await _factoryPin(tester);
      expect(ble.opens, ['fixture-a', 'fixture-a']);
      expect(rejoined.pins, ['000000']);
      expect(rejoined.joins, isEmpty);
      expect(harness.connectedEndpoints, [_provisioningEndpoint]);
      expect(find.text('Robot online'), findsOneWidget);
      expect(harness.frames, isEmpty);
    },
  );

  testWidgets(
    'cancelled GATT join cannot connect when its old result arrives',
    (tester) async {
      final ble = _ProvisioningFixture();
      final late = Completer<BleWifiStatus>();
      ble.session.pendingJoin = late;
      final recent = _RecentStore();
      final harness = _Harness()
        ..discovery = const _ProvisionableDiscovery()
        ..bleProvisioner = ble
        ..recentStore = recent;
      await harness.open(tester, const Size(400, 740));
      await _tapControl(tester, 'search-nearby');
      await _tapControl(tester, 'ble-device-fixture-a');
      await _factoryPin(tester);
      final ssid = find.byKey(const Key('ble-wifi-ssid'));
      await tester.ensureVisible(ssid);
      await tester.enterText(ssid, 'Fixture open');
      await tester.pumpAndSettle();
      await _tapControl(tester, 'ble-wifi-join', settle: false);
      expect(ble.session.joins, [('Fixture open', null)]);
      await _tapControl(tester, 'ble-cancel');
      late.complete(
        BleWifiStatus(
          state: 'connected',
          ssid: 'Fixture open',
          endpoint: _provisioningEndpoint,
        ),
      );
      await tester.pumpAndSettle();
      expect(harness.connections, 0);
      expect(recent.saves, isEmpty);
      expect(ble.session.closed, isTrue);
      expect(find.byKey(const Key('ble-wifi-password')), findsNothing);
    },
  );
}

Future<void> _factoryPin(WidgetTester tester) async {
  await _tapControl(tester, 'ble-cleartext-consent');
  await _tapControl(tester, 'ble-factory-pin');
  await _tapControl(tester, 'ble-authenticate');
}

Future<RobotHello> _provisioningHello() async => const RobotHello(
  hostname: 'fixture-duck',
  serial: 'fixture-serial',
  version: '40',
  setupHotspot: false,
  protocol: RobotProtocol.api40,
);

final _provisioningEndpoint = RobotEndpoint.parse('192.168.71.42');

class _ProvisionableDiscovery implements ProvisionableDeviceDiscovery {
  const _ProvisionableDiscovery();

  @override
  Future<List<RobotEndpoint>> scan() async => const [];

  @override
  Future<List<BleRobotCandidate>> scanRobots() async => const [
    BleRobotCandidate(id: 'fixture-a', name: 'fixture-duck'),
    BleRobotCandidate(id: 'fixture-b'),
  ];

  @override
  Future<void> cancel() async {}
}

class _ProvisioningFixture implements BleProvisioner {
  final opens = <String>[];
  final session = _ProvisioningSessionFixture();
  _ProvisioningSessionFixture? nextSession, _active;

  @override
  Future<BleProvisioningSession> open(BleRobotCandidate candidate) async {
    opens.add(candidate.id);
    final link = opens.length == 1 ? session : nextSession ?? session;
    _active = link;
    return link;
  }

  @override
  Future<void> cancel() async => _active?.close();
}

class _ProvisioningSessionFixture implements BleProvisioningSession {
  final pins = <String>[];
  final joins = <(String, String?)>[];
  int scans = 0;
  bool closed = false;
  bool bonded = false;
  BleWifiStatus status = const BleWifiStatus(state: 'disconnected');
  Completer<BleWifiStatus>? pendingJoin;
  BleProvisioningException? joinFailure;

  @override
  bool get encryptionVerified => bonded;

  @override
  Future<BleRobotIdentity> authenticate(String pin) async {
    pins.add(pin);
    return const BleRobotIdentity(
      name: 'fixture-duck',
      serial: 'fixture-serial',
    );
  }

  @override
  Future<BleWifiStatus> wifiStatus() async {
    wifiReads++;
    return status;
  }

  int wifiReads = 0;

  @override
  Future<List<BleWifiNetwork>> scanNetworks() async {
    scans++;
    return const [
      BleWifiNetwork(
        ssid: 'Fixture open',
        security: 'open',
        signal: 89,
        saved: false,
      ),
      BleWifiNetwork(
        ssid: 'Fixture saved',
        security: 'wpa_psk',
        signal: 82,
        saved: true,
      ),
      BleWifiNetwork(
        ssid: 'Fixture private',
        security: 'wpa_psk',
        signal: 74,
        saved: false,
      ),
    ];
  }

  @override
  Future<BleWifiStatus> joinNetwork(String ssid, String? password) async {
    joins.add((ssid, password));
    if (joinFailure case final failure?) throw failure;
    final pending = pendingJoin;
    return pending == null
        ? BleWifiStatus(
            state: 'connected',
            ssid: ssid,
            endpoint: _provisioningEndpoint,
          )
        : await pending.future;
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

void _testLanguageSettings() {
  testWidgets('first launch follows system locales including the fallback', (
    tester,
  ) async {
    final dispatcher = tester.binding.platformDispatcher;
    addTearDown(dispatcher.clearLocaleTestValue);
    addTearDown(dispatcher.clearLocalesTestValue);
    void setSystemLocale(Locale locale) {
      dispatcher.localeTestValue = locale;
      dispatcher.localesTestValue = [locale];
    }

    setSystemLocale(const Locale('fr', 'FR'));
    final store = _LanguageStore();
    final harness = _Harness()..languageStore = store;
    await harness.open(tester, const Size(390, 740));
    final address = find.byKey(const Key('search-nearby'));
    expect(Localizations.localeOf(tester.element(address)).languageCode, 'en');
    expect(find.text('Connect to SharkDuck'), findsOneWidget);
    expect(store.saves, isEmpty);

    setSystemLocale(
      const Locale.fromSubtags(
        languageCode: 'zh',
        scriptCode: 'Hant',
        countryCode: 'TW',
      ),
    );
    await tester.pumpAndSettle();
    expect(Localizations.localeOf(tester.element(address)).languageCode, 'zh');
    expect(find.text('连接鸭鸭'), findsOneWidget);

    setSystemLocale(const Locale('en', 'GB'));
    await tester.pumpAndSettle();
    expect(Localizations.localeOf(tester.element(address)).languageCode, 'en');
    expect(find.text('Connect to SharkDuck'), findsOneWidget);
    expect(store.saves, isEmpty);
  });

  testWidgets(
    'manual language persists through a new App instance and system selection restores follow',
    (tester) async {
      final dispatcher = tester.binding.platformDispatcher;
      addTearDown(dispatcher.clearLocaleTestValue);
      addTearDown(dispatcher.clearLocalesTestValue);
      dispatcher.localeTestValue = const Locale('en', 'US');
      dispatcher.localesTestValue = const [Locale('en', 'US')];
      final store = _LanguageStore();
      final first = _Harness()..languageStore = store;
      await first.open(tester, const Size(390, 740));
      await _changeLanguage(tester, LanguagePreference.zh);
      expect(find.text('连接鸭鸭'), findsOneWidget);
      expect(store.preference, LanguagePreference.zh);
      expect(store.saves, [LanguagePreference.zh]);

      await tester.pumpWidget(const SizedBox.shrink());
      final next = _Harness()..languageStore = store;
      await next.open(tester, const Size(390, 740));
      expect(find.text('连接鸭鸭'), findsOneWidget);
      await _changeLanguage(tester, LanguagePreference.system);
      expect(find.text('Connect to SharkDuck'), findsOneWidget);
      expect(store.saves, [LanguagePreference.zh, LanguagePreference.system]);

      await tester.pumpWidget(const SizedBox.shrink());
      final reopened = _Harness()..languageStore = store;
      await reopened.open(tester, const Size(390, 740));
      expect(find.text('Connect to SharkDuck'), findsOneWidget);
    },
  );

  testWidgets('a late language load cannot override a newer selection', (
    tester,
  ) async {
    final dispatcher = tester.binding.platformDispatcher;
    addTearDown(dispatcher.clearLocaleTestValue);
    addTearDown(dispatcher.clearLocalesTestValue);
    dispatcher.localeTestValue = const Locale('zh', 'CN');
    dispatcher.localesTestValue = const [Locale('zh', 'CN')];
    final store = _LanguageStore()
      ..loadedLater = Completer<LanguagePreference>();
    final harness = _Harness()..languageStore = store;
    await harness.open(tester, const Size(390, 740));

    await _changeLanguage(tester, LanguagePreference.en);
    expect(find.text('Connect to SharkDuck'), findsOneWidget);
    store.loadedLater!.complete(LanguagePreference.zh);
    await tester.pumpAndSettle();
    expect(find.text('Connect to SharkDuck'), findsOneWidget);
    expect(store.preference, LanguagePreference.en);
    expect(store.saves, [LanguagePreference.en]);
  });

  testWidgets('a late load cannot reinterpret the visible System choice', (
    tester,
  ) async {
    final dispatcher = tester.binding.platformDispatcher;
    addTearDown(dispatcher.clearLocaleTestValue);
    addTearDown(dispatcher.clearLocalesTestValue);
    dispatcher.localeTestValue = const Locale('en', 'US');
    dispatcher.localesTestValue = const [Locale('en', 'US')];
    final store = _LanguageStore()
      ..loadedLater = Completer<LanguagePreference>();
    final harness = _Harness()..languageStore = store;
    await harness.open(tester, const Size(390, 740));
    await _tapControl(tester, 'open-settings');
    expect(
      tester
          .widget<RadioGroup<LanguagePreference>>(
            find.byType(RadioGroup<LanguagePreference>),
          )
          .groupValue,
      LanguagePreference.system,
    );
    store.loadedLater!.complete(LanguagePreference.en);
    await tester.pumpAndSettle();

    await _tapControl(tester, 'language-option-system');
    expect(store.saves, [LanguagePreference.system]);
    expect(store.preference, LanguagePreference.system);
  });

  testWidgets('open settings and safety confirmation follow a system change', (
    tester,
  ) async {
    final dispatcher = tester.binding.platformDispatcher;
    addTearDown(dispatcher.clearLocaleTestValue);
    addTearDown(dispatcher.clearLocalesTestValue);
    void setLocale(Locale locale) {
      dispatcher.localeTestValue = locale;
      dispatcher.localesTestValue = [locale];
    }

    setLocale(const Locale('en', 'US'));
    final harness = _Harness()..languageStore = _LanguageStore();
    await harness.open(tester, const Size(920, 560));
    await _tapControl(tester, 'open-settings');
    final settings = find.byType(AlertDialog);
    expect(
      find.descendant(of: settings, matching: find.text('Settings')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: settings, matching: find.text('Follow system')),
      findsOneWidget,
    );

    setLocale(const Locale('zh', 'CN'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: settings, matching: find.text('设置')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: settings, matching: find.text('应用语言')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: settings, matching: find.text('跟随系统')),
      findsOneWidget,
    );
    await _press(tester, '取消');

    setLocale(const Locale('en', 'US'));
    await tester.pumpAndSettle();
    await harness.connect(tester);
    await _press(tester, 'Release torque');
    final confirmation = find.byType(AlertDialog);
    expect(
      find.descendant(of: confirmation, matching: find.text('Release torque')),
      findsOneWidget,
    );
    expect(find.text('Confirm release'), findsOneWidget);
    expect(
      find.text(
        'Servos may go limp and the robot may fall. Support it before confirming.',
      ),
      findsOneWidget,
    );

    setLocale(const Locale('zh', 'CN'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: confirmation, matching: find.text('卸力')),
      findsOneWidget,
    );
    expect(find.text('确认卸力'), findsOneWidget);
    expect(find.text('舵机释放后鸭鸭可能倒下。扶稳机身，再确认卸力。'), findsOneWidget);
    expect(find.text('Confirm release'), findsNothing);
    await _press(tester, '取消');
    expect(harness.commands, isEmpty);
    expect(harness.connections, 1);
  });

  testWidgets('storage failure leaves the immediate language change usable', (
    tester,
  ) async {
    final store = _LanguageStore(LanguagePreference.zh)..failToSave = true;
    final harness = _Harness()..languageStore = store;
    await harness.open(tester, const Size(390, 740));
    await _changeLanguage(tester, LanguagePreference.en);
    expect(find.text('Connect to SharkDuck'), findsOneWidget);
    expect(store.saves, [LanguagePreference.en]);
    expect(store.preference, LanguagePreference.zh);
    expect(
      find.text('Could not save the language setting. Try again.'),
      findsOneWidget,
    );
    expect(find.text('无法保存语言设置，请重试。'), findsNothing);

    store.failToSave = false;
    await _tapControl(tester, 'open-settings');
    final selected = tester.widget<RadioGroup<LanguagePreference>>(
      find.byType(RadioGroup<LanguagePreference>),
    );
    expect(selected.groupValue, LanguagePreference.en);
    await _tapControl(tester, 'language-option-en');
    expect(store.saves, [LanguagePreference.en, LanguagePreference.en]);
    expect(store.preference, LanguagePreference.en);
    expect(tester.takeException(), isNull);
    expect(harness.connections, 0);
  });

  testWidgets(
    'language change translates existing manual address and Bluetooth errors',
    (tester) async {
      final store = _LanguageStore(LanguagePreference.zh);
      final discovery = _ScriptedDiscovery()
        ..error = PlatformException(code: 'permission');
      final harness = _Harness()
        ..languageStore = store
        ..discovery = discovery;
      await harness.open(tester, const Size(450, 800));
      await _showManual(tester);
      final address = find.byKey(const Key('robot-address'));
      await tester.enterText(address, 'invalid-host');
      await tester.pump();
      await _tapControl(tester, 'manual-connect');
      expect(find.text('请输入机器人局域网 IPv4 地址'), findsOneWidget);

      await _changeLanguage(tester, LanguagePreference.en);
      expect(find.text('Enter the robot’s LAN IPv4 address'), findsOneWidget);
      expect(
        tester.widget<TextField>(address).controller?.text,
        'invalid-host',
      );

      await _tapControl(tester, 'search-nearby');
      expect(find.text('Bluetooth permission was denied.'), findsOneWidget);
      await _changeLanguage(tester, LanguagePreference.zh);
      expect(find.text('附近设备权限未授予。'), findsOneWidget);
      expect(harness.connections, 0);
    },
  );

  testWidgets(
    'switching connected pages retains the session and never resumes held input',
    (tester) async {
      final store = _LanguageStore(LanguagePreference.zh);
      final harness = _Harness()..languageStore = store;
      await harness.open(tester, const Size(920, 560));
      await harness.connect(tester);
      await _press(tester, '打开视频');
      expect(find.text('视频已断开'), findsOneWidget);
      await _changeLanguage(tester, LanguagePreference.en);
      expect(find.text('Video disconnected'), findsOneWidget);
      await _press(tester, 'Retry video');
      expect(find.byKey(const Key('simulated-video')), findsOneWidget);

      final (left, _) = await harness.pads(tester);
      final held = await tester.startGesture(left, pointer: 14);
      await held.moveBy(const Offset(0, -25));
      await tester.pump();
      expect(harness.frames.any((frame) => !frame.isNeutral), isTrue);

      await _changeLanguage(tester, LanguagePreference.zh);
      final sent = harness.frames.where((frame) => !frame.isNeutral).length;
      await held.moveBy(const Offset(0, -20));
      await tester.pump(const Duration(milliseconds: 250));
      await held.up();
      expect(
        harness.frames.where((frame) => !frame.isNeutral),
        hasLength(sent),
      );
      expect(harness.released, greaterThan(0));
      expect(find.byKey(const Key('simulated-video')), findsOneWidget);
      expect(find.text('机器人在线'), findsOneWidget);

      await _press(tester, '遥测', first: true);
      await _press(tester, '关节');
      expect(find.text('关节 1'), findsOneWidget);
      await _changeLanguage(tester, LanguagePreference.en);
      expect(find.text('Joint 1'), findsOneWidget);
      expect(find.text('0.0°'), findsOneWidget);
      _expectLanguage(tester, true);

      await _press(tester, 'Diagnostics', first: true);
      expect(
        tester.widget<SelectableText>(find.byType(SelectableText)).data,
        contains('Connection state Connected'),
      );
      await _changeLanguage(tester, LanguagePreference.zh);
      expect(
        tester.widget<SelectableText>(find.byType(SelectableText)).data,
        contains('连接状态 已连接'),
      );
      expect(harness.connections, 1);
      expect(harness.closes, 0);
      expect(harness.connectedEndpoints, [RobotEndpoint.parse('192.168.1.50')]);
      expect(tester.takeException(), isNull);
    },
  );
}

Future<void> _changeLanguage(
  WidgetTester tester,
  LanguagePreference preference,
) async {
  await _tapControl(tester, 'open-settings');
  await _tapControl(tester, 'language-option-${preference.name}');
}

class _LanguageStore implements LanguagePreferenceStore {
  _LanguageStore([this.preference = LanguagePreference.system]);

  LanguagePreference preference;
  Completer<LanguagePreference>? loadedLater;
  bool failToSave = false;
  final saves = <LanguagePreference>[];

  @override
  Future<LanguagePreference> load() async {
    final pending = loadedLater;
    return pending == null ? preference : await pending.future;
  }

  @override
  Future<void> save(LanguagePreference next) async {
    saves.add(next);
    if (failToSave) throw StateError('fixture could not store language');
    preference = next;
  }
}

Future<void> _tapControl(
  WidgetTester tester,
  String key, {
  bool settle = true,
}) async {
  final control = find.byKey(Key(key));
  await tester.ensureVisible(control);
  await tester.tap(control.hitTestable());
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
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

class _RecentStore implements RecentDeviceStore {
  _RecentStore([this.value]);

  RecentDevice? value;
  final saves = <RecentDevice>[];
  int loads = 0, clears = 0;
  Future<RecentDevice?>? pendingLoad;
  bool failLoad = false, failSave = false;

  @override
  Future<RecentDevice?> load() async {
    loads++;
    if (failLoad) throw StateError('load failed');
    if (pendingLoad case final load?) return load;
    return value;
  }

  @override
  Future<void> save(RecentDevice device) async {
    saves.add(device);
    if (failSave) throw StateError('save failed');
    value = device;
  }

  @override
  Future<void> clear() async {
    clears++;
    value = null;
  }
}

class _ScriptedDiscovery implements DeviceDiscovery {
  PlatformException? error;
  Future<List<RobotEndpoint>>? pending;
  int cancels = 0, scans = 0;

  @override
  Future<List<RobotEndpoint>> scan() async {
    scans++;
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

Future<void> _showManual(WidgetTester tester) async {
  final address = find.byKey(const Key('robot-address'));
  if (address.evaluate().isEmpty) {
    await _tapControl(tester, 'advanced-settings');
  }
  await tester.ensureVisible(address);
  await tester.pumpAndSettle();
}

void _automaticTests() {
  final old = RobotEndpoint.parse('192.168.1.70');
  final moved = RobotEndpoint.parse('192.168.1.71');
  final other = RobotEndpoint.parse('192.168.1.72');
  RecentDevice saved([String? serial = 'fixture-serial']) =>
      RecentDevice(endpoint: old, nickname: 'fixture-duck', serial: serial);

  void expectPassive(_Harness harness) {
    expect(harness.arms, 0);
    expect(harness.frames, isEmpty);
    expect(harness.commands, isEmpty);
    expect(harness.released, 0);
  }

  final duckHotspot = RobotEndpoint.parse('10.42.0.1');
  void expectSimplePage() {
    expect(find.byKey(const Key('robot-address')), findsNothing);
    expect(
      find.textContaining(RegExp(r'10\.42\.0\.1|192\.168\.|V340|Zero|:8088')),
      findsNothing,
    );
  }

  for (final phase in ['failed', 'pending', 'unverified']) {
    testWidgets(
      'duck hotspot $phase requires selection after changing networks',
      (tester) async {
        final store = _RecentStore();
        final pending = Completer<RobotHello>();
        final harness = _Harness()
          ..recentStore = store
          ..connectRobot = () async => switch (phase) {
            'failed' => throw const RobotException(RobotFailure.unavailable),
            'pending' => await pending.future,
            _ => _testHello,
          };
        await harness.open(tester, const Size(320, 568));
        await _tapControl(tester, 'duck-hotspot', settle: phase != 'pending');
        expect(harness.connectedEndpoints, [duckHotspot]);
        expect(
          find.byType(TouchStick),
          phase == 'unverified' ? findsNWidgets(2) : findsNothing,
        );
        final writes = store.saves.length;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        harness.connectRobot = _provisioningHello;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        pending.complete(await _provisioningHello());
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 12));
        expect(harness.connectedEndpoints, [duckHotspot]);
        expect(store.saves, hasLength(writes));
        expect(store.value?.serial, isNull);
        expect(find.byType(TouchStick), findsNothing);
        expectPassive(harness);
        await _tapControl(tester, 'duck-hotspot');
        expect(harness.connectedEndpoints, [duckHotspot, duckHotspot]);
        expect(store.value?.serial, 'fixture-serial');
        expect(find.byType(TouchStick), findsNWidgets(2));
        expectPassive(harness);
      },
    );
  }
  testWidgets('duck hotspot cannot bypass a pending saved identity', (
    tester,
  ) async {
    final pending = Completer<RecentDevice?>();
    final store = _RecentStore()..pendingLoad = pending.future;
    final harness = _Harness()
      ..recentStore = store
      ..connectRobot = () async => const RobotHello(
        hostname: 'fixture-duck',
        serial: 'wrong-serial',
        version: '40',
        setupHotspot: true,
        protocol: RobotProtocol.api40,
      );
    await harness.open(tester, const Size(320, 568), settle: false);
    final hotspot = find.byKey(const Key('duck-hotspot'));
    if (hotspot.evaluate().isNotEmpty) {
      await _tapControl(tester, 'duck-hotspot', settle: false);
    }
    expect(harness.connections, 0);
    pending.complete(saved());
    await tester.pumpAndSettle();
    if (!harness.connectedEndpoints.contains(duckHotspot)) {
      await _tapControl(tester, 'duck-hotspot');
    }
    expect(harness.connectedEndpoints.last, duckHotspot);
    expect(harness.statusReads, isEmpty);
    expect(store.saves, isEmpty);
    expectPassive(harness);
  });

  for (final language in AppLanguage.values) {
    final english = language == AppLanguage.en;
    testWidgets(
      '${language.name} duck hotspot opens only on request without manual address or control',
      (tester) async {
        final store = _RecentStore();
        final harness = _Harness(language: language)
          ..recentStore = store
          ..status = _readyStatus(controlled: true)
          ..connectRobot = () async => const RobotHello(
            hostname: 'Duck 10.42.0.1',
            serial: 'fixture-serial',
            version: '40',
            setupHotspot: true,
            protocol: RobotProtocol.api40,
          );
        await harness.open(tester, const Size(320, 568));
        expectSimplePage();
        expect(harness.connectedEndpoints, isEmpty);
        _expectLanguage(tester, english);
        final strings = AppStrings(language);
        expect(find.text(strings.duckHotspot), findsOneWidget);
        expect(find.text(strings.duckHotspotHint), findsOneWidget);
        await _tapControl(tester, 'duck-hotspot');
        expect(harness.connectedEndpoints, [duckHotspot]);
        expect(store.saves.single.endpoint, duckHotspot);
        expect(store.value?.serial, 'fixture-serial');
        expect(find.byType(TouchStick), findsNWidgets(2));
        expectSimplePage();
        _expectLanguage(tester, english);
        expectPassive(harness);
        await _tapControl(tester, 'change-network');
        expect(find.text(strings.changeNetworkHint), findsOneWidget);
        expectSimplePage();
        await _press(tester, strings.understood);
        expect(find.byType(TouchStick), findsNWidgets(2));
        expect(harness.connectedEndpoints, [duckHotspot]);
        expectPassive(harness);
      },
    );

    testWidgets(
      '${language.name} duck hotspot rejects wrong or absent serial before accepting the saved duck',
      (tester) async {
        final previous = saved();
        final store = _RecentStore(previous);
        final harness = _Harness(language: language)
          ..recentStore = store
          ..discovery = _ScriptedDiscovery()
          ..connectRobot = () async =>
              throw const RobotException(RobotFailure.unavailable);
        await harness.open(tester, const Size(320, 568));
        expect(harness.connectedEndpoints, [old]);
        for (final serial in ['wrong-serial', null]) {
          harness.connectRobot = () async => RobotHello(
            hostname: 'fixture-duck',
            serial: serial,
            version: '40',
            setupHotspot: true,
            protocol: RobotProtocol.api40,
          );
          await _tapControl(tester, 'duck-hotspot');
          expect(harness.connectedEndpoints.last, duckHotspot);
          expect(harness.statusReads, isEmpty);
          expect(store.saves, isEmpty);
          expect(store.value, same(previous));
          expect(find.byType(TouchStick), findsNothing);
          expectSimplePage();
          expectPassive(harness);
        }
        harness.connectRobot = _provisioningHello;
        await _tapControl(tester, 'duck-hotspot');
        expect(harness.connectedEndpoints, [
          old,
          duckHotspot,
          duckHotspot,
          duckHotspot,
        ]);
        expect(store.saves.single.endpoint, duckHotspot);
        expect(store.value?.serial, 'fixture-serial');
        expect(find.byType(TouchStick), findsNWidgets(2));
        expectPassive(harness);
      },
    );

    testWidgets(
      '${language.name} startup verifies saved serial and enters drive passively',
      (tester) async {
        final store = _RecentStore(saved());
        final discovery = _ScriptedDiscovery();
        final harness = _Harness(language: language)
          ..discovery = discovery
          ..status = _readyStatus(controlled: true)
          ..recentStore = store
          ..connectRobot = _provisioningHello;
        await harness.open(tester, const Size(320, 568));
        await tester.pump(const Duration(seconds: 1));
        expect(harness.connectedEndpoints, [old]);
        expect(discovery.scans, 0);
        expect(find.byType(TouchStick), findsNWidgets(2));
        expect(store.value?.serial, 'fixture-serial');
        expectPassive(harness);
        _expectLanguage(tester, english);
      },
    );

    testWidgets(
      '${language.name} IP changes, same name and missing serial cannot win',
      (tester) async {
        final store = _RecentStore(saved());
        final discovery = _ScriptedDiscovery()
          ..pending = Future.value([other, moved]);
        final harness = _Harness(language: language)
          ..discovery = discovery
          ..recentStore = store;
        harness.connectRobot = () async {
          final target = harness.connectedEndpoints.last;
          if (target == moved) return _provisioningHello();
          return RobotHello(
            hostname: 'fixture-duck',
            serial: target == old ? 'another-serial' : null,
            protocol: RobotProtocol.api40,
            version: '40',
            setupHotspot: false,
          );
        };
        await harness.open(tester, const Size(360, 640));
        expect(discovery.scans, 1);
        expect(
          harness.connectedEndpoints,
          containsAllInOrder([old, other, moved]),
        );
        expect(harness.statusReads, [moved]);
        expect(find.byKey(const Key('start-control')), findsOneWidget);
        expect(
          tester
              .widgetList<TouchStick>(find.byType(TouchStick))
              .map((s) => s.enabled),
          [false, false],
        );
        final strings = AppStrings(language);
        for (final label in [
          strings.powerOnPrep,
          strings.stand,
          strings.releaseTorque,
          strings.sit,
          strings.shortQuack,
        ]) {
          final target = find.text(label);
          final button = find.ancestor(
            of: target,
            matching: find.byWidgetPredicate(
              (widget) => widget is ButtonStyleButton,
            ),
          );
          expect(
            tester.widget<ButtonStyleButton>(button).onPressed,
            isNull,
            reason: label,
          );
          await tester.ensureVisible(target);
          await tester.pumpAndSettle();
          await tester.tap(target.hitTestable());
          await tester.pumpAndSettle();
          expect(find.byType(AlertDialog), findsNothing);
          expectPassive(harness);
        }
        final hold = find.byType(HoldSound);
        expect(tester.widget<HoldSound>(hold).enabled, isFalse);
        await tester.ensureVisible(hold);
        await tester.pumpAndSettle();
        await tester.longPress(hold.hitTestable());
        await tester.pumpAndSettle();
        expectPassive(harness);
        await _tapControl(tester, 'start-control');
        expect(find.byKey(const Key('start-control')), findsNothing);
        expect(store.saves.single.endpoint, moved);
        expect(store.value?.serial, 'fixture-serial');
        expect(find.byType(TouchStick), findsNWidgets(2));
        expectPassive(harness);
        _expectLanguage(tester, english);
      },
    );

    testWidgets(
      '${language.name} legacy device never starts unattended connection',
      (tester) async {
        final discovery = _ScriptedDiscovery();
        final harness = _Harness(language: language)
          ..discovery = discovery
          ..recentStore = _RecentStore(saved(null));
        await harness.open(tester, const Size(320, 568));
        await tester.pump(const Duration(seconds: 4));
        expect(discovery.scans, 0);
        expect(harness.connections, 0);
        expect(find.textContaining('192.168.'), findsNothing);
        expect(find.byKey(const Key('recent-device-connect')), findsOneWidget);
        expectPassive(harness);
        _expectLanguage(tester, english);
      },
    );
  }

  testWidgets(
    'session expiry retries the same address passively without Bluetooth',
    (tester) async {
      final discovery = _ScriptedDiscovery()
        ..error = PlatformException(code: 'disabled');
      final harness = _Harness()
        ..recentStore = _RecentStore(saved())
        ..discovery = discovery
        ..connectRobot = _provisioningHello;
      await harness.open(tester, const Size(360, 640));
      expect(harness.connections, 1);
      var expired = true;
      harness.readRobotStatus = () async {
        if (expired) {
          expired = false;
          throw const RobotException(RobotFailure.unauthorized);
        }
        return _readyStatus(physicalGamepad: true);
      };
      await tester.pump(const Duration(milliseconds: 950));
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(harness.connectedEndpoints, [old, old]);
      expect(discovery.scans, 0);
      expect(find.byType(TouchStick), findsNWidgets(2));
      expectPassive(harness);
    },
  );
  testWidgets('cancel automatic search ignores a delayed exact match', (
    tester,
  ) async {
    final pending = Completer<List<RobotEndpoint>>();
    final discovery = _ScriptedDiscovery()..pending = pending.future;
    final store = _RecentStore(saved());
    final harness = _Harness()
      ..recentStore = store
      ..discovery = discovery;
    harness.connectRobot = () async =>
        harness.connections == 1 ? _testHello : await _provisioningHello();
    await harness.open(tester, const Size(360, 640), settle: false);
    expect(discovery.scans, 1);
    await _tapControl(tester, 'cancel-finding');
    pending.complete([moved]);
    await tester.pumpAndSettle();
    expect(discovery.cancels, 1);
    expect(harness.connectedEndpoints, [old]);
    expect(store.saves, isEmpty);
    expect(harness.statusReads, isEmpty);
    expectPassive(harness);
  });
  test('placeholder identifiers never qualify for automatic use', () {
    for (final serial in [
      '',
      'unknown',
      '00000000',
      'ff:ff:ff',
      'N/A',
      ' null ',
      'undefined',
    ]) {
      expect(saved(serial).verifiedSerial, isNull, reason: serial);
    }
  });
  testWidgets(
    'cancel automatic verification fences late hello and rediscovery',
    (tester) async {
      final pending = Completer<RobotHello>();
      final discovery = _ScriptedDiscovery();
      final store = _RecentStore(saved());
      final harness = _Harness()
        ..recentStore = store
        ..discovery = discovery
        ..connectRobot = () => pending.future;
      await harness.open(tester, const Size(360, 640), settle: false);
      expect(harness.connections, 1);
      await _tapControl(tester, 'cancel-finding');
      pending.complete(await _provisioningHello());
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 4));
      expect(harness.statusReads, isEmpty);
      expect(discovery.scans, 0);
      expect(store.saves, isEmpty);
      expect(find.byType(TouchStick), findsNothing);
      expectPassive(harness);
    },
  );
}

class _FirstDiscovery extends _ProvisionableDiscovery
    implements PassiveDeviceDiscovery {
  int passive = 0, requested = 0, cancels = 0;
  Future<List<BleRobotCandidate>> Function()? silent;
  String? error;
  @override
  Future<List<BleRobotCandidate>> scanAutomatically() async {
    passive++;
    if (silent != null) return silent!();
    throw PlatformException(code: 'permission');
  }

  @override
  Future<List<BleRobotCandidate>> scanRobots() async {
    requested++;
    if (error != null) throw PlatformException(code: error!);
    return const [];
  }

  @override
  Future<void> cancel() async {
    cancels++;
  }
}

void _firstDiscoveryTests() {
  final endpoint = RobotEndpoint.parse('192.168.1.95');
  final online = BleRobotCandidate(
    id: 'online',
    name: 'Duck',
    endpoint: endpoint,
  );
  const offline = BleRobotCandidate(id: 'unconfigured', name: 'New duck');
  const size = Size(320, 568);
  for (final language in AppLanguage.values) {
    final strings = AppStrings(language);
    final english = language == AppLanguage.en;
    testWidgets(
      '${language.name} passive discovery of one new duck waits for selection',
      (tester) async {
        final discovery = _FirstDiscovery()..silent = () async => [online];
        final store = _RecentStore();
        final harness = _Harness(language: language)
          ..recentStore = store
          ..discovery = discovery;
        await harness.open(tester, size);
        await tester.pump(const Duration(seconds: 3));
        expect(discovery.passive, 1);
        expect(discovery.requested, 0);
        expect(harness.connections, 0);
        expect(store.saves, isEmpty);
        expect(find.textContaining('192.168.'), findsNothing);
        _expectLanguage(tester, english);
        await _tapControl(tester, 'nearby-device-$endpoint');
        expect(harness.connectedEndpoints, [endpoint]);
        expect(find.byType(TouchStick), findsNWidgets(2));
      },
    );

    testWidgets(
      '${language.name} nearby connection failure offers explicit retry and cancellation',
      (tester) async {
        final discovery = _FirstDiscovery()..silent = () async => [online];
        final store = _RecentStore();
        final pending = Completer<RobotHello>();
        final harness = _Harness(language: language)
          ..discovery = discovery
          ..recentStore = store;
        harness.connectRobot = () async {
          if (harness.connections == 1) {
            throw const RobotException(RobotFailure.unavailable);
          }
          return pending.future;
        };
        await harness.open(tester, size);
        await _tapControl(tester, 'nearby-device-$endpoint', settle: false);
        await tester.pump();
        expect(find.text(strings.connectionNextStep), findsOneWidget);
        _expectLanguage(tester, english);
        await _tapControl(tester, 'retry-connection', settle: false);
        await tester.pump();
        expect(harness.connections, 2);
        await _press(tester, strings.cancel);
        pending.complete(_testHello);
        await tester.pump(const Duration(seconds: 2));
        expect(store.saves, isEmpty);
        expect(harness.connections, 2);
        expect(harness.statusReads, isEmpty);
        expect(find.byType(TouchStick), findsNothing);
      },
    );

    testWidgets(
      '${language.name} offline candidate requires deliberate provisioning',
      (tester) async {
        final discovery = _FirstDiscovery()..silent = () async => [offline];
        final ble = _ProvisioningFixture();
        final harness = _Harness(language: language)
          ..discovery = discovery
          ..bleProvisioner = ble;
        await harness.open(tester, size);
        expect(discovery.passive, 1);
        expect(harness.connections, 0);
        expect(ble.opens, isEmpty);
        expect(find.text(strings.bleNeedsNetwork), findsOneWidget);
        _expectLanguage(tester, english);
        await _tapControl(tester, 'ble-device-unconfigured');
        expect(ble.opens, ['unconfigured']);
        expect(ble.session.pins, isEmpty);
      },
    );

    testWidgets(
      '${language.name} no silent permission prompt, actionable denial, Bluetooth off and empty scan',
      (tester) async {
        final discovery = _FirstDiscovery();
        final harness = _Harness(language: language)..discovery = discovery;
        await harness.open(tester, size);
        expect(discovery.passive, 1);
        expect(discovery.requested, 0);
        expect(find.text(strings.bluetoothPermissionDenied), findsNothing);
        expect(find.text(strings.searchNearby), findsOneWidget);
        expect(find.text(strings.firstDuckHint), findsOneWidget);
        const channel = MethodChannel('sharkduck/discovery');
        final messenger = tester.binding.defaultBinaryMessenger;
        final calls = <MethodCall>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final settings = find.byKey(const Key('discovery-settings'));
        expect(settings, findsNothing);
        for (final error in ['permission', 'disabled']) {
          discovery.error = error;
          await _tapControl(tester, 'search-nearby');
          expect(
            find.text(
              error == 'permission'
                  ? strings.bluetoothPermissionNextStep
                  : strings.bluetoothNextStep,
            ),
            findsOneWidget,
          );
          expect(
            find.text(
              error == 'permission'
                  ? strings.openAppSettings
                  : strings.openBluetoothSettings,
            ),
            findsOneWidget,
          );
          await tester.ensureVisible(settings);
          expect(settings.hitTestable(), findsOneWidget);
          await _tapControl(tester, 'discovery-settings');
          expect(calls.single.method, 'openSettings');
          expect(calls.single.arguments, error == 'permission');
          calls.clear();
          _expectLanguage(tester, english);
        }
        discovery.error = null;
        await _tapControl(tester, 'search-nearby');
        expect(discovery.requested, 3);
        expect(settings, findsNothing);
        expect(find.text(strings.noNearbyNextStep), findsOneWidget);
        expect(find.text(strings.retrySearch), findsOneWidget);
        expect(harness.connections, 0);
        _expectLanguage(tester, english);
      },
    );

    testWidgets(
      '${language.name} reduced motion keeps passive search cancellable and rejects late results',
      (tester) async {
        final dispatcher = tester.binding.platformDispatcher;
        dispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(
              disableAnimations: true,
              reduceMotion: true,
            );
        addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
        final delayed = Completer<List<BleRobotCandidate>>();
        final discovery = _FirstDiscovery()..silent = () => delayed.future;
        final harness = _Harness(language: language)..discovery = discovery;
        await harness.open(tester, size, settle: false);
        expect(discovery.passive, 1);
        expect(find.byType(LinearProgressIndicator), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.text(strings.scanHint), findsOneWidget);
        expect(find.text(strings.cancelSearch), findsOneWidget);
        await _tapControl(tester, 'search-nearby');
        delayed.complete([online]);
        await tester.pumpAndSettle();
        expect(discovery.cancels, 1);
        expect(discovery.requested, 0);
        expect(harness.connections, 0);
        expect(find.byKey(ValueKey('nearby-device-$endpoint')), findsNothing);
        _expectLanguage(tester, english);
      },
    );
  }

  testWidgets(
    'a legacy entry allows passive discovery without automatic connection',
    (tester) async {
      final discovery = _FirstDiscovery()..silent = () async => [online];
      final harness = _Harness()
        ..recentStore = _RecentStore(
          RecentDevice(endpoint: endpoint, nickname: 'Legacy'),
        )
        ..discovery = discovery;
      await harness.open(tester, size);
      expect(discovery.passive, 1);
      expect(find.byKey(ValueKey('nearby-device-$endpoint')), findsOneWidget);
      expect(discovery.requested, 0);
      expect(harness.connections, 0);
    },
  );
}

void _controlStatusTests() {
  final status = find.byKey(const Key('control-status'));
  final guidance = find.byKey(const Key('control-guidance'));
  final start = find.byKey(const Key('start-control'));
  final sticks = find.byType(TouchStick);
  for (final language in AppLanguage.values) {
    final strings = AppStrings(language);
    void verify(
      WidgetTester tester,
      String title, {
      String? hint,
      bool enabled = false,
    }) {
      expect(tester.widget<Text>(status).data, title);
      expect(tester.widget<Text>(guidance).data, hint ?? isNotEmpty);
      expect(tester.widgetList<TouchStick>(sticks).map((s) => s.enabled), [
        enabled,
        enabled,
      ]);
      expect(find.text(strings.stopInput).hitTestable(), findsOneWidget);
      _expectLanguage(tester, language == AppLanguage.en);
    }

    testWidgets(
      '${language.name} control states follow feedback and an unconfirmed stop locks new input',
      (tester) async {
        final harness = _Harness(language: language);
        await harness.open(tester, const Size(360, 640));
        await harness.connect(tester);
        verify(tester, strings.controlAvailable, enabled: true);
        for (final (sample, title, hint) in [
          (
            _readyStatus(physicalGamepad: true),
            strings.physicalPriority,
            strings.gamepadHint,
          ),
          (
            _readyStatus(controlled: true),
            strings.otherSession,
            strings.controlBusyHint,
          ),
          (
            _readyStatus(jointStatusFresh: false),
            strings.controlStale,
            strings.staleHint,
          ),
        ]) {
          harness.receive(sample);
          await tester.pumpAndSettle();
          verify(tester, title, hint: hint);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
          expect(harness.arms, 0);
        }
        harness.receive(_readyStatus());
        await tester.pumpAndSettle();
        final (left, _) = await harness.pads(tester);
        final finger = await tester.startGesture(left);
        await finger.moveBy(const Offset(0, -24));
        await tester.pump();
        await tester.pump();
        verify(
          tester,
          strings.localControl,
          hint: strings.activeControlHint,
          enabled: true,
        );
        expect(harness.arms, 1);
        final pending = Completer<ControlReply>();
        harness.delayedRelease = pending.future;
        await tester.tap(find.text(strings.stopInput), pointer: 84);
        await tester.pump();
        verify(tester, strings.confirmingStop, hint: strings.waitForStop);
        expect(harness.released, 1);
        pending.complete(const ControlReply(accepted: false, unknown: true));
        await tester.pumpAndSettle();
        verify(tester, strings.unconfirmedStop);
        final before = harness.frames.length;
        await finger.moveBy(const Offset(0, 38));
        await finger.up();
        harness.receive(_readyStatus());
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
        expect(harness.arms, 1);
        expect(harness.frames, hasLength(before));
        expect(harness.commands, isEmpty);
        verify(tester, strings.unconfirmedStop);
      },
    );

    testWidgets(
      '${language.name} resume requires deliberate local enable before any new input',
      (tester) async {
        final harness = _Harness(language: language);
        await harness.open(tester, const Size(320, 568));
        await harness.connect(tester);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        verify(
          tester,
          strings.controlAvailable,
          hint: strings.controlStartHint,
        );
        expect(find.text(strings.startControl), findsOneWidget);
        expect(
          tester
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, strings.stand),
              )
              .onPressed,
          isNull,
        );
        final (left, _) = await harness.pads(tester);
        final finger = await tester.startGesture(left);
        await finger.moveBy(const Offset(0, 24));
        await finger.up();
        await tester.pumpAndSettle();

        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyW);
        await tester.pump();
        await tester.tap(find.text(strings.stopInput), pointer: 83);
        await tester.pumpAndSettle();
        expect(start, findsOneWidget);
        await _tapControl(tester, 'start-control');
        expect(start, findsNothing);
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyW);

        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyW);
        await tester.pump(const Duration(milliseconds: 180));
        expect(harness.arms, 0);
        expect(harness.commands, isEmpty);
        expect(harness.frames, isEmpty);
        expect(harness.released, 0);
        verify(tester, strings.controlAvailable, enabled: true);
        final (center, _) = await harness.pads(tester);
        final fresh = await tester.startGesture(center);
        await fresh.moveBy(const Offset(0, -24));
        await tester.pump();
        expect(harness.arms, 1);
        expect(harness.frames, isNotEmpty);
        await fresh.up();
        await tester.pumpAndSettle();
        expect(harness.released, 1);
      },
    );
  }
}

void _fullscreenTests() {
  final enter = find.byKey(const Key('enter-fullscreen'));
  final leave = find.byKey(const Key('exit-fullscreen'));
  final stop = find.byKey(const Key('fullscreen-stop'));
  final image = find.byKey(const Key('simulated-video'));
  final sticks = find.byType(TouchStick);
  Future<_Harness> prepare(
    WidgetTester tester,
    AppLanguage language, {
    Size size = const Size(640, 320),
    bool readOnly = false,
  }) async {
    final harness = _Harness(language: language);
    if (readOnly) {
      harness.connectRobot = _provisioningHello;
      harness.capabilities = const RobotCapabilities();
    }
    final strings = AppStrings(language);
    await harness.open(tester, size);
    await harness.connect(tester);
    expect(enter, findsNothing);
    await _press(tester, strings.openVideo);
    expect(enter, findsNothing);
    await _press(tester, strings.retryVideo);
    expect(enter, findsOneWidget);
    expect(leave, findsNothing);
    expect(image, findsOneWidget);
    return harness;
  }

  Future<void> expand(WidgetTester tester) async {
    await _tapControl(tester, 'enter-fullscreen');
    expect(leave.hitTestable(), findsOneWidget);
    expect(stop.hitTestable(), findsOneWidget);
    expect(image, findsOneWidget);
    expect(sticks, findsNWidgets(2));
    for (final context in sticks.evaluate()) {
      expect(
        Theme.of(context).colorScheme.surfaceContainer.a,
        inExclusiveRange(0, 1),
      );
    }
  }

  for (final language in AppLanguage.values) {
    final strings = AppStrings(language);
    testWidgets(
      '${language.name} fullscreen respects insets, restores chrome and shares the live stream',
      (tester) async {
        final calls = <MethodCall>[];
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          calls.add(call);
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        Iterable<Object?> args(String method) => calls
            .where((c) => c.method == 'SystemChrome.$method')
            .map((c) => c.arguments);
        void restored() {
          expect(args('setPreferredOrientations').last, isEmpty);
          expect(
            args('setEnabledSystemUIMode').last,
            'SystemUiMode.edgeToEdge',
          );
        }

        final harness = await prepare(
          tester,
          language,
          size: const Size(360, 640),
        );
        await expand(tester);
        expect(
          args('setPreferredOrientations').last,
          unorderedEquals([
            'DeviceOrientation.landscapeLeft',
            'DeviceOrientation.landscapeRight',
          ]),
        );
        expect(
          args('setEnabledSystemUIMode').last,
          'SystemUiMode.immersiveSticky',
        );
        tester.view.physicalSize = const Size(568, 320);
        const insets = FakeViewPadding(
          left: 28,
          right: 16,
          top: 12,
          bottom: 18,
        );
        tester.view.viewPadding = insets;
        tester.view.padding = insets;
        addTearDown(tester.view.resetViewPadding);
        addTearDown(tester.view.resetPadding);
        await tester.pumpAndSettle();
        const safe = Rect.fromLTRB(28, 12, 552, 302);
        for (final target in [
          leave,
          stop,
          sticks.first,
          sticks.last,
          find.byKey(const Key('fullscreen-walk')),
          find.byKey(const Key('fullscreen-head')),
        ]) {
          final rect = tester.getRect(target);
          expect(safe.contains(rect.topLeft), isTrue, reason: '$target $rect');
          expect(
            safe.contains(rect.bottomRight - const Offset(.1, .1)),
            isTrue,
            reason: '$target $rect',
          );
        }
        _expectLanguage(tester, language == AppLanguage.en);
        expect(tester.getRect(image).contains(safe.center), isTrue);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(enter, findsOneWidget);
        expect(leave, findsNothing);
        restored();
        await expand(tester);
        await _tapControl(tester, 'exit-fullscreen');
        restored();
        expect(image, findsOneWidget);
        expect(harness.video.starts, 2);
        expect(harness.connections, 1);
        expect(harness.arms, 0);
      },
    );

    testWidgets(
      '${language.name} fullscreen dual touch, head mode, stop and video loss fence held input',
      (tester) async {
        final harness = await prepare(tester, language);
        await expand(tester);
        final (left, right) = await harness.pads(tester);
        final a = await tester.startGesture(left, pointer: 101);
        await a.moveBy(const Offset(0, -28));
        await tester.pump();
        final b = await tester.startGesture(right, pointer: 102);
        await b.moveBy(const Offset(25, 0));
        await tester.pump(const Duration(milliseconds: 120));
        expect(harness.frames.last.ly, lessThan(0));
        expect(harness.frames.last.rx, greaterThan(0));
        expect(harness.frames.last.mode, 'drive');
        await tester.tap(stop, pointer: 103);
        await tester.pumpAndSettle();
        final count = harness.frames.length;
        expect(harness.released, 1);
        await a.moveBy(const Offset(0, 36));
        await b.moveBy(const Offset(-30, 0));
        await a.up();
        await b.up();
        await tester.pump(const Duration(milliseconds: 130));
        expect(harness.frames, hasLength(count));
        await _tapControl(tester, 'fullscreen-head');
        final (head, _) = await harness.pads(tester);
        final held = await tester.startGesture(head);
        await held.moveBy(const Offset(0, 24));
        await tester.pump();
        expect(harness.frames.last.mode, 'head');
        harness.video.dropStream();
        await tester.pumpAndSettle();
        expect(harness.released, 2);
        expect(stop.hitTestable(), findsOneWidget);
        expect(sticks, findsNothing);
        final before = harness.frames.length;
        await held.moveBy(const Offset(18, 0));
        await held.up();
        await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
        await tester.pump(const Duration(milliseconds: 130));
        expect(harness.frames, hasLength(before));
        await _press(tester, strings.retryVideo);
        expect(image, findsOneWidget);
        expect(harness.frames, hasLength(before));
        await _tapControl(tester, 'exit-fullscreen');
      },
    );

    testWidgets(
      '${language.name} fullscreen read-only mode cannot request input',
      (tester) async {
        final harness = await prepare(tester, language, readOnly: true);
        await expand(tester);
        expect(find.byKey(const Key('start-control')), findsNothing);
        expect(tester.widgetList<TouchStick>(sticks).map((s) => s.enabled), [
          false,
          false,
        ]);
        final (left, _) = await harness.pads(tester);
        await tester.dragFrom(left, const Offset(0, -28));
        await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
        await tester.tap(stop);
        await tester.pumpAndSettle();
        expect(harness.arms, 0);
        expect(harness.frames, isEmpty);
        expect(harness.commands, isEmpty);
        await _tapControl(tester, 'exit-fullscreen');
      },
    );
  }

  for (final reason in [
    'focus',
    'video-turn',
    'rotation',
    'exit',
    'inactive',
    'system-back',
    'walk-head',
  ]) {
    testWidgets('fullscreen $reason clears input and ignores old pointers', (
      tester,
    ) async {
      final harness = await prepare(tester, AppLanguage.en);
      await expand(tester);
      final (left, _) = await harness.pads(tester);
      final finger = await tester.startGesture(left, pointer: 51);
      await finger.moveBy(const Offset(0, -28));
      await tester.pump();
      expect(harness.frames, isNotEmpty);
      final count = harness.frames.length;
      switch (reason) {
        case 'video-turn':
          harness.video.rotate();
        case 'focus':
          tester.binding.handleViewFocusChanged(
            ui.ViewFocusEvent(
              viewId: tester.view.viewId,
              state: ui.ViewFocusState.unfocused,
              direction: ui.ViewFocusDirection.forward,
            ),
          );
        case 'rotation':
          tester.view.physicalSize = const Size(740, 360);
        case 'exit':
          await tester.tap(leave, pointer: 52);
        case 'inactive':
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
        case 'system-back':
          await tester.binding.handlePopRoute();
        case 'walk-head':
          await tester.tap(
            find.byKey(const Key('fullscreen-head')),
            pointer: 52,
          );
      }
      await tester.pumpAndSettle();
      expect(harness.released, 1);
      if (reason == 'inactive') {
        expect(image, findsOneWidget);
        expect(harness.connections, 1);
        expect(stop.hitTestable(), findsOneWidget);
        expect(tester.widgetList<TouchStick>(sticks).map((s) => s.enabled), [
          false,
          false,
        ]);
        expect(find.byKey(const Key('start-control')), findsNothing);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
        expect(harness.arms, 1);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('start-control')), findsOneWidget);
        expect(tester.widgetList<TouchStick>(sticks).map((s) => s.enabled), [
          false,
          false,
        ]);
        expect(image, findsOneWidget);
        expect(harness.connections, 1);
        expect(harness.video.starts, 2);
      }
      await finger.moveBy(const Offset(0, 58));
      await finger.up();
      await tester.pump(const Duration(milliseconds: 130));
      expect(harness.frames, hasLength(count));
      if (reason == 'focus') {
        expect(find.byKey(const Key('start-control')), findsNothing);
        expect(tester.widgetList<TouchStick>(sticks).map((s) => s.enabled), [
          false,
          false,
        ]);
        tester.binding.handleViewFocusChanged(
          ui.ViewFocusEvent(
            viewId: tester.view.viewId,
            state: ui.ViewFocusState.focused,
            direction: ui.ViewFocusDirection.forward,
          ),
        );
        await tester.pumpAndSettle();
        expect(harness.frames, hasLength(count));
      }
      if (reason == 'focus') {
        expect(find.byKey(const Key('start-control')), findsOneWidget);
      }
      if (reason != 'exit' && reason != 'system-back') {
        expect(stop.hitTestable(), findsOneWidget);
        await _tapControl(tester, 'exit-fullscreen');
      } else {
        expect(leave, findsNothing);
      }
    });
  }
  testWidgets(
    'fullscreen entry clears drive gesture and respects resumed lock',
    (tester) async {
      final harness = await prepare(
        tester,
        AppLanguage.en,
        size: const Size(1024, 768),
      );
      final (left, _) = await harness.pads(tester);
      final finger = await tester.startGesture(left, pointer: 71);
      await finger.moveBy(const Offset(0, -26));
      await tester.pump();
      expect(harness.frames, isNotEmpty);
      final count = harness.frames.length;
      await tester.tap(enter.hitTestable(), pointer: 72);
      await tester.pumpAndSettle();
      expect(stop, findsOneWidget);
      expect(harness.released, 1);
      await finger.moveBy(const Offset(0, 52));
      await finger.up();
      await tester.pump(const Duration(milliseconds: 130));
      expect(harness.frames, hasLength(count));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(image, findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      expect(leave, findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      await _press(tester, AppStrings.en.openVideo);
      await expand(tester);
      expect(tester.widgetList<TouchStick>(sticks).map((s) => s.enabled), [
        false,
        false,
      ]);
      expect(harness.arms, 1);
      await _tapControl(tester, 'start-control');
      expect(tester.widgetList<TouchStick>(sticks).map((s) => s.enabled), [
        true,
        true,
      ]);
      expect(harness.arms, 1);
      expect(harness.frames, hasLength(count));
      await _tapControl(tester, 'exit-fullscreen');
    },
  );
}

void _driveMetersTests() {
  String read(WidgetTester tester, String suffix) =>
      tester.widget<Text>(find.byKey(Key('meter-$suffix'))).data!;
  for (final language in AppLanguage.values) {
    final strings = AppStrings(language);
    final en = language == AppLanguage.en;
    testWidgets(
      '${language.name} live drive meters follow HTTP values and video without changing control',
      (tester) async {
        final harness = _Harness(language: language);
        await harness.open(tester, const Size(320, 568));
        await harness.connect(tester);
        expect(read(tester, 'video'), strings.meterVideoOff);
        expect(read(tester, 'voltage'), '7.2 V');
        expect(
          read(tester, 'latency'),
          matches(
            RegExp(
              en
                  ? r'^Status (<1|[1-9][0-9]*) ms$'
                  : r'^状态 (<1|[1-9][0-9]*) ms$',
            ),
          ),
        );
        await _press(tester, strings.openVideo);
        expect(read(tester, 'video'), strings.meterVideoLost);
        await _press(tester, strings.retryVideo);
        expect(read(tester, 'video'), strings.meterVideoLive);
        await _tapControl(tester, 'enter-fullscreen');
        tester.view.physicalSize = const Size(568, 320);
        await tester.pumpAndSettle();
        expect(read(tester, 'video'), strings.meterVideoLive);
        expect(
          find.byKey(const Key('fullscreen-stop')).hitTestable(),
          findsOneWidget,
        );
        final (left, _) = await harness.pads(tester);
        final finger = await tester.startGesture(left);
        await finger.moveBy(const Offset(0, -25));
        await tester.pump();
        expect(harness.frames, isNotEmpty);
        for (final value in <double?>[
          null,
          -1,
          0,
          100,
          double.nan,
          double.infinity,
        ]) {
          harness.receive(_readyStatus(volts: value));
          await tester.pump(const Duration(milliseconds: 110));
          expect(read(tester, 'voltage'), '—');
          expect(harness.frames.last.ly, lessThan(0));
          expect(harness.released, 0);
        }
        harness.receive(_readyStatus(volts: 8.16));
        await tester.pump();
        expect(read(tester, 'voltage'), '8.2 V');
        expect(harness.arms, 1);
        await finger.up();
        await tester.pump();
        harness.receive(_readyStatus(jointStatusFresh: false));
        await tester.pump();
        expect(read(tester, 'voltage'), '—');
        harness.receive(_readyStatus(online: false));
        await tester.pump();
        expect(read(tester, 'voltage'), '—');
        expect(read(tester, 'latency'), en ? 'Status —' : '状态 —');
        _expectLanguage(tester, en);
        await _tapControl(tester, 'exit-fullscreen');
      },
    );

    testWidgets(
      '${language.name} API 40 meters never present a cached read as actual health latency',
      (tester) async {
        final harness = _Harness(language: language)
          ..connectRobot = _provisioningHello
          ..capabilities = const RobotCapabilities();
        await harness.open(tester, const Size(360, 640));
        await harness.connect(tester);
        final label = en ? 'Health' : '健康';
        expect(read(tester, 'latency'), '$label —');
        expect(read(tester, 'voltage'), '—');
        for (final (latency, age, expected) in [
          (const Duration(microseconds: 300), Duration.zero, '<1 ms'),
          (const Duration(milliseconds: 37), Duration.zero, '37 ms'),
          (const Duration(milliseconds: 70), const Duration(seconds: 5), '—'),
          (const Duration(milliseconds: 1), const Duration(seconds: -1), '—'),
          (const Duration(milliseconds: -1), Duration.zero, '—'),
        ]) {
          harness.receive(
            RobotStatus(
              online: true,
              healthLatency: latency,
              healthAge: age,
              batteryVolts: 12.24,
            ),
          );
          await tester.pump();
          expect(read(tester, 'latency'), '$label $expected');
          expect(read(tester, 'voltage'), expected == '—' ? '—' : '12.2 V');
        }
        harness.video.holdConnecting = true;
        await _press(tester, strings.openVideo, settle: false);
        await tester.pump();
        expect(read(tester, 'video'), strings.meterVideoWaiting);
        _expectLanguage(tester, en);
        expect(harness.arms, 0);
        expect(harness.commands, isEmpty);
      },
    );
  }
}

void _captureTests() {
  const channel = MethodChannel('sharkduck/capture');
  final photo = find.byKey(const Key('capture-photo'));
  final movie = find.byKey(const Key('record-video'));
  final elapsed = find.byKey(const Key('record-time'));
  final notice = find.byKey(const Key('capture-feedback'));
  final stop = find.byKey(const Key('fullscreen-stop'));
  final sticks = find.byType(TouchStick);
  late List<MethodCall> calls;
  String? failure;
  Completer<void>? delayed;
  String token(MethodCall call) => (call.arguments as Map)['token'] as String;
  Future<_Harness> prepare(
    WidgetTester tester,
    AppLanguage language, {
    bool wide = false,
  }) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    calls = [];
    delayed = null;
    failure = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (failure != null) {
        throw PlatformException(
          code: failure!,
          message: 'raw private platform text',
        );
      }
      if (delayed != null) await delayed!.future;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final harness = _Harness(language: language);
    final strings = AppStrings(language);
    await harness.open(tester, const Size(360, 640));
    await harness.connect(tester);
    expect(photo, findsNothing);
    expect(movie, findsNothing);
    await _press(tester, strings.openVideo);
    expect(photo, findsNothing);
    expect(movie, findsNothing);
    await _press(tester, strings.retryVideo);
    expect(photo, findsOneWidget);
    expect(movie, findsOneWidget);
    if (wide) {
      await _tapControl(tester, 'enter-fullscreen');
      tester.view.physicalSize = const Size(640, 320);
      await tester.pumpAndSettle();
    }
    return harness;
  }

  Future<void> callback(WidgetTester tester, String method, String id) async {
    final encoded = const StandardMethodCodec().encodeMethodCall(
      MethodCall(method, {'token': id, 'code': 'space'}),
    );
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      encoded,
      (_) {},
    );
    await tester.pump();
  }

  for (final language in AppLanguage.values) {
    final s = AppStrings(language);
    testWidgets(
      '${language.name} capture uses the live remote track, rotation and exact recording token',
      (tester) async {
        final harness = await prepare(tester, language);
        harness.video.rotate();
        await tester.pumpAndSettle();
        await _tapControl(tester, 'capture-photo');
        expect(calls.single.method, 'photo');
        final data = calls.single.arguments as Map;
        expect(data['trackId'], 'fixture-track');
        expect(data['peerId'], 'fixture-peer');
        expect(data['turns'], 1);
        expect(find.text(s.photoSaved), findsOneWidget);
        await _tapControl(tester, 'record-video');
        expect(calls.last.method, 'start');
        expect(token(calls.last), isNot(token(calls.first)));
        expect(tester.widget<IconButton>(photo).onPressed, isNull);
        expect(
          tester.widget<Text>(elapsed).data,
          matches(RegExp(r'^\d+:\d\d$')),
        );
        await _tapControl(tester, 'record-video');
        expect(calls.map((c) => c.method), ['photo', 'start', 'stop']);
        expect(token(calls[2]), token(calls[1]));
        expect(find.text(s.videoSaved), findsOneWidget);
        expect(elapsed, findsNothing);
        expect(harness.arms, 0);
        expect(harness.commands, isEmpty);
        _expectLanguage(tester, language == AppLanguage.en);
      },
    );

    testWidgets(
      '${language.name} capture errors and obsolete callbacks cannot complete a new recording',
      (tester) async {
        await prepare(tester, language, wide: true);
        for (final (code, message) in [
          ('space', s.captureSpace),
          ('permission', s.capturePermission),
          ('failed', s.captureFailed),
        ]) {
          failure = code;
          await _tapControl(tester, 'capture-photo');
          expect(tester.widget<Text>(notice).data, message);
          expect(find.textContaining('private platform'), findsNothing);
          expect(stop.hitTestable(), findsOneWidget);
        }
        failure = null;
        await _tapControl(tester, 'record-video');
        final id = token(calls.last);
        await callback(tester, 'failed', token(calls.first));
        expect(elapsed, findsOneWidget);
        await callback(tester, 'failed', id);
        expect(elapsed, findsNothing);
        expect(find.text(s.captureSpace), findsOneWidget);
        await _tapControl(tester, 'record-video');
        failure = 'space';
        await _tapControl(tester, 'record-video');
        expect(find.text(s.videoSaved), findsNothing);
        expect(find.text(s.captureSpace), findsOneWidget);
        await _tapControl(tester, 'exit-fullscreen');
      },
    );

    testWidgets(
      '${language.name} recording remains stoppable at 180 logical pixels',
      (tester) async {
        await prepare(tester, language, wide: true);
        await _tapControl(tester, 'record-video');
        tester.view.physicalSize = const Size(568, 180);
        await tester.pumpAndSettle();
        expect(stop.hitTestable(), findsOneWidget);
        expect(movie.hitTestable(), findsOneWidget);
        expect(elapsed, findsOneWidget);
        await _tapControl(tester, 'record-video');
        expect(calls.last.method, 'stop');
        expect(find.text(s.videoSaved), findsOneWidget);
        await _tapControl(tester, 'exit-fullscreen');
      },
    );

    testWidgets(
      '${language.name} capture feedback preserves joystick geometry and active movement',
      (tester) async {
        final harness = await prepare(tester, language, wide: true);
        tester.view.physicalSize = const Size(568, 224);
        await tester.pumpAndSettle();
        final before = [
          tester.getRect(sticks.first),
          tester.getRect(sticks.last),
        ];
        final (left, _) = await harness.pads(tester);
        final held = await tester.startGesture(left, pointer: 911);
        await held.moveBy(const Offset(0, -21));
        await tester.pump();
        expect(harness.frames, isNotEmpty);
        for (final target in [photo, movie, movie]) {
          await tester.tap(target.hitTestable(), pointer: 912);
          await tester.pumpAndSettle();
          expect([
            tester.getRect(sticks.first),
            tester.getRect(sticks.last),
          ], before);
          expect(harness.arms, 1);
          expect(harness.released, 0);
          expect(stop.hitTestable(), findsOneWidget);
        }
        expect(calls.map((c) => c.method), ['photo', 'start', 'stop']);
        await held.up();
        await tester.pumpAndSettle();
        expect(harness.released, 1);
        await _tapControl(tester, 'exit-fullscreen');
      },
    );
  }
  testWidgets(
    'capture exit rotation holds live session locked until a new explicit start',
    (tester) async {
      final harness = await prepare(tester, AppLanguage.en, wide: true);
      await _tapControl(tester, 'exit-fullscreen');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(harness.video.phase, VideoPhase.live);
      expect(tester.widgetList<TouchStick>(sticks).map((s) => s.enabled), [
        false,
        false,
      ]);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(harness.connections, 1);
      expect(harness.arms, 0);
      expect(find.byKey(const Key('start-control')), findsOneWidget);
      expect(harness.frames, isEmpty);
      await tester.pump(const Duration(seconds: 3));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pumpAndSettle();
      expect(harness.video.phase, VideoPhase.idle);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(harness.connections, 2);
      expect(harness.arms, 0);
    },
  );
  for (final interruption in ['focus', 'video', 'background']) {
    testWidgets(
      'capture $interruption stops one job and does not revive on late result',
      (tester) async {
        final harness = await prepare(tester, AppLanguage.en, wide: true);
        await _tapControl(tester, 'record-video');
        delayed = Completer<void>();
        final current = token(calls.last);
        switch (interruption) {
          case 'focus':
            tester.binding.handleViewFocusChanged(
              ui.ViewFocusEvent(
                viewId: tester.view.viewId,
                state: ui.ViewFocusState.unfocused,
                direction: ui.ViewFocusDirection.forward,
              ),
            );
          case 'video':
            harness.video.dropStream();
          case 'background':
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.inactive,
            );
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.hidden,
            );
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.paused,
            );
        }
        await tester.pump();
        expect(calls.map((c) => c.method), ['start', 'stop']);
        expect(token(calls.last), current);
        expect(elapsed, findsNothing);
        if (interruption == 'background') {
          await callback(tester, 'saved', current);
          await tester.pump(const Duration(seconds: 7));
          final handshake = Completer<RobotHello>();
          harness.connectRobot = () => handshake.future;
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.hidden,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          delayed!.completeError(PlatformException(code: 'failed'));
          await tester.pump();
          await tester.pump(const Duration(seconds: 7));
          expect(find.text(AppStrings.en.videoSaved), findsOneWidget);
          handshake.complete(_testHello);
          await tester.pumpAndSettle();
          expect(find.text(AppStrings.en.videoSaved), findsOneWidget);
          expect(find.text(AppStrings.en.captureFailed), findsNothing);
        } else {
          delayed!.complete();
          await tester.pumpAndSettle();
          expect(stop.hitTestable(), findsOneWidget);
          await _tapControl(tester, 'exit-fullscreen');
        }
        expect(elapsed, findsNothing);
        expect(harness.arms, 0);
      },
    );
  }
}

void _hotspotTests() {
  final screenshots = Platform.environment['SHARKDUCK_SETUP_PREVIEWS'];
  final candidate = BleRobotCandidate(
    id: 'native',
    name: 'Duck',
    native: true,
    endpoint: RobotEndpoint.parse('192.168.1.92'),
  );
  const pending = BleWifiStatus(state: 'connecting', ssid: 'Pocket');
  final joined = BleWifiStatus(
    state: 'connected',
    ssid: 'Pocket',
    endpoint: _provisioningEndpoint,
  );
  for (final language in AppLanguage.values) {
    final lang = language.name;
    Future<void> preview(WidgetTester tester, String step) async {
      expect(find.textContaining('192.168.'), findsNothing);
      expect(find.byKey(const Key('robot-address')), findsNothing);
      if (screenshots != null) {
        await _capture(tester, screenshots, '$lang-$step.png');
      }
    }

    testWidgets(
      '$lang settings return retries discovery once without taking control',
      (tester) async {
        final discovery = _FirstDiscovery()..error = 'permission';
        final harness = _Harness(language: language)..discovery = discovery;
        const channel = MethodChannel('sharkduck/discovery');
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (call) async => null);
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        await harness.open(tester, const Size(320, 568));
        await _tapControl(tester, 'search-nearby');
        await _tapControl(tester, 'discovery-settings');
        discovery.error = null;
        discovery.silent = () async => [candidate];
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(discovery.passive + discovery.requested, 3);
        expect(harness.connections, 0);
        expect(harness.arms, 0);
        expect(harness.commands, isEmpty);
        expect(harness.frames, isEmpty);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(discovery.passive + discovery.requested, 3);
      },
    );

    testWidgets(
      '$lang stale native advertisement rejects another LAN peer and keeps BLE setup',
      (tester) async {
        final discovery = _FirstDiscovery()..silent = () async => [candidate];
        final recent = _RecentStore();
        final ble = _ProvisioningFixture();
        final harness = _Harness(language: language)
          ..discovery = discovery
          ..bleProvisioner = ble
          ..recentStore = recent
          ..connectRobot = _provisioningHello;
        await harness.open(tester, const Size(320, 568));
        await _press(tester, 'Duck');
        expect(harness.connectedEndpoints, [candidate.endpoint]);
        expect(harness.statusReads, isEmpty);
        expect(harness.commands, isEmpty);
        expect(harness.frames, isEmpty);
        expect(harness.arms, 0);
        expect(recent.saves, isEmpty);
        expect(find.byType(TouchStick), findsNothing);
        await _tapControl(tester, 'ble-device-native');
        expect(ble.opens, ['native']);
        expect(ble.session.pins, isEmpty);
      },
    );

    testWidgets(
      '$lang verified serial follows a moved short advertisement without opening GATT',
      (tester) async {
        final old = RobotEndpoint.parse('192.168.1.10');
        final moved = candidate.endpoint!;
        final discovery = _FirstDiscovery()
          ..silent = () async => [
            BleRobotCandidate(
              id: 'short',
              name: 'fi',
              native: true,
              nameComplete: false,
              connectable: false,
              endpoint: moved,
            ),
          ];
        final recent = _RecentStore(
          RecentDevice(
            endpoint: old,
            nickname: 'Duck',
            serial: 'fixture-serial',
          ),
        );
        final ble = _ProvisioningFixture();
        final harness = _Harness(language: language)
          ..discovery = discovery
          ..recentStore = recent
          ..bleProvisioner = ble
          ..status = const RobotStatus(online: true, fallen: false)
          ..capabilities = const RobotCapabilities();
        harness.connectRobot = () async {
          if (harness.connections == 1) {
            throw const RobotException(RobotFailure.unavailable);
          }
          return _provisioningHello();
        };
        await harness.open(tester, const Size(320, 568));
        expect(harness.connectedEndpoints, [old, moved]);
        expect(recent.value?.endpoint, moved);
        expect(ble.opens, isEmpty);
        expect(harness.arms, 0);
        expect(harness.frames, isEmpty);
        expect(harness.commands, isEmpty);
      },
    );

    for (final twin in [false, true]) {
      testWidgets(
        '$lang ambiguous native identity prevents LAN handoff (twin=$twin)',
        (tester) async {
          final discovery = _FirstDiscovery()
            ..silent = () async => [
              if (twin) candidate,
              BleRobotCandidate(
                id: 'alternate',
                name: 'Duck',
                nameComplete: twin,
                native: true,
                endpoint: candidate.endpoint,
              ),
            ];
          final harness = _Harness(language: language)..discovery = discovery;
          await harness.open(tester, const Size(320, 568));
          expect(
            find.byKey(ValueKey('nearby-device-${candidate.endpoint}')),
            findsNothing,
          );
          expect(find.byKey(const Key('ble-device-alternate')), findsOneWidget);
          expect(harness.connections, 0);
        },
      );
    }

    for (final outcome in ['success', 'wrong-network', 'cancel', 'timeout']) {
      testWidgets('$lang mobile hotspot delayed join $outcome', (tester) async {
        final capture = screenshots != null && outcome == 'success';
        if (capture) await _loadPreviewFonts(tester);
        final discovery = _FirstDiscovery()..silent = () async => [candidate];
        final ble = _ProvisioningFixture();
        final recent = _RecentStore();
        final harness = _Harness(language: language)
          ..discovery = discovery
          ..bleProvisioner = ble
          ..recentStore = recent
          ..status = const RobotStatus(online: true, fallen: false)
          ..capabilities = const RobotCapabilities()
          ..connectRobot = _provisioningHello;
        await harness.open(
          tester,
          capture ? const Size(390, 844) : const Size(320, 568),
        );
        if (capture) await preview(tester, 'nearby');
        expect(ble.opens, isEmpty);
        await _tapControl(tester, 'ble-device-native');
        expect(harness.connections, 0);
        expect(ble.session.pins, isEmpty);
        await _factoryPin(tester);
        expect(find.byKey(const Key('ble-hotspot-help')), findsOneWidget);
        await _tapControl(tester, 'ble-hotspot-help');
        expect(find.text(AppStrings(language).hotspotHelp), findsOneWidget);
        if (capture) await preview(tester, 'wifi');
        final ssid = find.byKey(const Key('ble-wifi-ssid'));
        await tester.ensureVisible(ssid);
        await tester.enterText(ssid, 'Pocket');
        final password = find.byKey(const Key('ble-wifi-password'));
        await tester.ensureVisible(password);
        await tester.enterText(password, 'Fixture-only-2026');
        await tester.pumpAndSettle();
        ble.session.pendingJoin = Completer<BleWifiStatus>()..complete(pending);
        ble.session.status = pending;
        await _tapControl(tester, 'ble-wifi-join', settle: false);
        await tester.pump();
        expect(harness.connections, 0);
        if (outcome == 'cancel') await _tapControl(tester, 'ble-cancel');
        ble.session.status = switch (outcome) {
          'wrong-network' => BleWifiStatus(
            state: 'connected',
            ssid: 'Home',
            endpoint: _provisioningEndpoint,
          ),
          'timeout' => pending,
          _ => joined,
        };
        for (var i = 0; i < 32; i++) {
          await tester.pump(const Duration(seconds: 2));
          if (harness.connections > 0) break;
        }
        await tester.pumpAndSettle();
        if (outcome == 'success') {
          expect(harness.connectedEndpoints, [_provisioningEndpoint]);
          expect(recent.value?.serial, 'fixture-serial');
          expect(find.byType(TouchStick), findsNWidgets(2));
          expect(
            tester
                .widgetList<TouchStick>(find.byType(TouchStick))
                .every((stick) => !stick.enabled),
            isTrue,
          );
          if (capture) await preview(tester, 'drive');
        } else {
          expect(harness.connections, 0);
          expect(recent.saves, isEmpty);
          if (outcome == 'timeout') {
            expect(find.byKey(const Key('ble-check-wifi')), findsOneWidget);
            final reads = ble.session.wifiReads;
            expect(reads, greaterThan(1));
            await tester.pump(const Duration(seconds: 60));
            expect(ble.session.wifiReads, reads);
          }
          if (outcome == 'cancel') {
            expect(ble.session.closed, isTrue);
            expect(ble.session.wifiReads, 1);
          }
        }
        expect(ble.session.joins, [('Pocket', 'Fixture-only-2026')]);
        expect(harness.arms, 0);
        expect(harness.commands, isEmpty);
        expect(harness.frames, isEmpty);
        expect(harness.released, 0);
      });
    }
  }
}
