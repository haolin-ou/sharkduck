import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'adaptive_robot_api.dart';
import 'app_strings.dart';
import 'robot_api.dart';

enum RobotConnectionState {
  disconnected,
  connecting,
  connected,
  reconnecting,
  suspended,
  failed,
}

enum RobotCapabilityState { idle, checking, available, missing, failed }

enum ControlAuthority { unavailable, available, local, physical, other }

enum CommandOutcome { accepted, rejected, unknown, unsupported }

enum ReleaseConfirmation { idle, pending, confirmed, unknown }

typedef RobotApiFactory = RobotApi Function(RobotEndpoint endpoint);

class RobotSession extends ChangeNotifier {
  RobotSession({
    RobotApiFactory? apiFactory,
    this.strings = AppStrings.zh,
    this.inputInterval = const Duration(milliseconds: 100),
    this.telemetryTimeout = const Duration(seconds: 3),
  }) : _apiFactory = apiFactory ?? AdaptiveRobotApi.new;

  AppStrings strings;
  final RobotApiFactory _apiFactory;
  final Duration inputInterval, telemetryTimeout;
  final Stopwatch _clock = Stopwatch()..start();
  final Random _random = Random.secure();

  RobotConnectionState state = RobotConnectionState.disconnected;
  RobotEndpoint? endpoint;
  String? _expectedName, _expectedSerial;
  // Keep one-shot targets out of retry and resume until an online peer has
  // supplied a stable serial. Different hotspots reuse the same address.
  bool _requiresSelection = false;
  RobotHello? hello;
  String? verifiedSerial;
  RobotStatus? status;
  RobotCapabilities capabilities = const RobotCapabilities();
  RobotCapabilityState capabilityState = RobotCapabilityState.idle;
  int? _verifiedGeneration;
  List<String> skills = const [];
  LocalizedAppMessage? _feedback;
  String? get feedback => _feedback?.call(strings);
  int inputResetVersion = 0;
  ReleaseConfirmation releaseConfirmation = ReleaseConfirmation.idle;
  int _connectionAttempts = 0,
      _receivedSamples = 0,
      _acceptedFrames = 0,
      _releaseFailures = 0;
  double? _lastWallTime;
  int? _lastStatusTick;
  int _releaseTicket = 0;
  Future<bool>? _pendingRelease;
  int? _pendingReleaseGeneration;
  Timer? _finiteAction;
  int? _lastSampleTick;
  Duration? _jointExpiry;

  RobotApi? _api;
  StreamSubscription<RobotStatus>? _statusStream;
  Timer? _statusTimer, _retryTimer, _inputTimer;
  _Gesture? _gesture;
  int _generation = 0, _sampleSequence = 0, _retryCount = 0;
  Duration? _sampleAt;
  Duration? _httpElapsed, _httpAt;
  Timer? _meterExpiry;

  // HTTP reads measure the complete status request. The API 40 status
  // snapshot is cached, so use only its independent robot.health RPC.
  bool get _meterOnline =>
      hasVerifiedConnection && status?.online == true && telemetryFresh;
  Duration? get _healthExpiry {
    final sample = _sampleAt;
    final data = status;
    if (sample == null ||
        data == null ||
        data.healthLatency == null ||
        data.healthAge.isNegative ||
        data.healthAge >= const Duration(seconds: 5)) {
      return null;
    }
    return sample + (const Duration(seconds: 5) - data.healthAge);
  }

  Duration? get requestLatency {
    if (!_meterOnline) return null;
    final httpAt = _httpAt;
    final healthExpiry = _healthExpiry;
    final elapsed = protocol == RobotProtocol.api40
        ? (healthExpiry != null && _clock.elapsed < healthExpiry
              ? status?.healthLatency
              : null)
        : (httpAt != null && _clock.elapsed - httpAt < telemetryTimeout
              ? _httpElapsed
              : null);
    return elapsed != null && !elapsed.isNegative ? elapsed : null;
  }

  double? get meterVoltage {
    if (!_meterOnline ||
        (protocol == RobotProtocol.api40
            ? requestLatency == null
            : !jointTelemetryFresh)) {
      return null;
    }
    final value = status?.batteryVolts;
    return value != null && value.isFinite && value > 0 && value < 100
        ? value
        : null;
  }

