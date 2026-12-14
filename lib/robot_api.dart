import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'app_strings.dart';

typedef JsonMap = Map<String, Object?>;

class RobotEndpoint {
  const RobotEndpoint._(this.host, this.port);

  final String host;
  final int port;

  static RobotEndpoint parse(
    String input, {
    AppStrings strings = AppStrings.zh,
  }) {
    final text = input.trim();
    final uri = Uri.tryParse(text.contains('://') ? text : 'http://$text');
    if (uri == null ||
        uri.scheme != 'http' ||
        uri.userInfo.isNotEmpty ||
        (uri.path.isNotEmpty && uri.path != '/') ||
        uri.hasQuery ||
        uri.hasFragment ||
        !isLanAddress(uri.host)) {
      throw RobotAddressException((strings) => strings.invalidAddress, strings);
    }
    final port = uri.hasPort ? uri.port : 8091;
    if (port < 1 || port > 65535) {
      throw RobotAddressException((strings) => strings.invalidPort, strings);
    }
    return RobotEndpoint._(uri.host, port);
  }

  static bool isLanAddress(String value) {
    final parts = value.split('.');
    if (parts.length != 4) return false;
    final numeric = <int>[];
    for (final part in parts) {
      final octet = int.tryParse(part);
      if (octet == null ||
          octet < 0 ||
          octet > 255 ||
          octet.toString() != part) {
        return false;
      }
      numeric.add(octet);
    }
    return numeric[0] == 10 ||
        numeric[0] == 127 ||
        (numeric[0] == 192 && numeric[1] == 168) ||
        (numeric[0] == 172 && numeric[1] >= 16 && numeric[1] <= 31) ||
        (numeric[0] == 169 && numeric[1] == 254);
  }

  Uri uri(String path) =>
      Uri(scheme: 'http', host: host, port: port, path: path);
  Uri get cameraSignal => Uri(scheme: 'ws', host: host, port: 8443, path: '/');

  @override
  String toString() => '$host:$port';

  @override
  bool operator ==(Object other) =>
      other is RobotEndpoint && other.host == host && other.port == port;

  @override
  int get hashCode => Object.hash(host, port);
}

class RobotAddressException extends FormatException {
  RobotAddressException(this.describe, AppStrings strings)
    : super(describe(strings));

  final LocalizedAppMessage describe;
}

enum RobotProtocol { mobileV340, api40, api40Bridge }

class RobotHello {
  const RobotHello({
    required this.hostname,
    required this.version,
    required this.setupHotspot,
    this.serial,
    this.protocol = RobotProtocol.mobileV340,
  });

  final RobotProtocol protocol;
  final String hostname;
  final String version;
  final String? serial;
  final bool setupHotspot;
}

enum RobotCommand {
  prepareHome('prepare_home'),
  stand('stand'),
  relax('relax');

  const RobotCommand(this.wireName);
  final String wireName;
}

class RobotCapabilities {
  const RobotCapabilities({
    this.commands = const {},
    this.jointStatus = false,
    this.timedInput = false,
    this.reported = false,
  });

  factory RobotCapabilities.fromJson(JsonMap data) {
    final commands = data['commands'];
    if (data['version'] != 1 ||
        commands is! List ||
        commands.any((command) => command is! String) ||
        data['timed_input'] is! bool ||
        data['joint_status'] is! bool) {
      throw const RobotException(RobotFailure.invalidResponse);
    }
    return RobotCapabilities(
      commands: Set.unmodifiable(
        RobotCommand.values.where(
          (command) => commands.contains(command.wireName),
        ),
      ),
      jointStatus: data['joint_status'] == true,
      timedInput: data['timed_input'] == true,
      reported: true,
    );
  }

  final Set<RobotCommand> commands;
  final bool jointStatus, timedInput, reported;

  bool get adapterPresent =>
      reported || timedInput || jointStatus || commands.isNotEmpty;
}

class JointReading {
  const JointReading({required this.id, required this.name, this.angleDegrees});

  final int id;
  final String name;
  final double? angleDegrees;
}

