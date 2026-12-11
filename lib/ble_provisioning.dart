import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'discovery.dart';
import 'robot_api.dart';

enum BleProvisioningFailure {
  permission,
  disabled,
  busy,
  unavailable,
  unsupported,
  disconnected,
  timedOut,
  invalidResponse,
  wrongPin,
  identityMismatch,
  badKey,
  networkNotFound,
  unsupportedNetwork,
  joinFailed,
  joinTimedOut,
  joinStillRunning,
  noAddress,
}

class BleProvisioningException implements Exception {
  const BleProvisioningException(this.kind, {this.attemptsRemaining});

  final BleProvisioningFailure kind;
  final int? attemptsRemaining;
}

class BleRobotIdentity {
  const BleRobotIdentity({required this.name, this.serial});

  final String name;
  final String? serial;

  bool matches(BleRobotIdentity observed) =>
      name == observed.name && (serial == null || observed.serial == serial);
}

class BleWifiStatus {
  const BleWifiStatus({required this.state, this.ssid, this.endpoint});

  final String state;
  final String? ssid;
  final RobotEndpoint? endpoint;
}

class BleWifiNetwork {
  const BleWifiNetwork({
    required this.ssid,
    required this.security,
    required this.signal,
    required this.saved,
  });

  final String ssid;
  final String security;
  final int signal;
  final bool saved;

  bool get supported =>
      security == 'open' || security == 'wpa_psk' || security == 'wpa3_sae';
}

abstract interface class BleProvisioner {
  Future<BleProvisioningSession> open(BleRobotCandidate candidate);
  Future<void> cancel();
}

abstract interface class BleProvisioningSession {
  bool get encryptionVerified;
  Future<BleRobotIdentity> authenticate(String pin);
  Future<BleWifiStatus> wifiStatus();
  Future<List<BleWifiNetwork>> scanNetworks();
  Future<BleWifiStatus> joinNetwork(String ssid, String? password);
  Future<void> close();
}

abstract interface class BleProvisioningTransport {
  Future<BleGattLink> open(String id);
  Future<void> cancel();
}

abstract interface class BleGattLink {
  int get apiVersion;
  bool get encryptionVerified;
  Stream<Uint8List> get notifications;
  Future<void> write(Uint8List bytes);
  Future<void> close();
}

class RpcBleProvisioner implements BleProvisioner {
  RpcBleProvisioner(this.transport);

  final BleProvisioningTransport transport;
  int _generation = 0;
  _BleSession? _session;

  @override
  Future<BleProvisioningSession> open(BleRobotCandidate candidate) async {
    final generation = ++_generation;
    await _stop();
    if (generation != _generation) {
      throw const BleProvisioningException(BleProvisioningFailure.disconnected);
    }
    final link = await transport.open(candidate.id);
    if (generation != _generation || link.apiVersion != 40) {
      await link.close();
      throw BleProvisioningException(
        generation != _generation
            ? BleProvisioningFailure.disconnected
            : BleProvisioningFailure.unsupported,
      );
    }
    final session = _BleSession(
      link,
      candidate.nameComplete ? candidate.name : null,
    );
    _session = session;
    try {
      await session._hello();
      return session;
    } catch (_) {
      await session.close();
      rethrow;
    }
  }

  Future<void> _stop() async {
    final previous = _session;
    _session = null;
    await transport.cancel();
    await previous?.close();
  }

  @override
  Future<void> cancel() {
    ++_generation;
    return _stop();
  }
}

class _BleSession implements BleProvisioningSession {
  _BleSession(this._link, this._advertisedName) {
    _notifications = _link.notifications.listen(
      _receive,
      onError: (Object _, StackTrace _) =>
          _end(BleProvisioningFailure.disconnected),
      onDone: () => _end(BleProvisioningFailure.disconnected),
    );
  }

  final BleGattLink _link;
  final String? _advertisedName;
  late final StreamSubscription<Uint8List> _notifications;
  final _line = <int>[];
  int _sequence = 0;
  _PendingReply? _pending;
  BleProvisioningFailure? _ended;
  bool _closed = false;
  bool _authenticated = false;

  @override
  bool get encryptionVerified => _link.encryptionVerified;

  Future<void> _hello() async {
    final reply = await _call('hello', {'api_version': 40});
    final error = reply.error;
    if (error != null) {
      final message = error['message'];
      if (error['code'] == -32603 &&
          message is String &&
          message.startsWith('Updater is not answering:')) {
        return;
      }
      throw const BleProvisioningException(BleProvisioningFailure.unsupported);
    }
    if (reply.result?['api_version'] != 40) {
      throw const BleProvisioningException(BleProvisioningFailure.unsupported);
    }
  }