  // Expire values even if an open stream goes quiet. One local deadline
  // per session, independent of the existing network poll cadence.
  void _scheduleMeterExpiry({Duration? after}) {
    _meterExpiry?.cancel();
    final sample = _sampleAt;
    if (sample == null || !_meterOnline) return;
    final now = _clock.elapsed;
    final expiries = [
      sample + telemetryTimeout,
      if (protocol == RobotProtocol.api40)
        ?_healthExpiry
      else ...[
        ?_jointExpiry,
        if (_httpAt case final at?) at + telemetryTimeout,
      ],
    ].where((v) => v > now && (after == null || v > after));
    if (expiries.isEmpty) return;
    final next = expiries.reduce((a, b) => a < b ? a : b);
    _meterExpiry = Timer(next - now, () {
      _scheduleMeterExpiry(after: next);
      _notify();
    });
  }

  void _recordHttp(Duration start, RobotStatus result) {
    if (!result.online) {
      _httpElapsed = _httpAt = null;
      return;
    }
    final now = _clock.elapsed;
    _httpAt = now;
    _httpElapsed = now - start;
  }

  bool _polling = false, _asleep = false, _disposed = false;
  bool _actionPending = false;

  bool get telemetryFresh =>
      _sampleAt != null && _clock.elapsed - _sampleAt! < telemetryTimeout;

  RobotProtocol? get protocol => hello?.protocol;

  bool get actionPending => _actionPending;
  int get connectionGeneration => _generation;
  bool get hasVerifiedConnection =>
      state == RobotConnectionState.connected &&
      _verifiedGeneration == _generation;

  bool get jointTelemetryFresh {
    final sample = status;
    final expiry = _jointExpiry;
    return telemetryFresh &&
        sample?.jointStatusFresh == true &&
        sample?.servoSampleFresh == true &&
        expiry != null &&
        _clock.elapsed < expiry;
  }

  bool get _ownsOrCanControl =>
      authority == ControlAuthority.available ||
      authority == ControlAuthority.local;

  bool get _healthyMotion =>
      jointTelemetryFresh &&
      status?.mode == 'motion' &&
      status?.phase == 'control' &&
      status?.imuReady == true &&
      status?.torqueOffPending == false;

  bool get _readyPosture =>
      _healthyMotion && status?.homed == true && status?.torqueState == 'on';

  bool canPerform(RobotCommand command) =>
      !_actionPending &&
      capabilities.commands.contains(command) &&
      _ownsOrCanControl &&
      _commandGate(command);

  bool _commandGate(RobotCommand command) => switch (command) {
    RobotCommand.prepareHome =>
      _healthyMotion &&
          status?.policyEnabled == false &&
          status?.sitting == false,
    RobotCommand.stand => _readyPosture && status?.sitting == false,
    RobotCommand.relax => true,
  };

  ControlAuthority get authority {
    if (state != RobotConnectionState.connected ||
        !telemetryFresh ||
        status?.online != true ||
        (protocol == RobotProtocol.api40Bridge &&
            status?.controlFault == true)) {
      return ControlAuthority.unavailable;
    }
    if (status?.physicalGamepad == true) return ControlAuthority.physical;
    if (!capabilities.timedInput || status?.physicalGamepad != false) {
      return ControlAuthority.unavailable;
    }
    if (_gesture?.ownsInput == true) return ControlAuthority.local;
    if (status?.controlled == true) return ControlAuthority.other;
    return ControlAuthority.available;
  }

  bool get canDrive => !_actionPending && _ownsOrCanControl && _canMove;

  bool get _canMove =>
      _readyPosture &&
      status?.policyEnabled == true &&
      status?.sitting == false;

  bool get canRunSkills =>
      !_actionPending &&
      _ownsOrCanControl &&
      _readyPosture &&
      status?.policyEnabled == true &&
      status?.sitting != null;

  Future<void> connect(
    RobotEndpoint target, {
    String? expectedName,
    String? expectedSerial,
    bool singleAttempt = false,
  }) async {
    if (_disposed) return;
    _asleep = false;
    endpoint = target;
    _requiresSelection = singleAttempt;
    _expectedName = expectedName;
    _expectedSerial = expectedSerial;
    _retryCount = 0;
    await _connect(target, retry: false, singleAttempt: singleAttempt);
  }

  Future<void> retryConnection() async {
    final target = endpoint;
    if (target == null || state != RobotConnectionState.failed) return;
    _retryCount = 0;
    await _connect(target, retry: true);
  }