class RobotStatus {
  const RobotStatus({
    required this.online,
    this.firmware,
    this.mode,
    this.phase,
    this.hostname,
    this.batteryVolts,
    this.healthLatency,
    this.healthAge = Duration.zero,
    this.cpuTemperature,
    this.hottestServo,
    this.servoOnline,
    this.servoTotal,
    this.servoSampleFresh = false,
    this.sampleAgeMs,
    this.imuReady,
    this.physicalGamepad,
    this.inputMode,
    this.controlled,
    this.homed,
    this.policyEnabled,
    this.torqueState,
    this.sitting,
    this.fallen,
    this.controlFault = false,
    this.torqueOffPending,
    this.timestamp,
    this.statusTickMs,
    this.sampleTickMs,
    this.rollDegrees,
    this.pitchDegrees,
    this.jointStatusFresh = false,
    this.joints = const [],
  });

  factory RobotStatus.fromJson(JsonMap data) {
    final extension = asMap(data['sharkduck']);
    final fresh = extension?['fresh'] == true;
    final source = extension?['joints'];
    final joints = <JointReading>[];
    if (source is List) {
      for (final item in source) {
        final joint = asMap(item);
        final id = joint?['id'];
        final name = joint?['name'];
        if (id is int && name is String) {
          joints.add(
            JointReading(
              id: id,
              name: name,
              angleDegrees: fresh ? finiteDouble(joint?['angle_deg']) : null,
            ),
          );
        }
      }
    }
    return RobotStatus(
      online: data['online'] == true,
      firmware: safeString(data['firmware']),
      mode: safeString(data['mode']),
      phase: safeString(data['phase']),
      hostname: safeString(data['hostname']),
      batteryVolts: finiteDouble(data['battery_v']),
      cpuTemperature: finiteDouble(data['cpu_temp_c']),
      hottestServo: finiteDouble(data['hottest_servo_c']),
      servoOnline: data['servo_online'] is int
          ? data['servo_online'] as int
          : null,
      servoTotal: data['servo_total'] is int
          ? data['servo_total'] as int
          : null,
      servoSampleFresh: data['servo_sample_fresh'] == true,
      sampleAgeMs: finiteDouble(data['servo_sample_age_ms']),
      imuReady: asBool(data['imu_ready']),
      physicalGamepad: asBool(data['physical_gamepad']),
      inputMode: safeString(data['input_mode']),
      controlled: asBool(data['controlled']),
      homed: fresh ? asBool(extension?['homed']) : null,
      policyEnabled: fresh ? asBool(extension?['policy_enabled']) : null,
      torqueState: fresh ? safeString(extension?['torque_state']) : null,
      sitting: fresh ? asBool(extension?['sitting']) : null,
      fallen: fresh ? asBool(extension?['fallen']) : null,
      controlFault: extension?['control_fault'] == true,
      torqueOffPending: fresh ? asBool(extension?['torque_off_pending']) : null,
      timestamp: finiteDouble(data['timestamp']),
      statusTickMs: extension?['status_tick_ms'] is int
          ? extension!['status_tick_ms'] as int
          : null,
      sampleTickMs: extension?['sample_tick_ms'] is int
          ? extension!['sample_tick_ms'] as int
          : null,
      rollDegrees: fresh ? finiteDouble(extension?['roll_deg']) : null,
      pitchDegrees: fresh ? finiteDouble(extension?['pitch_deg']) : null,
      jointStatusFresh: fresh,
      joints: List.unmodifiable(joints),
    );
  }

  final bool online;
  final String? firmware, mode, phase, hostname, inputMode, torqueState;
  final Duration? healthLatency;
  final Duration healthAge;
  final double? batteryVolts, cpuTemperature, hottestServo, sampleAgeMs;
  final int? servoOnline, servoTotal;
  final bool servoSampleFresh, jointStatusFresh;
  final bool? imuReady,
      physicalGamepad,
      controlled,
      homed,
      policyEnabled,
      sitting;
  final List<JointReading> joints;
  final bool? torqueOffPending, fallen;
  final bool controlFault;
  final double? timestamp, rollDegrees, pitchDegrees;
  final int? statusTickMs, sampleTickMs;
}

