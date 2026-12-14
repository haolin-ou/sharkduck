import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_strings.dart';
import 'ble_provisioning.dart';
import 'ble_provisioning_page.dart';
import 'dashboard_theme.dart';
import 'discovery.dart';
import 'language_preference.dart';
import 'recent_device.dart';
import 'robot_api.dart';
import 'robot_session.dart';
import 'robot_video.dart';
import 'touch_controls.dart';

part 'dashboard_panels.dart';

enum _ScanNotice { empty, permission, disabled, busy, unavailable }

class Dashboard extends StatefulWidget {
  const Dashboard({
    super.key,
    this.apiFactory,
    required this.discovery,
    this.recentDeviceStore = const AndroidRecentDeviceStore(),
    this.videoFactory,
    this.bleProvisioner,
    this.strings = AppStrings.zh,
    this.languagePreference = LanguagePreference.system,
    this.onSelectLanguage,
  });
  final RobotApiFactory? apiFactory;
  final DeviceDiscovery discovery;
  final RecentDeviceStore recentDeviceStore;
  final RobotVideo Function()? videoFactory;
  final BleProvisioner? bleProvisioner;
  final AppStrings strings;
  final LanguagePreference languagePreference;
  final Future<void> Function(LanguagePreference)? onSelectLanguage;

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
  List<BleRobotCandidate> bleCandidates = const [];
  bool _provisioning = false;
  LocalizedAppMessage? _setupError;
  _ScanNotice? _scanNotice;
  bool _recentStorageError = false;
  String? get setupMessage => _setupError?.call(strings);
  String? get recentMessage =>
      _recentStorageError ? strings.recentStorageUnavailable : null;

  (String?, String?) get _scanText => switch (_scanNotice) {
    null => (null, null),
    _ScanNotice.empty => (strings.noNearbyDevice, strings.noNearbyNextStep),
    _ScanNotice.permission => (
      strings.bluetoothPermissionDenied,
      strings.bluetoothPermissionNextStep,
    ),
    _ScanNotice.disabled => (
      strings.bluetoothDisabled,
      strings.bluetoothNextStep,
    ),
    _ScanNotice.busy => (strings.bluetoothBusy, strings.bluetoothBusyNextStep),
    _ScanNotice.unavailable => (
      strings.bluetoothUnavailable,
      strings.bluetoothSearchNextStep,
    ),
  };

  String? get scanMessage => _scanText.$1;
  String? get scanNextStep => _scanText.$2;
  RecentDevice? recentDevice;
  int _recentRevision = 0;
  int _languageSelection = 0;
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