  Future<void> _connect(
    RobotEndpoint target, {
    required bool retry,
    bool singleAttempt = false,
  }) async {
    final generation = ++_generation;
    final old = _api;
    _api = null;
    _stopMonitoring();
    final release = stopInput();
    unawaited(release.whenComplete(() => old?.close()));

    _sampleAt = null;
    _sampleSequence = 0;
    _lastStatusTick = null;
    _lastWallTime = null;
    _lastSampleTick = null;
    _jointExpiry = null;
    releaseConfirmation = ReleaseConfirmation.idle;
    _connectionAttempts++;
    verifiedSerial = null;
    status = null;
    hello = null;
    capabilities = const RobotCapabilities();
    capabilityState = RobotCapabilityState.idle;
    skills = const [];
    _feedback = null;
    state = retry
        ? RobotConnectionState.reconnecting
        : RobotConnectionState.connecting;
    final api = _apiFactory(target);
    _api = api;
    _notify();

    try {
      final identity = await api.connect();
      if (!_current(generation, api)) return;
      final name = _expectedName;
      RobotHello? native = identity.protocol == RobotProtocol.api40
          ? identity
          : null;
      if (name != null || _expectedSerial != null) {
        if (identity.protocol == RobotProtocol.mobileV340 ||
            (identity.protocol == RobotProtocol.api40Bridge &&
                api is! AdaptiveRobotApi)) {
          throw const RobotException(RobotFailure.identityMismatch);
        }
        native =
            identity.protocol == RobotProtocol.api40Bridge &&
                api is AdaptiveRobotApi
            ? await api.verifyNativeIdentity()
            : identity;
        if (!_current(generation, api)) return;
        final serial = _expectedSerial;
        if (native.protocol != RobotProtocol.api40 ||
            (name != null && native.hostname != name) ||
            (serial != null && native.serial != serial)) {
          throw const RobotException(RobotFailure.identityMismatch);
        }
      } else if (identity.protocol == RobotProtocol.api40Bridge &&
          api is AdaptiveRobotApi) {
        // A manually selected bridge can still work without native discovery.
        try {
          native = await api.verifyNativeIdentity();
        } catch (_) {}
        if (!_current(generation, api)) return;
      }
      final started = _clock.elapsed;
      final snapshot = await api.readStatus();
      if (!_current(generation, api)) return;
      if (singleAttempt && !snapshot.online) {
        throw const RobotException(RobotFailure.unavailable);
      }
      verifiedSerial = usableSerial(native?.serial);
      _expectedSerial ??= verifiedSerial;
      if (verifiedSerial != null) _requiresSelection = false;
      hello = identity;
      if (identity.protocol != RobotProtocol.api40) {
        _recordHttp(started, snapshot);
      }
      _verifiedGeneration = generation;
      capabilityState = RobotCapabilityState.checking;
      state = RobotConnectionState.connected;
      _retryCount = 0;
      _applyStatus(snapshot);
      _watch(generation, api);
      unawaited(_readExtras(generation, api));
    } catch (error) {
      if (!_current(generation, api)) return;
      _loseConnection(
        generation,
        api,
        _failureLabel(error),
        retry:
            !singleAttempt &&
            (error is! RobotException ||
                error.kind != RobotFailure.identityMismatch),
      );
    }
  }

  Future<void> cancelConnect() => disconnect();

  Future<void> disconnect() async {
    endpoint = null;
    _expectedName = _expectedSerial = null;
    await _detach(RobotConnectionState.disconnected);
  }

  Future<void> suspend() async {
    if (_asleep || _disposed) return;
    _asleep = true;
    if (_requiresSelection) endpoint = null;
    await _detach(RobotConnectionState.suspended);
  }

  Future<void> resume() async {
    if (!_asleep || _disposed) return;
    _asleep = false;
    final target = endpoint;
    if (target != null) {
      _retryCount = 0;
      await _connect(target, retry: true);
    } else {
      state = RobotConnectionState.disconnected;
      _notify();
    }
  }

  Future<void> _detach(RobotConnectionState next) async {
    ++_generation;
    final api = _api;
    _api = null;
    _stopMonitoring();
    final release = stopInput();
    _sampleAt = null;
    status = null;
    hello = null;
    capabilities = const RobotCapabilities();
    capabilityState = RobotCapabilityState.idle;
    skills = const [];
    _feedback = null;
    state = next;
    _notify();
    await release;
    api?.close();
  }

