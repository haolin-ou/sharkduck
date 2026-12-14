import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'lan_webrtc.dart';
import 'robot_api.dart';

const nativeApi40 = 40;

abstract interface class Api40Link {
  Stream<JsonMap> get packets;
  Future<JsonMap> open(RobotEndpoint endpoint);
  Future<void> send(JsonMap request);
  Future<void> close();
}

class WebRtcApi40Link implements Api40Link {
  final _packets = StreamController<JsonMap>.broadcast();
  final _opened = Completer<JsonMap>();
  LanWebRtc? _peer;
  RTCDataChannel? _channel;
  JsonMap _producer = const {};
  bool _closed = false;

  @override
  Stream<JsonMap> get packets => _packets.stream;

  @override
  Future<JsonMap> open(RobotEndpoint endpoint) {
    if (_closed) {
      return Future.error(const RobotException(RobotFailure.closed));
    }
    final peer = LanWebRtc(
      apiVersion: nativeApi40,
      receiveMedia: false,
      onProducer: (value) => _producer = value,
      onDataChannel: _attach,
      onFailure: (failure) => _fail(
        RobotException(
          failure == LanPeerFailure.incompatible
              ? RobotFailure.invalidResponse
              : RobotFailure.unavailable,
        ),
      ),
    );
    _peer = peer;
    unawaited(peer.start(endpoint));
    return _opened.future;
  }

  void _attach(RTCDataChannel channel) {
    if (_closed || _channel != null || channel.label != 'control') return;
    _channel = channel;
    channel.onMessage = (packet) {
      if (_closed || packet.isBinary || packet.text.length > 262144) return;
      try {
        final value = asMap(jsonDecode(packet.text));
        if (value != null) _packets.add(value);
      } on FormatException {
        // An invalid event cannot affect the current readback.
      }
    };
    channel.onDataChannelState = _state;
    final state = channel.state;
    if (state != null) _state(state);
  }

  void _state(RTCDataChannelState state) {
    if (_closed) return;
    if (state == RTCDataChannelState.RTCDataChannelOpen) {
      if (!_opened.isCompleted) _opened.complete(_producer);
    } else if (state == RTCDataChannelState.RTCDataChannelClosed) {
      _fail(const RobotException(RobotFailure.unavailable));
    }
  }

  void _fail(RobotException error) {
    if (_closed) return;
    if (!_opened.isCompleted) _opened.completeError(error);
    unawaited(close());
  }

  @override
  Future<void> send(JsonMap request) async {
    final channel = _channel;
    if (_closed || channel == null) {
      throw const RobotException(RobotFailure.closed);
    }
    await channel.send(RTCDataChannelMessage(jsonEncode(request)));
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    if (_peer != null && !_opened.isCompleted) {
      _opened.completeError(const RobotException(RobotFailure.closed));
    }
    final channel = _channel;
    if (channel != null) {
      channel.onMessage = null;
      channel.onDataChannelState = null;
    }
    unawaited(_packets.close());
    await _peer?.close();
  }
}

/// The stock API 40 link carries only these verified reads. Movement uses the guarded bridge.
class Api40Session {
  Api40Session(this.endpoint, {Api40Link? link})
    : _link = link ?? WebRtcApi40Link();

  final RobotEndpoint endpoint;
  final Api40Link _link;
  final _clock = Stopwatch()..start();
  final _statuses = StreamController<RobotStatus>.broadcast();
  final _first = Completer<RobotStatus?>();
  final _pending = <int, Completer<JsonMap>>{};
  StreamSubscription<JsonMap>? _packets;
  Timer? _summaryTimer;
  JsonMap? _policies, _health;
  Duration? _summaryAt, _receivedAt, _healthAt, _healthLatency;
  Future<void>? _summary;
  RobotStatus? _latest;
  String? _hostname, _version;
  int _requestId = 0;
  int? _lastTick;
  bool _closed = false, _subscribed = false;

  Future<RobotHello> connect() async {
    try {
      return await _handshake().timeout(const Duration(seconds: 8));
    } on TimeoutException {
      unawaited(close());
      throw const RobotException(RobotFailure.timeout);
    } catch (_) {
      unawaited(close());
      rethrow;
    }
  }

