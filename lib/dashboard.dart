import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_strings.dart';
import 'dashboard_theme.dart';
import 'discovery.dart';
import 'recent_device.dart';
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
    this.recentDeviceStore = const AndroidRecentDeviceStore(),
    this.videoFactory,
    this.strings = AppStrings.zh,
  });
  final RobotApiFactory? apiFactory;
  final DeviceDiscovery discovery;
  final RecentDeviceStore recentDeviceStore;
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
  String? setupMessage, scanMessage, scanNextStep, recentMessage;
  RecentDevice? recentDevice;
  int _recentRevision = 0;
  int? _lastVerifiedGeneration;
  Future<void> _recentWrites = Future<void>.value();
  RobotEndpoint? videoEndpoint;
  ColorScheme get palette => Theme.of(context).colorScheme;
  bool get connected => session.state == RobotConnectionState.connected;
  bool get connecting =>
      session.state == RobotConnectionState.connecting ||
      session.state == RobotConnectionState.reconnecting;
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
    unawaited(_loadRecent());
  }

  Future<void> _loadRecent() async {
    final revision = _recentRevision;
    try {
      final loaded = await widget.recentDeviceStore.load();
      if (!mounted || revision != _recentRevision) return;
      recentDevice = loaded;
    } catch (_) {
      if (!mounted || revision != _recentRevision) return;
      recentMessage = strings.recentStorageUnavailable;
    }
    refreshView();
  }

  void removeRecent() {
    if (recentDevice?.endpoint == session.endpoint) _cancelFailedRetry();
    _updateRecent(null);
  }

  void _updateRecent(RecentDevice? next) {
    final revision = ++_recentRevision;
    recentDevice = next;
    recentMessage = null;
    final store = widget.recentDeviceStore;
    // Order native writes even if a save is still pending when Remove is tapped.
    _recentWrites = _recentWrites.then((_) async {
      try {
        if (next == null) {
          await store.clear();
        } else {
          await store.save(next);
        }
      } catch (_) {
        if (!mounted || revision != _recentRevision) return;
        recentMessage = strings.recentStorageUnavailable;
        refreshView();
      }
    });
    refreshView();
  }

  void _rememberVerifiedDevice() {
    if (!session.hasVerifiedConnection ||
        session.status?.online != true ||
        _lastVerifiedGeneration == session.connectionGeneration) {
      return;
    }
    final target = session.endpoint!;
    final hostname = session.hello!.hostname.trim();
    final nickname = hostname.isEmpty ? target.host : hostname;
    _lastVerifiedGeneration = session.connectionGeneration;
    if (recentDevice?.endpoint == target &&
        recentDevice?.nickname == nickname &&
        recentMessage == null) {
      return;
    }
    _updateRecent(RecentDevice(endpoint: target, nickname: nickname));
  }

  void refreshView() {
    if (mounted) setState(() {});
  }

  void _sessionChanged() {
    if (!mounted) return;
    _rememberVerifiedDevice();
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
    if (scanning) {
      unawaited(widget.discovery.cancel().catchError((Object _) {}));
    }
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
    if (connecting) return;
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
    setupMessage = scanMessage = scanNextStep = null;
    candidates = const [];
    if (selected == null) {
      address.text = target.port == 8091 ? target.host : target.toString();
    }
    await session.connect(target);
  }

  void editAddress(String _) {
    _cancelFailedRetry();
    setupMessage = null;
    refreshView();
  }

  void _cancelFailedRetry() {
    if (session.state == RobotConnectionState.failed) {
      unawaited(session.cancelConnect());
    }
  }

  Future<void> scan() async {
    if (connecting) return;
    if (scanning) {
      cancelScan();
      return;
    }
    _cancelFailedRetry();
    final generation = ++scanGeneration;
    scanning = true;
    scanMessage = scanNextStep = null;
    candidates = const [];
    refreshView();
    try {
      final result = await widget.discovery.scan();
      if (!mounted || generation != scanGeneration) return;
      candidates = result;
      if (result.isEmpty) {
        scanMessage = strings.noNearbyDevice;
        scanNextStep = strings.noNearbyNextStep;
      }
    } on PlatformException catch (error) {
      if (!mounted || generation != scanGeneration) return;
      final (message, nextStep) = switch (error.code) {
        'permission' => (
          strings.bluetoothPermissionDenied,
          strings.bluetoothPermissionNextStep,
        ),
        'disabled' => (strings.bluetoothDisabled, strings.bluetoothNextStep),
        'busy' => (strings.bluetoothBusy, strings.bluetoothBusyNextStep),
        _ => (strings.bluetoothUnavailable, strings.bluetoothSearchNextStep),
      };
      scanMessage = message;
      scanNextStep = nextStep;
    } catch (_) {
      if (!mounted || generation != scanGeneration) return;
      scanMessage = strings.bluetoothUnavailable;
      scanNextStep = strings.bluetoothSearchNextStep;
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