  Future<void> retryCapabilities() async {
    final api = _api;
    if (api == null ||
        !hasVerifiedConnection ||
        capabilityState != RobotCapabilityState.failed) {
      return;
    }
    capabilityState = RobotCapabilityState.checking;
    _notify();
    await _readCapabilities(_generation, api);
  }

  Future<void> _readCapabilities(int generation, RobotApi api) async {
    if (!_current(generation, api)) return;
    try {
      final supported = await api.readCapabilities();
      if (!_current(generation, api)) return;
      capabilities = supported;
      capabilityState = supported.adapterPresent
          ? RobotCapabilityState.available
          : RobotCapabilityState.missing;
    } catch (_) {
      if (!_current(generation, api)) return;
      capabilities = const RobotCapabilities();
      capabilityState = RobotCapabilityState.failed;
    }
    _notify();
  }

  Future<void> _readExtras(int generation, RobotApi api) async {
    await _readCapabilities(generation, api);
    if (!_current(generation, api)) return;
    try {
      final available = await api.readSkills();
      if (!_current(generation, api)) return;
      skills = available;
      _notify();
    } catch (_) {
      // The status and control connection can remain usable without a catalog.
    }
  }

  void _watch(int generation, RobotApi api) {
    _statusStream = api.watchStatus().listen(
      (sample) {
        if (_current(generation, api)) _applyStatus(sample);
      },
      onError: (Object _, StackTrace _) {
        // Snapshot polling keeps the session usable if the SSE route closes.
      },
    );
    final interval = Duration(
      milliseconds: max(100, min(900, telemetryTimeout.inMilliseconds ~/ 3)),
    );
    _statusTimer = Timer.periodic(
      interval,
      (_) => unawaited(_poll(generation, api)),
    );
  }

  Future<void> _poll(int generation, RobotApi api) async {
    if (!_current(generation, api)) return;
    if (!telemetryFresh) {
      _loseConnection(generation, api, (strings) => strings.telemetryLost);
      return;
    }
    if (_polling) return;
    _polling = true;
    final startedAt = _sampleSequence;
    final started = _clock.elapsed;
    try {
      final sample = await api.readStatus();
      if (!_current(generation, api)) return;
      if (protocol != RobotProtocol.api40) _recordHttp(started, sample);
      final beforeApply = _sampleSequence;
      if (sample.statusTickMs != null ||
          sample.timestamp != null ||
          startedAt == _sampleSequence) {
        _applyStatus(sample);
      }
      if (_sampleSequence == beforeApply && protocol != RobotProtocol.api40) {
        _scheduleMeterExpiry();
        _notify();
      }
    } on RobotException catch (error) {
      if (_current(generation, api)) _clearHttp();
      if (_current(generation, api) &&
          (error.kind == RobotFailure.unauthorized || !telemetryFresh)) {
        _loseConnection(generation, api, _failureLabel(error));
      }
    } catch (_) {
      if (_current(generation, api)) _clearHttp();
      if (_current(generation, api) && !telemetryFresh) {
        _loseConnection(generation, api, (strings) => strings.robotUnreachable);
      }
    } finally {
      if (_current(generation, api)) _polling = false;
    }
  }

  void _clearHttp() {
    if (_httpAt == null) return;
    _httpAt = _httpElapsed = null;
    _notify();
  }