class InputFrame {
  const InputFrame({
    this.lx = 0,
    this.ly = 0,
    this.rx = 0,
    this.ry = 0,
    this.lt = 0,
    this.rt = 0,
    this.dx = 0,
    this.dy = 0,
    this.buttons = const {},
    this.mode = 'drive',
  });

  static const neutral = InputFrame();

  final double lx, ly, rx, ry, lt, rt;
  final int dx, dy;
  final Set<String> buttons;
  final String mode;

  bool get isNeutral =>
      lx == 0 &&
      ly == 0 &&
      rx == 0 &&
      ry == 0 &&
      lt == 0 &&
      rt == 0 &&
      dx == 0 &&
      dy == 0 &&
      buttons.isEmpty;

  JsonMap toJson({bool timed = false}) => {
    'axes': {
      'lx': _clamp(lx),
      'ly': _clamp(ly),
      'rx': _clamp(rx),
      'ry': _clamp(ry),
      'lt': _trigger(lt),
      'rt': _trigger(rt),
      'dx': timed ? 0 : dx.sign,
      'dy': timed ? 0 : dy.sign,
    },
    // Dedicated commands handle posture and power. Never transmit Start/Select.
    'buttons': timed ? const [] : buttons.where(const {'y'}.contains).toList(),
  };

  static double _clamp(double input) => input.isFinite ? input.clamp(-1, 1) : 0;
  static double _trigger(double input) =>
      input.isFinite ? input.clamp(0, 1) : 0;
}

class ControlReply {
  const ControlReply({
    required this.accepted,
    this.available,
    this.physicalGamepad,
    this.inputActive,
    this.occupied,
    this.inputMode,
    this.reason,
    this.permit,
    this.ownsInput,
    this.unknown = false,
    this.holdMs,
  });

  factory ControlReply.fromJson(JsonMap data) => ControlReply(
    accepted: data['accepted'] == true && data['available'] != false,
    ownsInput: asBool(data['owns_input']),
    unknown: data['outcome'] == 'unknown',
    holdMs: data['hold_ms'] is int ? data['hold_ms'] as int : null,
    available: asBool(data['available']),
    physicalGamepad: asBool(data['real_connected']),
    inputActive: asBool(data['input_active']),
    occupied: data.containsKey('owner') ? data['owner'] != null : null,
    inputMode: safeString(data['input_mode']),
    reason: safeString(data['reason']),
    permit: safeString(data['permit']),
  );

  final bool accepted;
  final bool? available, physicalGamepad, inputActive, occupied;
  final String? inputMode, reason, permit;
  final bool? ownsInput;
  final bool unknown;
  final int? holdMs;
}

enum RobotFailure {
  closed,
  timeout,
  unavailable,
  unauthorized,
  invalidResponse,
  identityMismatch,
  rejected,
}

class RobotException implements Exception {
  const RobotException(this.kind, {this.statusCode, this.reply});

  final RobotFailure kind;
  final int? statusCode;
  final ControlReply? reply;

  String get label => localizedLabel(AppStrings.zh);

  String localizedLabel(AppStrings strings) => switch (kind) {
    RobotFailure.closed => strings.connectionClosed,
    RobotFailure.timeout => strings.connectionTimeout,
    RobotFailure.unavailable => strings.robotUnreachable,
    RobotFailure.unauthorized => strings.sessionExpired,
    RobotFailure.invalidResponse => strings.incompatibleResponse,
    RobotFailure.identityMismatch => strings.bleIdentityMismatch,
    RobotFailure.rejected => strings.requestRejected,
  };

  @override
  String toString() => label;
}

JsonMap? asMap(Object? value) => value is JsonMap ? value : null;
bool? asBool(Object? value) => value is bool ? value : null;
double? finiteDouble(Object? value) =>
    value is num && value.isFinite ? value.toDouble() : null;

