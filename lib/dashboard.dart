import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ViewFocusEvent, ViewFocusState;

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
part 'dashboard_fullscreen.dart';
part 'dashboard_capture.dart';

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
  bool _returningFromSettings = false;
  Map<RobotEndpoint, BleRobotCandidate> reconfigurable = {};
  bool failedSearch = false;
  bool finding = false, _recover = false, _foreground = true;
  Map<RobotEndpoint, String?> candidateNames = {};
  String duckLabel(String? value, int index) {
    if (value == null || value.isEmpty || AppStrings.technicalName(value)) {
      return strings.bleUnnamed(index);
    }
    return value;
  }

  Future<void> findRecent(RecentDevice device) async {
    final serial = device.verifiedSerial;
    if (serial == null) return connect(device.endpoint);
    if (scanning) cancelScan();
    _recover = false;
    final token = ++scanGeneration;
    bool current() => mounted && token == scanGeneration && _foreground;
    finding = true;
    failedSearch = false;
    _scanNotice = null;
    _setupError = null;
    candidates = const [];
    bleCandidates = const [];
    refreshView();
    Future<bool> attempt(RobotEndpoint endpoint) async {
      await session.connect(
        endpoint,
        expectedSerial: serial,
        singleAttempt: true,
      );
      if (!current() || connected) return true;
      await session.disconnect();
      return !current();
    }

    try {
      if (await attempt(device.endpoint)) return;
      scanning = true;
      refreshView();
      await _discover(token, automatic: true);
      if (!current()) return;
      scanning = false;
      // Read-only serial verification is safe even for short names,
      // shared addresses and devices currently refusing GATT.
      final found = <RobotEndpoint>{
        ...candidates,
        for (final robot in bleCandidates) ?robot.endpoint,
      };
      for (final endpoint in found.take(5)) {
        if (await attempt(endpoint)) return;
      }
      failedSearch = true;
    } finally {
      if (current()) {
        finding = false;
        _syncReceipt();
        scanning = false;
        refreshView();
      }
    }
  }

  void cancelFinding() {
    _recover = false;
    finding = false;
    _syncReceipt();
    cancelScan();
    unawaited(session.cancelConnect());
  }

  LocalizedAppMessage? _setupError;
  _ScanNotice? _scanNotice;
  bool _recentStorageError = false;
  bool _recentReady = false;
  bool _hotspotAttempt = false;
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
  late final capture = _DriveCapture(refreshView);
  bool fullscreen = false;
  // Android may briefly steal focus while restoring the system bars and
  // orientation. Only a visible, connected video gets this transition guard.
  Stopwatch? _restoringDisplay;
  bool get _displayTransition =>
      fullscreen ||
      (connected &&
          video.phase == VideoPhase.live &&
          (_restoringDisplay?.elapsedMilliseconds ?? 2000) < 2000);
  void _syncReceipt() {
    capture.visibility(_foreground && _viewFocused && !connecting && !finding);
  }

  int _videoTurns = 0;
  bool _viewFocused = true;
  bool get _videoAllowsInput =>
      !fullscreen ||
      (_viewFocused &&
          video.phase == VideoPhase.live &&
          videoEndpoint == session.endpoint);

  void _videoChanged() {
    if (video.phase != VideoPhase.live) unawaited(capture.finish());
    if (fullscreen &&
        (video.phase != VideoPhase.live || _videoTurns != video.quarterTurns)) {
      _videoTurns = video.quarterTurns;
      stop();
    }
    refreshView();
  }

  void _lockFullscreenInput() {
    _enabledGeneration = null;
    stop();
  }

  @override
  void didChangeViewFocus(ViewFocusEvent event) {
    if (!mounted || event.viewId != View.of(context).viewId) return;
    _viewFocused = event.state == ViewFocusState.focused;
    _syncReceipt();
    if (!_viewFocused) unawaited(capture.finish());
    if (_displayTransition && !_viewFocused) _lockFullscreenInput();
    refreshView();
  }

  ColorScheme get palette => Theme.of(context).colorScheme;
  // A manually selected connection is explicit. All automatic paths, including
  // resume and retry, get a new generation and require a fresh user gesture.
  int? _enabledGeneration;
  bool get _enabledHere => _enabledGeneration == session.connectionGeneration;
  bool get _stopUnresolved =>
      session.releaseConfirmation == ReleaseConfirmation.pending ||
      session.releaseConfirmation == ReleaseConfirmation.unknown;
  bool get _controlEnabled =>
      connected &&
      _foreground &&
      _enabledHere &&
      !_stopUnresolved &&
      _videoAllowsInput;
  bool get _canStart =>
      connected &&
      _foreground &&
      _viewFocused &&
      !_enabledHere &&
      _videoAllowsInput &&
      !_stopUnresolved &&
      session.authority == ControlAuthority.available &&
      session.jointTelemetryFresh;
  void _startControl(int generation) {
    if (!_canStart || generation != session.connectionGeneration) return;
    clearLocal();
    _enabledGeneration = generation;
    refreshView();
  }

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
    video.addListener(_videoChanged);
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
    final token = scanGeneration;
    final revision = _recentRevision;
    try {
      final loaded = await widget.recentDeviceStore.load();
      if (!mounted || revision != _recentRevision) return;
      recentDevice = loaded;
      _recentReady = true;
      _recentStorageError = false;
      if (token == scanGeneration &&
          _foreground &&
          page == 0 &&
          !connecting &&
          !connected) {
        if (loaded != null && loaded.verifiedSerial != null) {
          unawaited(findRecent(loaded));
        } else if (widget.discovery is PassiveDeviceDiscovery) {
          unawaited(scan(firstLaunch: true));
        }
      }
    } catch (_) {
      if (!mounted || revision != _recentRevision) return;
      _recentStorageError = true;
      if (token == scanGeneration &&
          _foreground &&
          page == 0 &&
          !connecting &&
          !connected &&
          widget.discovery is PassiveDeviceDiscovery) {
        unawaited(scan(firstLaunch: true));
      }
    }
    refreshView();
  }

  void removeRecent() {
    if (finding) cancelFinding();
    if (recentDevice?.endpoint == session.endpoint) _cancelFailedRetry();
    _updateRecent(null);
  }

  void _updateRecent(RecentDevice? next) {
    final revision = ++_recentRevision;
    recentDevice = next;
    _recentReady = true;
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
        recentDevice?.serial == session.verifiedSerial &&
        !_recentStorageError) {
      return;
    }
    _updateRecent(
      RecentDevice(
        endpoint: target,
        nickname: nickname,
        serial: session.verifiedSerial,
      ),
    );
  }

  void refreshView() {
    if (mounted) setState(() {});
  }

  void _sessionChanged() {
    if (!mounted) return;
    if (!connected) unawaited(capture.finish());
    _syncReceipt();
    if (fullscreen && !connected) exitFullscreen();
    if (session.state == RobotConnectionState.connecting && !finding) {
      _enabledGeneration = session.connectionGeneration;
    }
    if (connected &&
        _lastVerifiedGeneration != session.connectionGeneration &&
        session.status?.online == true) {
      page = 0;
      _recover = session.verifiedSerial != null;
    }
    _rememberVerifiedDevice();
    if (session.state == RobotConnectionState.disconnected) _recover = false;
    if (_recover &&
        !finding &&
        session.state == RobotConnectionState.failed &&
        recentDevice != null) {
      _recover = false;
      final generation = session.connectionGeneration;
      scheduleMicrotask(() async {
        if (!mounted ||
            generation != session.connectionGeneration ||
            !_foreground ||
            recentDevice == null) {
          return;
        }
        final device = recentDevice!;
        await session.disconnect();
        if (mounted &&
            _foreground &&
            session.state == RobotConnectionState.disconnected &&
            recentDevice == device &&
            !scanning) {
          await findRecent(device);
        }
      });
    }
    if (resetVersion != session.inputResetVersion) {
      resetVersion = session.inputResetVersion;
      clearLocal();
    }
    if (fullscreen &&
        !session.canDrive &&
        (left != Offset.zero || right != Offset.zero || held.isNotEmpty)) {
      stop();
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
    _foreground = state == AppLifecycleState.resumed;
    _syncReceipt();
    if (!_foreground) unawaited(capture.finish());
    // Android's first immersive-mode confirmation briefly steals focus.
    // Freeze input immediately, but keep the visible video and session.
    if (_displayTransition && state == AppLifecycleState.inactive) {
      _lockFullscreenInput();
      return;
    }
    if (fullscreen && !_foreground) exitFullscreen();
    if (finding && !_foreground) cancelFinding();
    if (state == AppLifecycleState.resumed) {
      refreshView();
      unawaited(session.resume());
      if (_returningFromSettings) {
        _returningFromSettings = false;
        if (!connected &&
            !connecting &&
            !scanning &&
            !finding &&
            !_provisioning &&
            page == 0) {
          final known = recentDevice;
          if (known != null && known.verifiedSerial != null) {
            unawaited(findRecent(known));
          } else {
            unawaited(scan(firstLaunch: true));
          }
          return;
        }
      }
      return;
    }
    _restoringDisplay = null;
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
    video.removeListener(_videoChanged);
    capture.dispose();
    if (fullscreen) _setDisplay(false);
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

  static const _duckHotspotHost = '10.42.0.1';

  Future<void> connectHotspot() async {
    if (!_foreground ||
        !_recentReady ||
        connected ||
        connecting ||
        finding ||
        _provisioning) {
      return;
    }
    await connect(RobotEndpoint.parse(_duckHotspotHost), null, true);
  }

  Future<void> showChangeNetwork() async {
    stop();
    await showDialog<void>(
      context: context,
      animationStyle: MediaQuery.disableAnimationsOf(context)
          ? AnimationStyle.noAnimation
          : null,
      builder: (context) {
        final text = _routeStrings(context);
        return AlertDialog(
          scrollable: true,
          title: Text(text.changeNetwork),
          content: Text(text.changeNetworkHint),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(text.understood),
            ),
          ],
        );
      },
    );
  }

  Future<void> connectNearby(RobotEndpoint target) async {
    final native = reconfigurable[target];
    if (native == null) return connect(target);
    final name = native.name!;
    // A different advertised name may be a new duck. Require the selected
    // BLE device's own PIN handoff instead of trusting the address alone.
    if (widget.bleProvisioner != null &&
        (!_recentReady ||
            (recentDevice?.verifiedSerial != null &&
                recentDevice?.nickname != name))) {
      return _provision(
        native,
        duckLabel(name, candidates.indexOf(target) + 1),
      );
    }
    await connect(
      target,
      BleRobotIdentity(name: name, serial: recentDevice?.verifiedSerial),
    );
  }

  Future<void> connect([
    RobotEndpoint? selected,
    BleRobotIdentity? expected,
    bool hotspot = false,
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
    _recover = false;
    _hotspotAttempt = hotspot;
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
    final retrySetup = hotspot ? null : reconfigurable[target];
    await session.connect(
      target,
      expectedName: expected?.name,
      expectedSerial: hotspot ? recentDevice?.verifiedSerial : expected?.serial,
      singleAttempt: hotspot || target.host == _duckHotspotHost,
    );
    if (mounted &&
        retrySetup != null &&
        session.endpoint == target &&
        session.state == RobotConnectionState.failed &&
        !scanning &&
        !finding &&
        _foreground) {
      candidates = [target];
      refreshView();
    }
  }

  void editAddress(String _) {
    if (!scanning) ++scanGeneration;
    _cancelFailedRetry();
    _setupError = null;
    refreshView();
  }

  void _cancelFailedRetry() {
    if (session.state == RobotConnectionState.failed) {
      unawaited(session.cancelConnect());
    }
  }

  Future<void> openDiscoverySettings() async {
    try {
      _returningFromSettings = true;
      await AndroidDeviceDiscovery.openSettings(
        app: _scanNotice == _ScanNotice.permission,
      );
    } catch (_) {
      _returningFromSettings = false;
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(strings.openSettingsManually)));
    }
  }

  Future<void> scan({bool firstLaunch = false}) async {
    if (connecting) return;
    if (scanning) {
      cancelScan();
      return;
    }
    _cancelFailedRetry();
    failedSearch = false;
    final generation = ++scanGeneration;
    scanning = true;
    _scanNotice = null;
    candidates = const [];
    bleCandidates = const [];
    refreshView();
    await _discover(generation, automatic: firstLaunch);
    if (mounted && generation == scanGeneration) {
      if (firstLaunch && _scanNotice == _ScanNotice.permission) {
        _scanNotice = null;
      }
      scanning = false;
      refreshView();
    }
  }

  Future<void> _discover(int generation, {required bool automatic}) async {
    candidateNames = {};
    reconfigurable = {};
    try {
      final discovery = widget.discovery;
      if (discovery is ProvisionableDeviceDiscovery) {
        final result = automatic && discovery is PassiveDeviceDiscovery
            ? await discovery.scanAutomatically()
            : await discovery.scanRobots();
        if (!mounted || generation != scanGeneration) return;
        // An advertised address may belong to the previous Wi-Fi.
        // Keep the exact BLE handle even when LAN connection is offered.
        // A short name or duplicate address cannot identify the LAN peer.
        // In these cases require a BLE identity handoff instead.
        final ambiguous = <RobotEndpoint>{
          for (final robot in result)
            if (robot.native &&
                robot.endpoint != null &&
                (!robot.nameComplete ||
                    robot.name == null ||
                    !robot.connectable ||
                    result
                            .where((other) => other.endpoint == robot.endpoint)
                            .length !=
                        1))
              robot.endpoint!,
        };
        reconfigurable = {
          for (final robot in result)
            if (robot.native &&
                robot.endpoint != null &&
                !ambiguous.contains(robot.endpoint))
              robot.endpoint!: robot,
        };
        candidateNames = {
          for (final robot in result)
            if (robot.endpoint != null) robot.endpoint!: robot.name,
        };
        candidates = {
          for (final candidate in result)
            if (!ambiguous.contains(candidate.endpoint)) ?candidate.endpoint,
        }.toList();
        bleCandidates = result
            .where(
              (candidate) =>
                  candidate.endpoint == null ||
                  (candidate.native && ambiguous.contains(candidate.endpoint)),
            )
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
    }
  }

  void selectPage(int next) {
    if (next == page) return;
    stop();
    unawaited(capture.finish());
    page = next;
    refreshView();
  }

  double axis(LogicalKeyboardKey positive, LogicalKeyboardKey negative) =>
      (held.contains(positive) ? 1 : 0) - (held.contains(negative) ? 1 : 0);

  void input() {
    if (!_controlEnabled || !session.canDrive) return;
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
    } else if (key is KeyDownEvent &&
        !key.synthesized &&
        _controlEnabled &&
        session.canDrive) {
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
    if (!_controlEnabled) return;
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
    if (_controlEnabled) await session.perform(command);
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
  Widget build(BuildContext context) => fullscreen
      ? fullscreenPage()
      : AnnotatedRegion<SystemUiOverlayStyle>(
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
          child: SizedBox(
            height: 44,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(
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
                if (capture.notice != null) Flexible(child: captureNote()),
              ],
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