  void _applyStatus(RobotStatus sample) {
    final old = status;
    final nextStatusTick = sample.statusTickMs;
    if (nextStatusTick != null) {
      if (_lastStatusTick != null && nextStatusTick <= _lastStatusTick!) return;
      _lastStatusTick = nextStatusTick;
    } else if (_lastStatusTick != null) {
      // V340 wall-clock values do not identify a frame in the extended stream.
      return;
    } else if (sample.timestamp != null) {
      if (_lastWallTime != null && sample.timestamp! < _lastWallTime!) return;
      _lastWallTime = sample.timestamp;
    }
    final arrived = _clock.elapsed;
    final priorTick = _lastSampleTick;
    final nextTick = sample.sampleTickMs;
    var age = sample.sampleAgeMs;
    if (nextStatusTick != null && nextTick != null) {
      final measured = nextStatusTick - nextTick;
      if (measured >= 0) age = max(age ?? 0, measured.toDouble());
    }
    if (priorTick != null && (nextTick == null || nextTick < priorTick)) {
      _jointExpiry = null;
    } else if (age == null ||
        age < 0 ||
        age >= 500 ||
        !sample.servoSampleFresh ||
        !sample.jointStatusFresh) {
      _jointExpiry = null;
    } else if (nextTick == null || priorTick == null || nextTick > priorTick) {
      _jointExpiry = arrived + Duration(milliseconds: (500 - age).floor());
    }
    if (nextTick != null && (priorTick == null || nextTick > priorTick)) {
      _lastSampleTick = nextTick;
    }
    status = sample;
    _sampleAt = arrived;
    if (!sample.online) _httpAt = _httpElapsed = null;
    _scheduleMeterExpiry();
    _sampleSequence++;
    _receivedSamples++;
    if ((sample.physicalGamepad == true && old?.physicalGamepad != true) ||
        (!sample.online && old?.online == true) ||
        (sample.controlled == true &&
            _gesture != null &&
            !_gesture!.ownsInput &&
            !_gesture!.busy)) {
      unawaited(stopInput());
    }
    _notify();
  }

  void _loseConnection(
    int generation,
    RobotApi api,
    LocalizedAppMessage message, {
    bool retry = true,
  }) {
    if (!_current(generation, api)) return;
    ++_generation;
    _api = null;
    _stopMonitoring();
    final release = stopInput();
    unawaited(release.whenComplete(api.close));
    if (_requiresSelection) endpoint = null;
    state = RobotConnectionState.failed;
    capabilityState = RobotCapabilityState.idle;
    _feedback = message;
    _sampleAt = null;
    _notify();

    final target = endpoint;
    if (!retry || target == null || _asleep) return;
    final delay = Duration(
      milliseconds: min(4000, 700 * (1 << min(3, _retryCount++))),
    );
    final retryGeneration = _generation;
    _retryTimer = Timer(delay, () {
      if (!_disposed &&
          !_asleep &&
          _generation == retryGeneration &&
          endpoint == target) {
        unawaited(_connect(target, retry: true));
      }
    });
  }

  void _stopMonitoring() {
    _meterExpiry?.cancel();
    _httpAt = _httpElapsed = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    _statusTimer?.cancel();
    _statusTimer = null;
    final stream = _statusStream;
    _statusStream = null;
    if (stream != null) unawaited(stream.cancel().catchError((Object _) {}));
    _polling = false;
  }

  bool _current(int generation, RobotApi api) =>
      !_disposed &&
      !_asleep &&
      generation == _generation &&
      identical(api, _api);

  void setInput(InputFrame frame) {
    if (frame.isNeutral) {
      if (_gesture != null && !_actionPending) {
        unawaited(stopInput(resetGestures: false));
      }
      return;
    }
    final api = _api;
    if (api == null || !canDrive) return;

    final active = _gesture;
    if (active != null) {
      active.frame = frame;
      return;
    }
    final next = _newGesture(api);
    _gesture = next;
    next.frame = frame;
    _inputTimer = Timer.periodic(inputInterval, (_) => unawaited(_tick(next)));
    unawaited(_tick(next));
  }

  Future<void> _tick(_Gesture gesture) async {
    if (_gesture != gesture || gesture.busy) return;
    if (!canDrive) {
      await stopInput();
      return;
    }
    gesture.busy = true;
    try {
      final permit = await _obtainPermit(gesture);
      if (_gesture != gesture || permit == null || !canDrive) return;
      final reply = await gesture.api.timedFrame(
        gesture.id,
        ++gesture.sequence,
        permit,
        gesture.frame,
        cancellation: gesture.cancellation,
      );
      if (_gesture != gesture) return;
      if (!reply.accepted ||
          reply.permit == null ||
          reply.ownsInput != true ||
          reply.inputActive != true) {
        await _rejectInput(gesture);
        return;
      }
      gesture.permit = reply.permit;
      gesture.ownsInput = true;
      _acceptedFrames++;
      _notify();
    } catch (_) {
      if (_gesture == gesture) await _rejectInput(gesture);
    } finally {
      gesture.busy = false;
    }
  }