String? usableSerial(String? value) {
  if (value == null || safeString(value) != value || value.trim() != value) {
    return null;
  }
  final compact = value.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '');
  if (compact.isEmpty ||
      RegExp(
        r'^(0+|f+|unknown|none|null|na|default|undefined|unavailable|notset|notavailable|serial|1234567890?)$',
      ).hasMatch(compact)) {
    return null;
  }
  return value;
}

String? safeString(Object? value) {
  if (value is! String || value.isEmpty || value.length > 160) return null;
  return value.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '');
}

class InputCancellation {
  bool _cancelled = false;
  void cancel() => _cancelled = true;
  void check() {
    if (_cancelled) throw const RobotException(RobotFailure.closed);
  }
}

class RobotApi {
  RobotApi(this.endpoint) : _http = _newClient(), _sse = _newClient();

  final RobotEndpoint endpoint;
  final HttpClient _http, _sse;
  String? _sessionCookie;
  bool _closed = false;
  bool _verifiedMobileHealth = false;

  bool get verifiedMobileHealth => _verifiedMobileHealth;
  bool get permitsHttpWrites => true;

  static const _defaultTimeout = Duration(seconds: 3);
  static const _inputTimeout = Duration(milliseconds: 450);

  static HttpClient _newClient() => HttpClient()
    ..connectionTimeout = _defaultTimeout
    ..findProxy = (_) => 'DIRECT';

  Future<RobotHello> connect() async {
    final health = await _json('/api/mobile/health');
    final version = safeString(health['version']);
    if (health['ready'] != true || version == null) {
      throw const RobotException(RobotFailure.invalidResponse);
    }
    _verifiedMobileHealth = true;
    final hello = await _json('/api/mobile/hello', captureCookie: true);
    final hostname = safeString(hello['hostname']);
    if (_sessionCookie == null || hostname == null) {
      throw const RobotException(RobotFailure.invalidResponse);
    }
    return RobotHello(
      hostname: hostname,
      version: version,
      setupHotspot: hello['setup_hotspot'] == true,
      protocol: health['protocol'] == 'sharkduck-control40-v1'
          ? RobotProtocol.api40Bridge
          : RobotProtocol.mobileV340,
    );
  }

  Future<RobotStatus> readStatus() async {
    final data = await _json('/api/mobile/status');
    if (data['online'] is! bool) {
      throw const RobotException(RobotFailure.invalidResponse);
    }
    return RobotStatus.fromJson(data);
  }

  Stream<RobotStatus> watchStatus() async* {
    HttpClientRequest? request;
    try {
      request = await _open(_sse, '/api/mobile/status/stream');
      final response = await request.close().timeout(_defaultTimeout);
      if (response.statusCode != HttpStatus.ok) {
        request.abort();
        throw _statusFailure(response.statusCode);
      }
      if (response.headers.contentType?.mimeType != 'text/event-stream') {
        request.abort();
        throw const RobotException(RobotFailure.invalidResponse);
      }
      final lines = response
          .transform(utf8.decoder)
          .transform(const LineSplitter());
      final data = <String>[];
      await for (final line in lines) {
        if (line.length > 65536 || data.length > 64) {
          throw const RobotException(RobotFailure.invalidResponse);
        }
        if (line.isEmpty) {
          if (data.isNotEmpty) {
            yield RobotStatus.fromJson(_decode(data.join('\n')));
            data.clear();
          }
        } else if (line.startsWith('data:')) {
          final value = line.substring(5);
          data.add(value.startsWith(' ') ? value.substring(1) : value);
        }
      }
    } on TimeoutException {
      request?.abort();
      if (!_closed) throw const RobotException(RobotFailure.timeout);
    } on IOException {
      if (!_closed) throw const RobotException(RobotFailure.unavailable);
    } on RobotException {
      if (!_closed) rethrow;
    } on FormatException {
      if (!_closed) throw const RobotException(RobotFailure.invalidResponse);
    }
  }

  Future<RobotCapabilities> readCapabilities() async {
    try {
      return RobotCapabilities.fromJson(
        await _json('/api/mobile/sharkduck/capabilities'),
      );
    } on RobotException catch (error) {
      if (error.statusCode == HttpStatus.notFound) {
        return const RobotCapabilities();
      }
      rethrow;
    }
  }

