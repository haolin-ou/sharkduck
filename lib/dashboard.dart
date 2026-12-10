import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_strings.dart';
import 'dashboard_theme.dart';
import 'discovery.dart';
import 'robot_api.dart';
import 'robot_session.dart';
import 'robot_video.dart';
import 'touch_controls.dart';

part 'dashboard_panels.dart';

class Dashboard extends StatefulWidget {
  const Dashboard({
    super.key,
    this.apiFactory,
    required this.discovery,
    this.videoFactory,
    this.strings = AppStrings.zh,
  });
  final RobotApiFactory? apiFactory;
  final DeviceDiscovery discovery;
  final RobotVideo Function()? videoFactory;
  final AppStrings strings;

  @override
  State<Dashboard> createState() => _DashboardState();
}

class _DashboardState extends State<Dashboard> with WidgetsBindingObserver {
  AppStrings get strings => widget.strings;
  late final session = RobotSession(
    apiFactory: widget.apiFactory,
    strings: strings,
  );
  late final video =
      widget.videoFactory?.call() ?? WebRtcRobotVideo(strings: strings);
  final address = TextEditingController();
  late final driveFocus = FocusNode(debugLabel: strings.driveFocus);
  final held = <LogicalKeyboardKey>{};
  final blocked = <LogicalKeyboardKey>{};
  int page = 0, telemetryPage = 0, resetVersion = 0, scanGeneration = 0;
  bool scanning = false, head = false, longCall = false;
  Offset left = Offset.zero, right = Offset.zero;
  List<RobotEndpoint> candidates = const [];
  String? setupMessage;
  RobotEndpoint? videoEndpoint;
  ColorScheme get palette => Theme.of(context).colorScheme;
  bool get connected => session.state == RobotConnectionState.connected;
  Rect? _windowGeometry;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _windowGeometry ??= _logicalWindowGeometry();
  }

  @override
  void didChangeMetrics() {
    if (!mounted) return;
    final previous = _windowGeometry;
    final current = _logicalWindowGeometry();
    _windowGeometry = current;
    if (previous != null && previous != current && connected) {
      stop();
    }
  }

  Rect _logicalWindowGeometry() {
    final view = View.of(context);
    // Bottom keyboard insets leave the joystick layout identity intact.
    final padding = view.viewPadding;
    final scale = view.devicePixelRatio;
    return Rect.fromLTRB(
      padding.left / scale,
      padding.top / scale,
      (view.physicalSize.width - padding.right) / scale,
      (view.physicalSize.height - padding.bottom) / scale,
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    session.addListener(_sessionChanged);
    video.addListener(refreshView);
  }

  void refreshView() {
    if (mounted) setState(() {});
  }

  void _sessionChanged() {
    if (!mounted) return;
    if (resetVersion != session.inputResetVersion) {
      resetVersion = session.inputResetVersion;
      clearLocal();
    }
    if (videoEndpoint != null && videoEndpoint != session.endpoint) {
      videoEndpoint = null;
      unawaited(video.stop());
    }
    refreshView();
  }

  void clearLocal() {
    blocked.addAll(held);
    held.clear();
    left = right = Offset.zero;
    longCall = false;
  }

  void stop() {
    clearLocal();
    unawaited(session.stopInput());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(session.resume());
      return;
    }
    clearLocal();
    videoEndpoint = null;
    unawaited(video.stop());
    unawaited(session.suspend());
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      cancelScan();
    }
  }

  void cancelScan() {
    ++scanGeneration;
    if (scanning) {
      unawaited(widget.discovery.cancel().catchError((Object _) {}));
    }
    scanning = false;
    refreshView();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    session.removeListener(_sessionChanged);
    video.removeListener(refreshView);
    session.dispose();
    video.dispose();
    driveFocus.dispose();
    address.dispose();
    super.dispose();
  }

  Future<void> connect([RobotEndpoint? selected]) async {
    RobotEndpoint target;
    try {
      target = selected ?? RobotEndpoint.parse(address.text, strings: strings);
    } on FormatException catch (error) {
      setupMessage = error.message;
      refreshView();
      return;
    }
    FocusScope.of(context).unfocus();
    stop();
    cancelScan();
    setupMessage = null;
    address.text = target.port == 8091 ? target.host : target.toString();
    await session.connect(target);
  }

  Future<void> scan() async {
    if (scanning) {
      cancelScan();
      return;
    }
    final generation = ++scanGeneration;
    scanning = true;
    setupMessage = null;
    candidates = const [];
    refreshView();
    try {
      final result = await widget.discovery.scan();
      if (!mounted || generation != scanGeneration) return;
      candidates = result;
      if (result.isEmpty) setupMessage = strings.noNearbyDevice;
    } on PlatformException catch (error) {
      if (!mounted || generation != scanGeneration) return;
      setupMessage = switch (error.code) {
        'permission' => strings.bluetoothPermissionDenied,
        'disabled' => strings.bluetoothDisabled,
        'busy' => strings.bluetoothBusy,
        _ => strings.bluetoothUnavailable,
      };
    } finally {
      if (mounted && generation == scanGeneration) {
        scanning = false;
        refreshView();
      }
    }
  }

  void selectPage(int next) {
    if (next == page) return;
    stop();
    page = next;
    refreshView();
  }

  double axis(LogicalKeyboardKey positive, LogicalKeyboardKey negative) =>
      (held.contains(positive) ? 1 : 0) - (held.contains(negative) ? 1 : 0);

  void input() {
    if (!session.canDrive) return;
    session.setInput(
      InputFrame(
        lx: left.dx + axis(LogicalKeyboardKey.keyD, LogicalKeyboardKey.keyA),
        ly: left.dy + axis(LogicalKeyboardKey.keyS, LogicalKeyboardKey.keyW),
        rx:
            right.dx +
            axis(LogicalKeyboardKey.arrowRight, LogicalKeyboardKey.arrowLeft),
        ry:
            right.dy +
            axis(LogicalKeyboardKey.arrowDown, LogicalKeyboardKey.arrowUp),
        lt: longCall ? 1 : 0,
        mode: head ? 'head' : 'drive',
      ),
    );
  }

  KeyEventResult driveKey(FocusNode _, KeyEvent key) {
    if (key.logicalKey == LogicalKeyboardKey.escape && key is KeyDownEvent) {
      stop();
      return KeyEventResult.handled;
    }
    final controls = {
      LogicalKeyboardKey.keyA,
      LogicalKeyboardKey.keyD,
      LogicalKeyboardKey.keyS,
      LogicalKeyboardKey.keyW,
      LogicalKeyboardKey.arrowLeft,
      LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.arrowUp,
    };
    if (!controls.contains(key.logicalKey)) return KeyEventResult.ignored;
    if (key is KeyUpEvent) {
      blocked.remove(key.logicalKey);
      if (held.remove(key.logicalKey)) input();
    } else if (key is KeyDownEvent && !key.synthesized && session.canDrive) {
      blocked.remove(key.logicalKey);
      held.add(key.logicalKey);
      input();
    }
    return KeyEventResult.handled;
  }

  Future<void> runCommand(RobotCommand command) async {
    if (command == RobotCommand.relax) {
      final generation = session.connectionGeneration;
      final target = session.endpoint;
      if (target == null) return;
      stop();
      final confirmed = await showDialog<bool>(
        context: context,
        animationStyle: MediaQuery.disableAnimationsOf(context)
            ? AnimationStyle.noAnimation
            : null,
        builder: (context) => AlertDialog(
          title: Text(strings.releaseTorque),
          content: Text(strings.releaseWarning),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(strings.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(strings.confirmRelease),
            ),
          ],
        ),
      );
      if (!mounted ||
          confirmed != true ||
          generation != session.connectionGeneration ||
          target != session.endpoint) {
        return;
      }
    }
    await session.perform(command);
  }

  Future<void> videoToggle() async {
    final endpoint = session.endpoint;
    if (endpoint == null || !connected) return;
    if (video.phase == VideoPhase.live ||
        video.phase == VideoPhase.connecting) {
      videoEndpoint = null;
      await video.stop();
    } else {
      videoEndpoint = endpoint;
      await video.start(endpoint);
    }
  }

  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(
    value: dashboardSystemBars,
    child: Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            masthead(),
            navigation(),
            Expanded(
              child: LayoutBuilder(
                builder: (context, outer) => SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 20),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1120),
                      child: switch (page) {
                        1 => telemetry(),
                        2 => diagnostics(),
                        _ => drive(outer.maxWidth >= 620),
                      },
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget masthead() => Padding(
    padding: const EdgeInsets.fromLTRB(13, 2, 10, 0),
    child: Row(
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            color: palette.primaryContainer,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Padding(
            padding: const EdgeInsets.all(7),
            child: Icon(Icons.waves, color: palette.primary, size: 19),
          ),
        ),
        const SizedBox(width: 9),
        Expanded(
          child: Text(
            strings.appTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleLarge,
          ),
        ),
        if (connected)
          TextButton.icon(
            onPressed: stop,
            style: TextButton.styleFrom(foregroundColor: palette.secondary),
            icon: const Icon(Icons.stop_circle_outlined, size: 19),
            label: Text(strings.stopInput),
          ),
      ],
    ),
  );

  Widget navigation() {
    final labels = [strings.drive, strings.telemetry, strings.diagnostics];
    return Padding(
      padding: const EdgeInsets.only(left: 12, right: 12, top: 2),
      child: Material(
        color: palette.surfaceContainerLow,
        borderRadius: BorderRadius.circular(13),
        child: Row(
          children: [
            for (var index = 0; index < labels.length; index++)
              Expanded(
                child: Semantics(
                  selected: index == page,
                  child: TextButton(
                    onPressed: () => selectPage(index),
                    style: TextButton.styleFrom(
                      foregroundColor: index == page
                          ? palette.primary
                          : palette.onSurfaceVariant,
                      backgroundColor: index == page
                          ? palette.primaryContainer
                          : Colors.transparent,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 7,
                      ),
                    ),
                    child: Text(labels[index], textAlign: TextAlign.center),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