  @override
  void didUpdateWidget(Dashboard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.strings.language == strings.language) return;
    session.strings = strings;
    final activeVideo = video;
    if (activeVideo is WebRtcRobotVideo) activeVideo.strings = strings;
  }

  Future<void> _loadRecent() async {
    final revision = _recentRevision;
    try {
      final loaded = await widget.recentDeviceStore.load();
      if (!mounted || revision != _recentRevision) return;
      recentDevice = loaded;
    } catch (_) {
      if (!mounted || revision != _recentRevision) return;
      _recentStorageError = true;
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
    _recentStorageError = false;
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
        _recentStorageError = true;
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
        !_recentStorageError) {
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

  Future<void> _provision(BleRobotCandidate candidate, String label) async {
    final provisioner = widget.bleProvisioner;
    if (provisioner == null ||
        _provisioning ||
        connected ||
        connecting ||
        scanning) {
      return;
    }
    _cancelFailedRetry();
    _provisioning = true;
    try {
      final handoff = await Navigator.of(context).push<BleSetupResult>(
        MaterialPageRoute(
          builder: (_) => BleProvisioningPage(
            candidate: candidate,
            label: label,
            provisioner: provisioner,
          ),
        ),
      );
      if (mounted && handoff != null) {
        await connect(handoff.endpoint, handoff.identity);
      }
    } finally {
      _provisioning = false;
    }
  }

  Future<void> connect([
    RobotEndpoint? selected,
    BleRobotIdentity? expected,
  ]) async {
    if (connecting) return;
    RobotEndpoint target;
    try {
      target = selected ?? RobotEndpoint.parse(address.text, strings: strings);
    } on FormatException catch (error) {
      _setupError = error is RobotAddressException
          ? error.describe
          : (strings) => strings.invalidAddress;
      refreshView();
      return;
    }
    FocusScope.of(context).unfocus();
    stop();
    cancelScan();
    _setupError = null;
    _scanNotice = null;
    candidates = const [];
    bleCandidates = const [];
    if (selected == null) {
      address.text = target.port == 8091 ? target.host : target.toString();
    }
    await session.connect(
      target,
      expectedName: expected?.name,
      expectedSerial: expected?.serial,
    );
  }

  void editAddress(String _) {
    _cancelFailedRetry();
    _setupError = null;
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
    _scanNotice = null;
    candidates = const [];
    bleCandidates = const [];
    refreshView();
    try {
      final discovery = widget.discovery;
      if (discovery is ProvisionableDeviceDiscovery) {
        final result = await discovery.scanRobots();
        if (!mounted || generation != scanGeneration) return;
        candidates = {for (final candidate in result) ?candidate.endpoint}
            .toList();
        bleCandidates = result
            .where((candidate) => candidate.endpoint == null)
            .toList();
      } else {
        final result = await discovery.scan();
        if (!mounted || generation != scanGeneration) return;
        candidates = result;
      }
      if (candidates.isEmpty && bleCandidates.isEmpty) {
        _scanNotice = _ScanNotice.empty;
      }
    } on PlatformException catch (error) {
      if (!mounted || generation != scanGeneration) return;
      _scanNotice = switch (error.code) {
        'permission' => _ScanNotice.permission,
        'disabled' => _ScanNotice.disabled,
        'busy' => _ScanNotice.busy,
        _ => _ScanNotice.unavailable,
      };
    } catch (_) {
      if (!mounted || generation != scanGeneration) return;
      _scanNotice = _ScanNotice.unavailable;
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

  AppStrings _routeStrings(BuildContext context) =>
      Localizations.localeOf(context).languageCode == 'zh'
      ? AppStrings.zh
      : AppStrings.en;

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
        builder: (context) {
          final dialogStrings = _routeStrings(context);
          return AlertDialog(
            title: Text(dialogStrings.releaseTorque),
            content: Text(dialogStrings.releaseWarning),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(dialogStrings.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                style: FilledButton.styleFrom(
                  backgroundColor: palette.error,
                  foregroundColor: palette.onError,
                ),
                child: Text(dialogStrings.confirmRelease),
              ),
            ],
          );
        },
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
                  key: ValueKey(connected),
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

  Future<void> _openSettings() async {
    final selectLanguage = widget.onSelectLanguage;
    if (selectLanguage == null) return;
    final preferred = await showDialog<LanguagePreference>(
      context: context,
      requestFocus: true,
      builder: (context) {
        final dialogStrings = _routeStrings(context);
        final displayedPreference = widget.languagePreference;
        return AlertDialog(
          title: Text(dialogStrings.settings),
          contentPadding: const EdgeInsets.fromLTRB(8, 12, 8, 12),
          scrollable: true,
          content: RadioGroup<LanguagePreference>(
            groupValue: displayedPreference,
            onChanged: (value) =>
                Navigator.pop(context, value ?? displayedPreference),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(dialogStrings.languageSetting),
                ),
                RadioListTile(
                  key: const Key('language-option-system'),
                  value: LanguagePreference.system,
                  toggleable: true,
                  title: Text(dialogStrings.followSystem),
                ),
                const RadioListTile(
                  key: Key('language-option-zh'),
                  value: LanguagePreference.zh,
                  toggleable: true,
                  title: Text('简体中文'),
                ),
                const RadioListTile(
                  key: Key('language-option-en'),
                  value: LanguagePreference.en,
                  toggleable: true,
                  title: Text('English'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(dialogStrings.cancel),
            ),
          ],
        );
      },
    );
    if (!mounted || preferred == null) return;
    final selection = ++_languageSelection;
    try {
      await selectLanguage(preferred);
    } catch (_) {
      if (!mounted || selection != _languageSelection) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Builder(
            builder: (context) =>
                Text(_routeStrings(context).languageSaveFailed),
          ),
        ),
      );
    }
  }

  Widget masthead() => Padding(
    padding: const EdgeInsets.fromLTRB(13, 2, 10, 0),
    child: Row(
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            color: palette.onSurface,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Padding(
            padding: const EdgeInsets.all(7),
            child: Icon(Icons.waves, color: palette.surface, size: 19),
          ),
        ),
        const SizedBox(width: 9),
        Expanded(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              strings.appTitle,
              maxLines: 1,
              style: Theme.of(context).textTheme.titleLarge,
            ),
          ),
        ),
        if (connected) const SizedBox(width: 10),
        if (connected)
          TextButton.icon(
            onPressed: stop,
            style: TextButton.styleFrom(
              foregroundColor: palette.onSecondaryContainer,
              backgroundColor: palette.secondaryContainer,
            ),
            icon: const Icon(Icons.stop_circle_outlined, size: 19),
            label: Text(strings.stopInput),
          ),
        if (widget.onSelectLanguage != null)
          IconButton(
            key: const Key('open-settings'),
            tooltip: strings.settings,
            icon: const Icon(Icons.settings_outlined),
            onPressed: _openSettings,
          ),
      ],
    ),
  );

  Widget navigation() {
    final labels = [strings.drive, strings.telemetry, strings.diagnostics];
    return Padding(
      padding: EdgeInsets.only(
        left: 12,
        right: 12,
        top: MediaQuery.sizeOf(context).height > 400 ? 10 : 2,
      ),
      child: segments(labels, page, selectPage),
    );
  }

  Widget segments(
    List<String> labels,
    int selected,
    ValueChanged<int> onSelect,
  ) => Material(
    color: palette.surfaceContainerHigh,
    borderRadius: BorderRadius.circular(16),
    child: Stack(
      children: [
        Positioned.fill(
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: AnimatedAlign(
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 210),
              curve: Curves.easeOutCubic,
              alignment: AlignmentDirectional(
                2 * selected / (labels.length - 1) - 1,
                0,
              ),
              child: FractionallySizedBox(
                widthFactor: 1 / labels.length,
                heightFactor: 1,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: palette.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),
          ),
        ),
        Row(
          children: [
            for (var index = 0; index < labels.length; index++)
              Expanded(
                child: Semantics(
                  selected: index == selected,
                  child: TextButton(
                    onPressed: () => onSelect(index),
                    style: TextButton.styleFrom(
                      foregroundColor: index == selected
                          ? palette.onSurface
                          : palette.onSurfaceVariant,
                      animationDuration: Duration.zero,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 2,
                        vertical: 7,
                      ),
                    ),
                    child: Text(
                      labels[index],
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize:
                            labels.length == 3 &&
                                MediaQuery.sizeOf(context).width < 380
                            ? 13
                            : null,
                        fontWeight: index == selected
                            ? FontWeight.w700
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ],
    ),
  );
}