  Future<ControlReply> prepareControl(String client, int seq) =>
      _control('connect', client, seq);

  Future<ControlReply> inspectControl(String client, int seq) =>
      _control('webpad_status', client, seq);

  Future<ControlReply> sendFrame(String client, int seq, InputFrame frame) =>
      _control(
        'webpad_state',
        client,
        seq,
        extra: {'frame': frame.toJson()},
        timeout: _inputTimeout,
      );

  Future<ControlReply> release(String client, int seq) => _reply(
    '/api/mobile/release',
    {'client': client, 'seq': seq},
    _inputTimeout,
  );

  Future<ControlReply> arm(
    String client,
    int seq, {
    InputCancellation? cancellation,
  }) => _reply(
    '/api/mobile/sharkduck/arm',
    {'client': client, 'seq': seq},
    _inputTimeout,
    cancellation: cancellation,
  );

  Future<ControlReply> timedFrame(
    String client,
    int seq,
    String permit,
    InputFrame frame, {
    InputCancellation? cancellation,
  }) => _timed(
    client,
    seq,
    permit,
    'frame',
    extra: {
      'frame': frame.toJson(timed: true),
      'mode': frame.mode == 'head' ? 'head' : 'drive',
    },
    timeout: _inputTimeout,
    cancellation: cancellation,
  );

  Future<ControlReply> timedRelease(String client, int seq) => _reply(
    '/api/mobile/sharkduck/release',
    {'client': client, 'seq': seq},
    _inputTimeout,
  );

  Future<ControlReply> perform(
    String client,
    int seq,
    String permit,
    RobotCommand command, {
    InputCancellation? cancellation,
  }) =>
      _timed(client, seq, permit, command.wireName, cancellation: cancellation);

  Future<ControlReply> timedSkill(
    String client,
    int seq,
    String permit,
    String skill, {
    InputCancellation? cancellation,
  }) => _timed(
    client,
    seq,
    permit,
    'skill',
    extra: {'skill': skill},
    cancellation: cancellation,
  );

  Future<ControlReply> _timed(
    String client,
    int seq,
    String permit,
    String operation, {
    JsonMap extra = const {},
    Duration timeout = _defaultTimeout,
    InputCancellation? cancellation,
  }) => _reply(
    '/api/mobile/sharkduck/action',
    {
      'client': client,
      'seq': seq,
      'permit': permit,
      'operation': operation,
      ...extra,
    },
    timeout,
    cancellation: cancellation,
  );

  Future<List<String>> readSkills() async {
    final data = await _json('/api/mobile/skills');
    final names = <String>{};
    for (final key in const ['built_in', 'skills', 'expressions']) {
      final source = data[key];
      if (source is! List) continue;
      for (final item in source) {
        final entry = asMap(item);
        final name = item is String
            ? item
            : entry?[key == 'expressions' ? 'skill' : 'name'];
        if (name is String && RegExp(r'^[a-zA-Z0-9_-]{1,80}$').hasMatch(name)) {
          names.add(name);
        }
      }
    }
    return List.unmodifiable(names);
  }

  Future<ControlReply> runSkill(String client, int seq, String skill) =>
      _control('skill', client, seq, extra: {'skill': skill});

  Future<ControlReply> _control(
    String action,
    String client,
    int seq, {
    JsonMap extra = const {},
    Duration timeout = _defaultTimeout,
  }) => _reply('/api/mobile/control', {
    'action': action,
    'client': client,
    'seq': seq,
    ...extra,
  }, timeout);

  Future<ControlReply> _reply(
    String path,
    JsonMap body,
    Duration timeout, {
    InputCancellation? cancellation,
  }) async {
    return ControlReply.fromJson(
      await _json(
        path,
        body: body,
        timeout: timeout,
        cancellation: cancellation,
      ),
    );
  }