  Future<RobotHello> _handshake() async {
    _packets = _link.packets.listen(
      _receive,
      onError: (Object _) => unawaited(close()),
      onDone: () => unawaited(close()),
    );
    final producer = await _link.open(endpoint);
    final version = producer['api_version'];
    if (version != nativeApi40 && version != nativeApi40.toString()) {
      throw const RobotException(RobotFailure.invalidResponse);
    }
    _hostname = safeString(producer['name'])?.trim();
    if (_hostname == null || _hostname!.isEmpty) {
      throw const RobotException(RobotFailure.invalidResponse);
    }
    try {
      final hello = await _request('hello', {'api_version': nativeApi40});
      if (hello['api_version'] != nativeApi40) {
        throw const RobotException(RobotFailure.invalidResponse);
      }
      _version = safeString(hello['daemon_version']);
    } on _Api40ReadFailure catch (error) {
      if (!error.updaterUnavailable) rethrow;
      // Stock mediad routes hello to optional updaterd, even on robots
      // which publish directly from robotd and do not run the updater.
      // The producer already identified API 40. Require real robotd
      // health as well as the subscription and its first state below.
      final health = await _request('robot.health', const {});
      if (health['healthy'] is! bool) {
        throw const RobotException(RobotFailure.invalidResponse);
      }
    }
    _subscribed = true;
    final receipt = await _request('robot.subscribe', {'hz': 5});
    if (receipt['accepted'] != true) {
      throw const RobotException(RobotFailure.invalidResponse);
    }
    if (await _first.future == null || _closed) {
      throw const RobotException(RobotFailure.closed);
    }
    unawaited(_readSummary());
    _summaryTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => unawaited(_readSummary()),
    );
    return RobotHello(
      hostname: _hostname!,
      serial:
          producer['serial'] is String &&
              safeString(producer['serial']) == producer['serial']
          ? producer['serial'] as String
          : null,
      version: _version ?? 'API 40',
      setupHotspot: false,
      protocol: RobotProtocol.api40,
    );
  }

  Future<RobotStatus> readStatus() async {
    final latest = _latest;
    final receivedAt = _receivedAt;
    if (_closed ||
        latest == null ||
        receivedAt == null ||
        _clock.elapsed - receivedAt >= const Duration(seconds: 2)) {
      throw const RobotException(RobotFailure.unavailable);
    }
    return latest;
  }

  Stream<RobotStatus> watchStatus() => _statuses.stream;

  Future<List<String>> readSkills() async {
    await _readSummary();
    final skills = _policies?['skills'];
    if (skills is! List) return const [];
    return skills.map(safeString).whereType<String>().toList(growable: false);
  }

  Future<void> _readSummary() => _summary ??= _fetchSummary().whenComplete(() {
    _summary = null;
  });

  Future<void> _fetchSummary() async {
    if (_closed) return;
    final started = _clock.elapsed;
    final rows = await Future.wait<JsonMap?>([
      _optionalRead('robot.health').then((health) {
        if (!_closed) {
          _health = health;
          _healthAt = health == null ? null : _clock.elapsed;
          _healthLatency = health == null ? null : _healthAt! - started;
        }
        return health;
      }),
      _optionalRead('robot.policies'),
    ]);
    if (_closed) return;
    _policies = rows[1];
    _summaryAt = _clock.elapsed;
  }

  Future<JsonMap?> _optionalRead(String method) async {
    try {
      return await _request(method, const {});
    } catch (_) {
      return null;
    }
  }

  Future<JsonMap> _request(String method, JsonMap params) async {
    if (_closed) throw const RobotException(RobotFailure.closed);
    final id = ++_requestId;
    final response = Completer<JsonMap>();
    _pending[id] = response;
    try {
      unawaited(
        Future<void>.sync(
          () => _link.send({
            'jsonrpc': '2.0',
            'id': id,
            'method': method,
            'params': params,
          }),
        ).catchError((Object error, StackTrace trace) {
          if (!response.isCompleted) response.completeError(error, trace);
        }),
      );
      return await response.future.timeout(const Duration(seconds: 2));
    } on TimeoutException {
      throw const RobotException(RobotFailure.timeout);
    } finally {
      _pending.remove(id);
    }
  }

  void _receive(JsonMap packet) {
    if (_closed || packet['jsonrpc'] != '2.0') return;
    final reply = _pending[packet['id']];
    if (reply != null && !reply.isCompleted) {
      final data = asMap(packet['result']);
      final error = asMap(packet['error']);
      if (error != null && !packet.containsKey('result')) {
        final message = error['message'];
        reply.completeError(
          _Api40ReadFailure(
            updaterUnavailable:
                error['code'] == -32603 &&
                message is String &&
                message.startsWith('Updater is not answering:'),
          ),
        );
      } else if (data == null || packet.containsKey('error')) {
        reply.completeError(const RobotException(RobotFailure.invalidResponse));
      } else {
        reply.complete(data);
      }
      return;
    }
    if (packet['id'] != null ||
        !_subscribed ||
        packet['method'] != 'robot.state') {
      return;
    }
    final data = asMap(packet['params']);
    final time = finiteDouble(data?['t']);
    if (data == null ||
        time == null ||
        time < 0 ||
        time > 1000000000 ||
        asBool(asMap(data['safety'])?['fallen']) == null) {
      return;
    }
    final tick = (time * 1000).round();
    if (_lastTick != null && tick <= _lastTick!) return;
    final now = _clock.elapsed;
    final summaryAt = _summaryAt;
    final summaryFresh =
        summaryAt != null && now - summaryAt < const Duration(seconds: 5);
    final healthAt = _healthAt;
    final healthAge = healthAt == null ? null : now - healthAt;
    final healthFresh =
        healthAge != null && healthAge < const Duration(seconds: 5);
    final status = projectApi40Status(
      data,
      stateTickMs: tick,
      hostname: _hostname!,
      firmware: _version,
      health: healthFresh ? _health : null,
      healthLatency: healthFresh ? _healthLatency : null,
      healthAge: healthAge ?? Duration.zero,
      policies: summaryFresh ? _policies : null,
    );
    _lastTick = tick;
    _latest = status;
    _receivedAt = now;
    if (!_first.isCompleted) _first.complete(status);
    _statuses.add(status);
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _summaryTimer?.cancel();
    if (!_first.isCompleted) _first.complete(null);
    for (final reply in _pending.values) {
      if (!reply.isCompleted) {
        reply.completeError(const RobotException(RobotFailure.closed));
      }
    }
    _pending.clear();
    final subscription = _packets;
    if (subscription != null) unawaited(subscription.cancel());
    unawaited(_statuses.close());
    await _link.close();
  }
}