  @override
  Future<BleRobotIdentity> authenticate(String pin) async {
    if (!RegExp(r'^[0-9]{6}$').hasMatch(pin)) {
      throw const BleProvisioningException(BleProvisioningFailure.wrongPin);
    }
    final result = (await _call('system.authenticate', {'pin': pin})).data();
    if (result['authenticated'] == false) {
      final remaining = result['attempts_remaining'];
      throw BleProvisioningException(
        BleProvisioningFailure.wrongPin,
        attemptsRemaining: remaining is int && remaining >= 0 && remaining <= 3
            ? remaining
            : null,
      );
    }
    if (result['authenticated'] != true) {
      throw const BleProvisioningException(
        BleProvisioningFailure.invalidResponse,
      );
    }
    final info = (await _call('system.info')).data();
    final name = info['name'];
    if (name is! String ||
        name.trim().isEmpty ||
        !_cleanText(name, 160) ||
        info['simulated'] == true ||
        (_advertisedName != null && _advertisedName != name)) {
      await close();
      throw const BleProvisioningException(
        BleProvisioningFailure.identityMismatch,
      );
    }
    final serial = info['serial'];
    if (serial != null &&
        (serial is! String || serial.isEmpty || !_cleanText(serial, 160))) {
      throw const BleProvisioningException(
        BleProvisioningFailure.invalidResponse,
      );
    }
    _authenticated = true;
    return BleRobotIdentity(name: name, serial: serial as String?);
  }

  @override
  Future<BleWifiStatus> wifiStatus() async {
    _requireIdentity();
    final status = (await _call('net.status')).data();
    final state = status['state'];
    final ssid = status['ssid'];
    if (state is! String ||
        !const {
          'connected',
          'connecting',
          'disconnected',
          'unavailable',
        }.contains(state) ||
        (ssid != null && (ssid is! String || !_cleanText(ssid, 32)))) {
      throw const BleProvisioningException(
        BleProvisioningFailure.invalidResponse,
      );
    }
    final address = status['ip4'];
    final endpoint =
        state == 'connected' &&
            address is String &&
            RobotEndpoint.isLanAddress(address) &&
            !address.startsWith('127.')
        ? RobotEndpoint.parse(address)
        : null;
    return BleWifiStatus(
      state: state,
      ssid: ssid as String?,
      endpoint: endpoint,
    );
  }

  @override
  Future<List<BleWifiNetwork>> scanNetworks() async {
    _requireIdentity();
    final result = (await _call(
      'net.scan',
      const {},
      const Duration(seconds: 25),
    )).data();
    final list = result['networks'];
    if (list is! List || list.length > 512) {
      throw const BleProvisioningException(
        BleProvisioningFailure.invalidResponse,
      );
    }
    return [for (final row in list) ?_network(asMap(row))];
  }

  BleWifiNetwork? _network(JsonMap? row) {
    final ssid = row?['ssid'],
        security = row?['security'],
        signal = row?['signal'],
        saved = row?['saved'];
    if (ssid is! String ||
        ssid.isEmpty ||
        !_cleanText(ssid, 32) ||
        security is! String ||
        !_cleanText(security, 32) ||
        signal is! int ||
        signal < 0 ||
        signal > 100 ||
        saved is! bool) {
      return null;
    }
    return BleWifiNetwork(
      ssid: ssid,
      security: security,
      signal: signal,
      saved: saved,
    );
  }

  @override
  Future<BleWifiStatus> joinNetwork(String ssid, String? password) async {
    _requireIdentity();
    if (ssid.isEmpty ||
        !_cleanText(ssid, 32) ||
        (password != null && !_validPassword(password))) {
      throw const BleProvisioningException(
        BleProvisioningFailure.unsupportedNetwork,
      );
    }
    final result = (await _call('net.connect', {
      'ssid': ssid,
      'psk': ?password,
    }, const Duration(seconds: 55))).data();
    if (result['outcome'] == 'failed') {
      throw BleProvisioningException(switch (result['reason']) {
        'bad_key' => BleProvisioningFailure.badKey,
        'not_found' => BleProvisioningFailure.networkNotFound,
        'unsupported' => BleProvisioningFailure.unsupportedNetwork,
        'timeout' => BleProvisioningFailure.joinTimedOut,
        _ => BleProvisioningFailure.joinFailed,
      });
    }
    if (result['outcome'] != 'connected' || result['ssid'] != ssid) {
      throw const BleProvisioningException(
        BleProvisioningFailure.invalidResponse,
      );
    }
    final deadline = Stopwatch()..start();
    do {
      final status = await wifiStatus();
      if (status.ssid == ssid && status.endpoint != null) return status;
      await Future<void>.delayed(const Duration(milliseconds: 750));
    } while (deadline.elapsed < const Duration(seconds: 12));
    throw const BleProvisioningException(BleProvisioningFailure.noAddress);
  }