  Future<HttpClientRequest> _open(
    HttpClient client,
    String path, {
    JsonMap? body,
    Duration timeout = _defaultTimeout,
    InputCancellation? cancellation,
  }) async {
    if (_closed) throw const RobotException(RobotFailure.closed);
    cancellation?.check();
    final uri = endpoint.uri(path);
    final pending = client.openUrl(body == null ? 'GET' : 'POST', uri);
    final request = await pending.timeout(
      timeout,
      onTimeout: () {
        unawaited(
          pending.then<void>((lateRequest) {
            _consumeRequestError(lateRequest);
            lateRequest.abort();
          }, onError: (_) {}),
        );
        throw const RobotException(RobotFailure.timeout);
      },
    );
    _consumeRequestError(request);
    try {
      cancellation?.check();
      if (_closed) throw const RobotException(RobotFailure.closed);
    } on RobotException {
      request.abort();
      rethrow;
    }
    request.followRedirects = false;
    request.headers.set('X-SharkDuck-Client', '1');
    if (_sessionCookie != null) {
      request.headers.set(HttpHeaders.cookieHeader, _sessionCookie!);
    }
    if (body != null) {
      final payload = utf8.encode(jsonEncode(body));
      request.headers.contentType = ContentType.json;
      request.contentLength = payload.length;
      request.add(payload);
    }
    return request;
  }

  static void _consumeRequestError(HttpClientRequest request) {
    // A force-closed socket can complete request.done before close() is awaited.
    unawaited(request.done.then<void>((_) {}, onError: (_) {}));
  }

  Future<JsonMap> _json(
    String path, {
    JsonMap? body,
    Duration timeout = _defaultTimeout,
    bool captureCookie = false,
    InputCancellation? cancellation,
  }) async {
    HttpClientRequest? request;
    if (body != null && !permitsHttpWrites) {
      throw const RobotException(RobotFailure.rejected);
    }
    final stopwatch = Stopwatch()..start();
    Duration remaining() => timeout - stopwatch.elapsed;
    try {
      request = await _open(
        _http,
        path,
        body: body,
        timeout: timeout,
        cancellation: cancellation,
      );
      cancellation?.check();
      final response = await request.close().timeout(remaining());
      final code = response.statusCode;
      final bytes = await response
          .fold<List<int>>(<int>[], (buffer, chunk) {
            if (buffer.length + chunk.length > 262144) {
              throw const RobotException(RobotFailure.invalidResponse);
            }
            return buffer..addAll(chunk);
          })
          .timeout(remaining());
      if (code < 200 || code >= 300) {
        final failure = _statusFailure(code);
        if (code == HttpStatus.conflict) {
          try {
            final rejection = _decode(utf8.decode(bytes));
            throw RobotException(
              failure.kind,
              statusCode: code,
              reply: ControlReply.fromJson({...rejection, 'accepted': false}),
            );
          } on FormatException {
            throw failure;
          }
        }
        throw failure;
      }
      final data = _decode(utf8.decode(bytes));
      if (captureCookie) {
        for (final cookie in response.cookies) {
          if (cookie.name == 'microduck_session' &&
              RegExp(r'^[a-zA-Z0-9_.-]{8,180}$').hasMatch(cookie.value)) {
            _sessionCookie = 'microduck_session=${cookie.value}';
            break;
          }
        }
      }
      return data;
    } on TimeoutException {
      request?.abort();
      throw const RobotException(RobotFailure.timeout);
    } on RobotException {
      request?.abort();
      rethrow;
    } on IOException {
      if (_closed) throw const RobotException(RobotFailure.closed);
      throw const RobotException(RobotFailure.unavailable);
    } on FormatException {
      throw const RobotException(RobotFailure.invalidResponse);
    }
  }

  static JsonMap _decode(String text) =>
      asMap(jsonDecode(text)) ??
      (throw const RobotException(RobotFailure.invalidResponse));

  static RobotException _statusFailure(int code) {
    final kind = switch (code) {
      401 || 403 => RobotFailure.unauthorized,
      409 => RobotFailure.rejected,
      _ => RobotFailure.unavailable,
    };
    return RobotException(kind, statusCode: code);
  }

  void close() {
    _closed = true;
    _sessionCookie = null;
    _http.close(force: true);
    _sse.close(force: true);
  }
}