  Future<String?> _obtainPermit(_Gesture gesture) async {
    if (gesture.permit != null) return gesture.permit;
    final reply = await gesture.api.arm(
      gesture.id,
      ++gesture.sequence,
      cancellation: gesture.cancellation,
    );
    if (_gesture != gesture) return null;
    if (!reply.accepted || reply.permit == null) {
      await _rejectInput(gesture);
      return null;
    }
    gesture.permit = reply.permit;
    return reply.permit;
  }

  Future<void> _rejectInput(_Gesture gesture) async {
    if (_gesture != gesture) return;
    _feedback = (strings) => strings.inputStopped;
    await stopInput();
  }

  Future<void> stopInput({bool resetGestures = true}) async {
    await _stopInput(resetGestures: resetGestures);
  }

  Future<bool> _stopInput({bool resetGestures = true}) {
    final gesture = _gesture;
    _gesture = null;
    _actionPending = false;
    _inputTimer?.cancel();
    _inputTimer = null;
    _finiteAction?.cancel();
    _finiteAction = null;
    if (resetGestures) inputResetVersion++;
    if (gesture == null) {
      _notify();
      return _pendingReleaseGeneration == _generation && _pendingRelease != null
          ? _pendingRelease!
          : Future.value(true);
    }

    gesture.cancellation.cancel();
    final releaseSequence = ++gesture.sequence;
    final ticket = ++_releaseTicket;
    final release = _release(gesture, releaseSequence, ticket);
    if (gesture.generation == _generation) {
      releaseConfirmation = ReleaseConfirmation.pending;
      _pendingReleaseGeneration = _generation;
      _pendingRelease = release;
    }
    _notify();
    return release;
  }

  Future<bool> _release(_Gesture gesture, int sequence, int ticket) async {
    var confirmed = false;
    try {
      final reply = await gesture.api.timedRelease(gesture.id, sequence);
      confirmed = reply.accepted && reply.ownsInput == false;
    } catch (_) {
      // The device owns the expiry deadline if the local route disappeared.
    }
    if (!confirmed) _releaseFailures++;
    if (_generation == gesture.generation && ticket == _releaseTicket) {
      releaseConfirmation = confirmed
          ? ReleaseConfirmation.confirmed
          : ReleaseConfirmation.unknown;
      _pendingReleaseGeneration = null;
      _pendingRelease = null;
      _notify();
    }
    return confirmed;
  }

  Future<CommandOutcome> perform(RobotCommand command) {
    if (!capabilities.commands.contains(command)) {
      return Future.value(CommandOutcome.unsupported);
    }
    return _discrete(
      () => _commandGate(command),
      (gesture, permit) => gesture.api.perform(
        gesture.id,
        ++gesture.sequence,
        permit,
        command,
        cancellation: gesture.cancellation,
      ),
    );
  }

  Future<CommandOutcome> playSkill(String skill) {
    if (!skills.contains(skill)) {
      return Future.value(CommandOutcome.unsupported);
    }
    return _discrete(
      () =>
          _readyPosture &&
          status?.policyEnabled == true &&
          status?.sitting != null,
      (gesture, permit) => gesture.api.timedSkill(
        gesture.id,
        ++gesture.sequence,
        permit,
        skill,
        cancellation: gesture.cancellation,
      ),
    );
  }

  Future<CommandOutcome> pulse(InputFrame frame) => _discrete(
    () => _canMove,
    (gesture, permit) => gesture.api.timedFrame(
      gesture.id,
      ++gesture.sequence,
      permit,
      frame,
      cancellation: gesture.cancellation,
    ),
  );