  void _requireIdentity() {
    if (!_authenticated) {
      throw const BleProvisioningException(
        BleProvisioningFailure.identityMismatch,
      );
    }
  }

  Future<_RpcReply> _call(
    String method, [
    JsonMap params = const {},
    Duration timeout = const Duration(seconds: 8),
  ]) async {
    if (_ended case final error?) throw BleProvisioningException(error);
    if (_pending != null) {
      throw const BleProvisioningException(BleProvisioningFailure.busy);
    }
    final pending = _PendingReply(++_sequence);
    final json = jsonEncode({
      'jsonrpc': '2.0',
      'id': pending.id,
      'method': method,
      'params': params,
    });
    final bytes = Uint8List.fromList(utf8.encode('$json\n'));
    if (bytes.length > 8192) {
      throw const BleProvisioningException(
        BleProvisioningFailure.invalidResponse,
      );
    }
    _pending = pending;
    try {
      final results = await Future.wait<Object?>([
        _send(bytes),
        pending.response.future,
      ], eagerError: true).timeout(timeout);
      return results[1] as _RpcReply;
    } on TimeoutException {
      _end(BleProvisioningFailure.timedOut);
      await close();
      throw const BleProvisioningException(BleProvisioningFailure.timedOut);
    } on BleProvisioningException {
      await close();
      rethrow;
    } catch (_) {
      await close();
      throw const BleProvisioningException(BleProvisioningFailure.disconnected);
    } finally {
      _pending = null;
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  Future<void> _send(Uint8List bytes) async {
    for (var offset = 0; offset < bytes.length; offset += 20) {
      if (_ended case final error?) throw BleProvisioningException(error);
      final end = offset + 20;
      await _link.write(
        Uint8List.sublistView(
          bytes,
          offset,
          end < bytes.length ? end : bytes.length,
        ),
      );
    }
  }

  void _receive(Uint8List bytes) {
    if (_ended != null) return;
    try {
      for (final byte in bytes) {
        if (byte == 10) {
          if (_line.isEmpty) continue;
          final line = utf8.decode(_line);
          _line.clear();
          final pending = _pending;
          final row = asMap(jsonDecode(line));
          if (row == null) throw const FormatException();
          final id = row['id'];
          if (pending == null ||
              pending.response.isCompleted ||
              id is! int ||
              id != pending.id) {
            continue;
          }
          final result = asMap(row['result']);
          final error = asMap(row['error']);
          if (row['jsonrpc'] != '2.0' ||
              row.containsKey('result') == row.containsKey('error') ||
              (result == null && error == null)) {
            throw const FormatException();
          }
          pending.response.complete(_RpcReply(result, error));
        } else {
          if (_line.length >= 65535) throw const FormatException();
          _line.add(byte);
        }
      }
    } on FormatException {
      _end(BleProvisioningFailure.invalidResponse);
      unawaited(close());
    }
  }

  void _end(BleProvisioningFailure error) {
    _ended ??= error;
    final response = _pending?.response;
    if (response != null && !response.isCompleted) {
      response.completeError(BleProvisioningException(_ended!));
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _end(BleProvisioningFailure.disconnected);
    _line.clear();
    await _notifications.cancel();
    await _link.close();
  }
}

class _PendingReply {
  _PendingReply(this.id);
  final int id;
  final response = Completer<_RpcReply>();
}

class _RpcReply {
  const _RpcReply(this.result, this.error);
  final JsonMap? result;
  final JsonMap? error;

  JsonMap data() =>
      result ??
      (throw const BleProvisioningException(
        BleProvisioningFailure.unavailable,
      ));
}

bool _cleanText(String value, int maxBytes) =>
    utf8.encode(value).length <= maxBytes &&
    !value.codeUnits.any((unit) => unit < 32 || unit == 127);

bool _validPassword(String value) {
  final size = utf8.encode(value).length;
  return (size >= 8 && size <= 63 && _cleanText(value, 63)) ||
      RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(value);
}
