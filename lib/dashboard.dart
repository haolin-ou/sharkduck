import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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
  });
  final RobotApiFactory? apiFactory;
  final DeviceDiscovery discovery;
  final RobotVideo Function()? videoFactory;

  @override
  State<Dashboard> createState() => _DashboardState();
}

class _DashboardState extends State<Dashboard> with WidgetsBindingObserver {
  late final session = RobotSession(apiFactory: widget.apiFactory);
  late final video = widget.videoFactory?.call() ?? WebRtcRobotVideo();
  final address = TextEditingController();
  final driveFocus = FocusNode(debugLabel: '驾驶控制');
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
      target = selected ?? RobotEndpoint.parse(address.text);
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
      if (result.isEmpty) setupMessage = '附近暂无设备。也可以手动输入地址。';
    } on PlatformException catch (error) {
      if (!mounted || generation != scanGeneration) return;
      setupMessage = switch (error.code) {
        'permission' => '附近设备权限未授予。可手动输入地址。',
        'disabled' => '请开启蓝牙，或手动输入地址。',
        _ => '暂时无法搜索，可以手动输入地址。',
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
        builder: (context) => AlertDialog(
          title: const Text('卸力'),
          content: const Text('舵机释放后鸭鸭可能倒下。扶稳机身，再确认卸力。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('确认卸力'),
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
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 9, 12, 8),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: palette.primary.withValues(alpha: .42),
                    ),
                    color: const Color(0xff142c41),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(Icons.waves, color: palette.primary, size: 24),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'SharkDuck · 鲨鱼鸭',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleLarge
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                if (connected)
                  TextButton.icon(
                    onPressed: stop,
                    style: TextButton.styleFrom(
                      foregroundColor: palette.secondary,
                    ),
                    icon: const Icon(Icons.stop_circle_outlined),
                    label: const Text('回中'),
                  ),
              ],
            ),
          ),
          SegmentedButton<int>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(
                value: 0,
                label: Text('驾驶'),
                icon: Icon(Icons.gamepad_outlined),
              ),
              ButtonSegment(
                value: 1,
                label: Text('遥测'),
                icon: Icon(Icons.monitor_heart_outlined),
              ),
              ButtonSegment(
                value: 2,
                label: Text('诊断'),
                icon: Icon(Icons.article_outlined),
              ),
            ],
            selected: {page},
            onSelectionChanged: (next) => selectPage(next.single),
          ),
          const SizedBox(height: 6),
          Expanded(
            child: LayoutBuilder(
              builder: (context, outer) => SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1120),
                    child: switch (page) {
                      1 => telemetry(),
                      2 => diagnostics(),
                      _ => drive(outer.maxWidth >= 790),
                    },
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