  Future<CommandOutcome> _discrete(
    bool Function() isReady,
    Future<ControlReply> Function(_Gesture gesture, String permit) send,
  ) async {
    final api = _api;
    if (api == null || _actionPending || !_ownsOrCanControl || !isReady()) {
      return CommandOutcome.rejected;
    }
    final generation = _generation;
    final release = _stopInput();
    final gesture = _newGesture(api);
    _gesture = gesture;
    _actionPending = true;
    _notify();
    bool submitted = false;
    bool finiteActionRunning = false;
    var outcome = CommandOutcome.rejected;
    try {
      if (!await release) {
        return outcome;
      }
      if (!_validAction(generation, api, gesture) || !isReady()) return outcome;
      final permit = await _obtainPermit(gesture);
      if (permit == null ||
          !_validAction(generation, api, gesture) ||
          !isReady()) {
        return outcome;
      }
      submitted = true;
      final acknowledgement = await send(gesture, permit);
      if (!_validAction(generation, api, gesture)) {
        return CommandOutcome.unknown;
      }
      outcome = acknowledgement.unknown
          ? CommandOutcome.unknown
          : acknowledgement.accepted
          ? CommandOutcome.accepted
          : CommandOutcome.rejected;
      final hold = acknowledgement.holdMs;
      if (outcome == CommandOutcome.accepted &&
          acknowledgement.ownsInput == true &&
          hold != null &&
          hold > 0 &&
          hold <= 10000) {
        finiteActionRunning = true;
        gesture.ownsInput = true;
        _finiteAction = Timer(Duration(milliseconds: hold + 300), () {
          if (_gesture == gesture) unawaited(stopInput(resetGestures: false));
        });
      }
    } on RobotException catch (error) {
      outcome = submitted && error.kind != RobotFailure.rejected
          ? CommandOutcome.unknown
          : CommandOutcome.rejected;
    } catch (_) {
      if (submitted) outcome = CommandOutcome.unknown;
    } finally {
      if (_gesture == gesture) {
        _feedback = (strings) => switch (outcome) {
          CommandOutcome.accepted => strings.commandAccepted,
          CommandOutcome.unknown => strings.commandUnknown,
          _ => strings.commandUnconfirmed,
        };
        if (finiteActionRunning) {
          _notify();
        } else {
          await stopInput(resetGestures: false);
        }
      }
    }
    return _generation == generation
        ? outcome
        : submitted
        ? CommandOutcome.unknown
        : CommandOutcome.rejected;
  }

  bool _validAction(int generation, RobotApi api, _Gesture gesture) =>
      _current(generation, api) &&
      _gesture == gesture &&
      telemetryFresh &&
      status?.online == true &&
      status?.physicalGamepad == false;

  _Gesture _newGesture(RobotApi api) {
    final id = List.generate(
      16,
      (_) => _random.nextInt(256),
    ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
    return _Gesture(api, id, _generation);
  }

  String get _diagnosticConnection => switch (state) {
    RobotConnectionState.disconnected => strings.disconnected,
    RobotConnectionState.connecting => strings.connecting,
    RobotConnectionState.connected => strings.connected,
    RobotConnectionState.reconnecting => strings.reconnecting,
    RobotConnectionState.suspended => strings.connectionPaused,
    RobotConnectionState.failed => strings.connectionFailed,
  };

  String get authorityLabel => switch (authority) {
    ControlAuthority.available => strings.controlAvailable,
    ControlAuthority.local => strings.localControl,
    ControlAuthority.physical => strings.physicalPriority,
    ControlAuthority.other => strings.otherSession,
    ControlAuthority.unavailable => strings.controlUnavailable,
  };

  String get _diagnosticProtocol => switch (protocol) {
    RobotProtocol.api40 => strings.api40ReadOnlyBadge,
    RobotProtocol.api40Bridge when capabilities.timedInput => 'API 40 · v1',
    _ => capabilities.timedInput ? 'v1' : strings.unavailable,
  };

  String sanitizedDiagnostics() => [
    'SharkDuck Android',
    '${strings.connectionState} $_diagnosticConnection',
    '${strings.telemetry} ${telemetryFresh ? strings.telemetryReceived : strings.telemetryStale}',
    '${strings.authority} $authorityLabel',
    '${strings.controlProtocol} $_diagnosticProtocol',
    '${strings.connectionAttempts} $_connectionAttempts',
    '${strings.samplesReceived} $_receivedSamples',
    '${strings.inputFramesReceived} $_acceptedFrames',
    '${strings.unconfirmedReleases} $_releaseFailures',
  ].join('\n');

  LocalizedAppMessage _failureLabel(Object error) => error is RobotException
      ? RobotException(error.kind).localizedLabel
      : (strings) => strings.robotUnreachable;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    ++_generation;
    _stopMonitoring();
    final api = _api;
    _api = null;
    unawaited(stopInput().whenComplete(() => api?.close()));
    super.dispose();
  }
}

class _Gesture {
  _Gesture(this.api, this.id, this.generation);

  final RobotApi api;
  final String id;
  final int generation;
  InputFrame frame = InputFrame.neutral;
  int sequence = 0;
  final cancellation = InputCancellation();
  String? permit;
  bool busy = false, ownsInput = false;
}