class _Api40ReadFailure extends RobotException {
  const _Api40ReadFailure({required this.updaterUnavailable})
    : super(RobotFailure.invalidResponse);

  final bool updaterUnavailable;
}

RobotStatus projectApi40Status(
  JsonMap data, {
  required int stateTickMs,
  required String hostname,
  String? firmware,
  JsonMap? health,
  Duration? healthLatency,
  Duration healthAge = Duration.zero,
  JsonMap? policies,
}) {
  final source = data['joints'];
  final joints = <JointReading>[];
  if (source is List && source.length == _jointNames.length) {
    for (final (index, name) in _jointNames.indexed) {
      final radians = finiteDouble(source[index]);
      joints.add(
        JointReading(
          id: index + 1,
          name: name,
          angleDegrees: radians == null ? null : radians * 180 / math.pi,
        ),
      );
    }
  }
  final imu = asMap(health?['imu']);
  final imuReady = imu?['frozen'] == true ? false : asBool(imu?['ready']);
  final (roll, pitch) = imuReady == false
      ? (null, null)
      : _orientation(asMap(data['imu'])?['quat']);
  return RobotStatus(
    online: true,
    hostname: hostname,
    firmware: firmware,
    mode: safeString(policies?['mode']),
    healthLatency: healthLatency,
    healthAge: healthAge,
    batteryVolts: finiteDouble(asMap(health?['battery'])?['volts']),
    hottestServo: finiteDouble(asMap(health?['motors'])?['max_c']),
    cpuTemperature: finiteDouble(health?['cpu_temp_c']),
    imuReady: imuReady,
    homed: asBool(policies?['homed']),
    sitting: asBool(policies?['sitting']),
    fallen: asBool(asMap(data['safety'])?['fallen']),
    policyEnabled: asBool(policies?['enabled']),
    statusTickMs: stateTickMs,
    rollDegrees: roll,
    pitchDegrees: pitch,
    joints: List.unmodifiable(joints),
  );
}

(double?, double?) _orientation(Object? raw) {
  if (raw is! List || raw.length != 4) return (null, null);
  final values = raw.map(finiteDouble).toList(growable: false);
  if (values.any((value) => value == null || value.abs() > 1.1)) {
    return (null, null);
  }
  final length = math.sqrt(values.fold<double>(0, (sum, x) => sum + x! * x));
  if (length < 0.9 || length > 1.1) return (null, null);
  final [w, x, y, z] = values.map((value) => value! / length).toList();
  final roll = math.atan2(2 * (w * x + y * z), 1 - 2 * (x * x + y * y));
  final pitch = math.asin((2 * (w * y - z * x)).clamp(-1, 1));
  return (roll * 180 / math.pi, pitch * 180 / math.pi);
}

// API 40's JOINT_NAMES order; these indexes are not servo bus IDs.
const _jointNames = [
  'left_hip_yaw',
  'left_hip_roll',
  'left_hip_pitch',
  'left_knee',
  'left_ankle',
  'neck_pitch',
  'head_pitch',
  'head_yaw',
  'head_roll',
  'mouth',
  'right_hip_yaw',
  'right_hip_roll',
  'right_hip_pitch',
  'right_knee',
  'right_ankle',
];
