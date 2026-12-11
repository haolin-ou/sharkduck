import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sharkduck/ble_provisioning.dart';
import 'package:sharkduck/discovery.dart';
import 'package:sharkduck/robot_api.dart';

const _candidate = BleRobotCandidate(id: 'fixture-ble-a', name: 'fixture-duck');
const _anonymous = BleRobotCandidate(id: 'fixture-ble-anonymous');
const _other = BleRobotCandidate(id: 'fixture-ble-b', name: 'fixture-duck');
const _fixturePin = '034679';

void main() {
  test('the GATT version is checked before sending any RPC', () async {
    final link = _GattFixture(version: 39);
    final provisioner = RpcBleProvisioner(_TransportFixture([link]));
    await expectLater(provisioner.open(_candidate), throwsA(anything));
    expect(link.writes, isEmpty);
    expect(link.closed, isTrue);
  });

  test('known updater absence permits only the later identity check', () async {
    final link = _GattFixture();
    final provisioner = RpcBleProvisioner(_TransportFixture([link]));
    final opened = provisioner.open(_candidate);
    final hello = await link.next('hello');
    link.error(
      hello,
      code: -32603,
      message: 'Updater is not answering: test daemon not installed',
    );
    final session = await opened;
    await expectLater(
      session.wifiStatus(),
      throwsA(_failure(BleProvisioningFailure.identityMismatch)),
    );
    expect(link.methods, ['hello']);
    await session.close();
  });

  test(
    'ordinary hello errors and different hello API versions are refused',
    () async {
      for (final reply in [
        {
          'error': {'code': -32603, 'message': 'Some other test daemon error'},
        },
        {
          'result': {'api_version': 41},
        },
      ]) {
        final link = _GattFixture();
        final provisioner = RpcBleProvisioner(_TransportFixture([link]));
        final rejected = expectLater(
          provisioner.open(_candidate),
          throwsA(_failure(BleProvisioningFailure.unsupported)),
        );
        final hello = await link.next('hello');
        link.packet({'jsonrpc': '2.0', 'id': hello['id'], ...reply});
        await rejected;
        expect(link.methods, ['hello']);
        expect(link.closed, isTrue);
      }
    },
  );

  test('hello without a notification times out and closes the link', () async {
    final link = _GattFixture();
    final pending = expectLater(
      RpcBleProvisioner(_TransportFixture([link])).open(_candidate),
      throwsA(_failure(BleProvisioningFailure.timedOut)),
    );
    final hello = await link.next('hello');
    expect(link.closed, isFalse);
    await pending;
    expect(link.closed, isTrue);
    expect(link.methods, ['hello']);
    link.reply(hello, {'api_version': 40});
    expect(link.methods, ['hello']);
  });

  test(
    'a matching response with both result and error stops the session',
    () async {
      final link = _GattFixture();
      final session = await _open(
        RpcBleProvisioner(_TransportFixture([link])),
        link,
      );
      final rejected = expectLater(
        session.authenticate(_fixturePin),
        throwsA(_failure(BleProvisioningFailure.invalidResponse)),
      );
      final auth = await link.next('system.authenticate');
      link.packet({
        'jsonrpc': '2.0',
        'id': auth['id'],
        'result': {'authenticated': true},
        'error': {'code': -32603, 'message': 'conflicting test packet'},
      });
      await rejected;
      expect(link.methods, ['hello', 'system.authenticate']);
      expect(link.closed, isTrue);
    },
  );

  test(
    'an oversized notification line is rejected and releases this link',
    () async {
      final link = _GattFixture();
      final session = await _open(
        RpcBleProvisioner(_TransportFixture([link])),
        link,
      );
      final rejected = expectLater(
        session.authenticate(_fixturePin),
        throwsA(_failure(BleProvisioningFailure.invalidResponse)),
      );
      await link.next('system.authenticate');
      link.notifyBytes(List.filled(65 * 1024, 0x20), width: 512);
      await rejected;
      expect(link.closed, isTrue);
      expect(link.methods, ['hello', 'system.authenticate']);
    },
  );

  test('GATT authenticated name must match the explicitly selected advertised name', () async {
    final link = _GattFixture();
    final session = await _open(
      RpcBleProvisioner(_TransportFixture([link])),
      link,
    );
    final rejected = expectLater(
      session.authenticate(_fixturePin),
      throwsA(_failure(BleProvisioningFailure.identityMismatch)),
    );
    final auth = await link.next('system.authenticate');
    link.reply(auth, {'authenticated': true, 'attempts_remaining': 3});
    final info = await link.next('system.info');
    link.reply(info, {'name': 'different-duck', 'serial': 'different-fixture'});
    await rejected;
    expect(link.closed, isTrue);
    expect(link.methods, ['hello', 'system.authenticate', 'system.info']);
  });

  test('a partial write failure cannot re-send a network password', () async {
    final link = _GattFixture();
    final session = await _authenticate(link);
    final current = link.chunks;
    link.failChunk = current + 4;
    await expectLater(
      session.joinNetwork('fixture-private-network', 'Fixture-only-9811'),
      throwsA(_failure(BleProvisioningFailure.disconnected)),
    );
    expect(link.chunks, current + 4);
    expect(link.methods, ['hello', 'system.authenticate', 'system.info']);
    expect(link.closed, isTrue);
  });

  test('the GATT version alone grants no Wi-Fi access', () async {
    final link = _GattFixture();
    final session = await _open(
      RpcBleProvisioner(_TransportFixture([link])),
      link,
    );
    expect(session.encryptionVerified, isFalse);
    await expectLater(session.wifiStatus(), throwsA(anything));
    await expectLater(session.scanNetworks(), throwsA(anything));
    await expectLater(
      session.joinNetwork('test-network', null),
      throwsA(anything),
    );
    expect(link.methods, ['hello']);
    await session.close();
  });

  test('wrong PIN stays unauthenticated without a second PIN', () async {
    final link = _GattFixture();
    final session = await _open(
      RpcBleProvisioner(_TransportFixture([link])),
      link,
    );
    final rejected = expectLater(
      session.authenticate(_fixturePin),
      throwsA(anything),
    );
    final request = await link.next('system.authenticate');
    expect(request['params'], {'pin': _fixturePin});
    link.reply(request, {'authenticated': false, 'attempts_remaining': 1});
    await rejected;
    await expectLater(session.wifiStatus(), throwsA(anything));
    expect(link.methods, ['hello', 'system.authenticate']);
    await session.close();
  });

  test(
    'split UTF-8, unexpected IDs and duplicate replies are fenced',
    () async {
      final link = _GattFixture(encryption: true);
      final session = await _open(
        RpcBleProvisioner(_TransportFixture([link])),
        link,
        candidate: _anonymous,
      );
      expect(session.encryptionVerified, isTrue);
      final identity = session.authenticate(_fixturePin);
      final auth = await link.next('system.authenticate');
      link.reply(auth, {
        'authenticated': true,
        'attempts_remaining': 3,
      }, width: 1);
      final info = await link.next('system.info');
      link.notifyBytes([
        ..._result(auth['id'], {
          'authenticated': false,
          'attempts_remaining': 0,
        }),
        ..._result(9382, {'name': 'wrong-duck', 'serial': 'wrong-serial'}),
        ..._result(info['id'], {
          'name': '测试鸭 🦆',
          'serial': 'fixture-serial-a',
          'uptime_seconds': 70,
        }),
      ], width: 7);
      final matched = await identity;
      expect(matched.name, '测试鸭 🦆');
      expect(matched.serial, 'fixture-serial-a');

      final status = session.wifiStatus();
      final request = await link.next('net.status');
      link.reply(request, {
        'state': 'connected',
        'ssid': '测试网络',
        'ip4': '192.168.71.42',
      }, width: 2);
      final current = await status;
      expect(current.state, 'connected');
      expect(current.ssid, '测试网络');
      expect(current.endpoint, RobotEndpoint.parse('192.168.71.42'));
      expect(link.methods, [
        'hello',
        'system.authenticate',
        'system.info',
        'net.status',
      ]);
      expect(link.chunks, greaterThan(link.writes.length));
      await session.close();
    },
  );

  test(
    'network results preserve firmware security types and saved profiles',
    () async {
      final link = _GattFixture();
      final session = await _authenticate(link);
      final reply = session.scanNetworks();
      final request = await link.next('net.scan');
      expect(request['params'], anyOf(isNull, isEmpty));
      link.reply(request, {
        'networks': [
          {
            'ssid': 'Fixture Open',
            'signal': 90,
            'security': 'open',
            'saved': false,
          },
          {
            'ssid': 'Fixture 私人',
            'signal': 83,
            'security': 'wpa_psk',
            'saved': true,
          },
          {
            'ssid': 'Fixture WPA3',
            'signal': 72,
            'security': 'wpa3_sae',
            'saved': false,
          },
          {
            'ssid': 'Fixture Legacy',
            'signal': 54,
            'security': 'wep',
            'saved': false,
          },
          {
            'ssid': 'Fixture 8021X',
            'signal': 31,
            'security': 'enterprise',
            'saved': false,
          },
        ],
      });
      final networks = await reply;
      expect(networks.map((item) => item.ssid), [
        'Fixture Open',
        'Fixture 私人',
        'Fixture WPA3',
        'Fixture Legacy',
        'Fixture 8021X',
      ]);
      expect(networks.map((item) => item.security), [
        'open',
        'wpa_psk',
        'wpa3_sae',
        'wep',
        'enterprise',
      ]);
      expect(networks.map((item) => item.saved), [
        false,
        true,
        false,
        false,
        false,
      ]);
      await session.close();
    },
  );

  test('net.connect success cannot replace fresh net.status', () async {
    final link = _GattFixture();
    final session = await _authenticate(link);
    const ssid = 'fixture-private-network';
    final password = ['Fixture', 'Password', '9082'].join('-');
    var done = false;
    final outcome = session.joinNetwork(ssid, password).then((value) {
      done = true;
      return value;
    });
    final join = await link.next('net.connect');
    expect(join['params'], {'ssid': ssid, 'psk': password});
    link.reply(join, {
      'outcome': 'connected',
      'ssid': ssid,
      'ip4': '192.168.71.40',
    });
    final status = await link.next('net.status');
    expect(done, isFalse);
    link.reply(status, {
      'state': 'connected',
      'ssid': ssid,
      'ip4': '192.168.71.42',
    });
    expect((await outcome).endpoint, RobotEndpoint.parse('192.168.71.42'));
    expect(
      link.methods.where((method) => method == 'net.connect'),
      hasLength(1),
    );
    await session.close();
  });

  test(
    'an open network omits PSK and accepts an address from fresh status',
    () async {
      final link = _GattFixture();
      final session = await _authenticate(link);
      final outcome = session.joinNetwork('fixture-open', null);
      final join = await link.next('net.connect');
      expect(join['params'], {'ssid': 'fixture-open'});
      link.reply(join, {
        'outcome': 'connected',
        'ssid': 'fixture-open',
        'ip4': null,
      });
      final status = await link.next('net.status');
      link.reply(status, {
        'state': 'connected',
        'ssid': 'fixture-open',
        'ip4': '10.70.1.9',
      });
      expect((await outcome).endpoint, RobotEndpoint.parse('10.70.1.9'));
      await session.close();
    },
  );

  test(
    'a daemon-reported timeout is distinct from losing a submitted reply',
    () async {
      final link = _GattFixture();
      final session = await _authenticate(link);
      final joined = expectLater(
        session.joinNetwork('Fixture private', 'Fixture-only-9811'),
        throwsA(
          isA<BleProvisioningException>().having(
            (error) => error.kind.name,
            'kind',
            'joinTimedOut',
          ),
        ),
      );
      final join = await link.next('net.connect');
      link.reply(join, {
        'outcome': 'failed',
        'reason': 'timeout',
        'detail': null,
      });
      await joined;
      expect(link.closed, isFalse);
      expect(link.methods, [
        'hello',
        'system.authenticate',
        'system.info',
        'net.connect',
      ]);
      await session.close();
    },
  );

  test('credential rejection omits arbitrary daemon detail', () async {
    final link = _GattFixture();
    final session = await _authenticate(link);
    final password = ['DO', 'NOT', 'SHOW', 'ESCAPED'].join('_');
    final rejected = expectLater(
      session.joinNetwork('fixture-private-network', password),
      throwsA(
        predicate<Object>((error) => !error.toString().contains(password)),
      ),
    );
    final join = await link.next('net.connect');
    link.reply(join, {
      'outcome': 'failed',
      'reason': 'bad_key',
      'detail': password,
    });
    await rejected;
    expect(
      link.methods.where((method) => method == 'net.connect'),
      hasLength(1),
    );
    expect(link.methods, isNot(contains('net.status')));
    await session.close();
  });

  test(
    'losing notifications after submission never repeats credentials',
    () async {
      final link = _GattFixture();
      final session = await _authenticate(link);
      final lost = expectLater(
        session.joinNetwork('fixture-private-network', 'Fixture-only-9999'),
        throwsA(anything),
      );
      await link.next('net.connect');
      await link.disconnect();
      await lost;
      expect(link.methods, [
        'hello',
        'system.authenticate',
        'system.info',
        'net.connect',
      ]);
      await session.close();
    },
  );

  test('cancelled link replies never finish a new same-name link', () async {
    final first = _GattFixture();
    final next = _GattFixture();
    final transport = _TransportFixture([first, next]);
    final provisioner = RpcBleProvisioner(transport);
    final old = await _open(provisioner, first);
    final oldResult = expectLater(
      old.authenticate(_fixturePin),
      throwsA(anything),
    );
    final oldAuth = await first.next('system.authenticate');
    await provisioner.cancel();
    await oldResult;
    expect(first.closed, isTrue);

    final current = await _open(provisioner, next, candidate: _other);
    final identity = current.authenticate(_fixturePin);
    final newAuth = await next.next('system.authenticate');
    first.reply(oldAuth, {'authenticated': true, 'attempts_remaining': 3});
    expect(next.methods, ['hello', 'system.authenticate']);
    next.reply(newAuth, {'authenticated': true, 'attempts_remaining': 3});
    final info = await next.next('system.info');
    next.reply(info, {
      'name': 'fixture-duck',
      'serial': 'fixture-serial-b',
      'uptime_seconds': 98,
    });
    expect((await identity).serial, 'fixture-serial-b');
    expect(transport.targets, ['fixture-ble-a', 'fixture-ble-b']);
    await current.close();
  });
}

Future<BleProvisioningSession> _open(
  RpcBleProvisioner provisioner,
  _GattFixture link, {
  BleRobotCandidate candidate = _candidate,
}) async {
  final session = provisioner.open(candidate);
  final hello = await link.next('hello');
  expect(hello['params'], {'api_version': 40});
  link.reply(hello, {'api_version': 40});
  return session;
}

Future<BleProvisioningSession> _authenticate(_GattFixture link) async {
  final session = await _open(
    RpcBleProvisioner(_TransportFixture([link])),
    link,
  );
  final accepted = session.authenticate(_fixturePin);
  final auth = await link.next('system.authenticate');
  link.reply(auth, {'authenticated': true, 'attempts_remaining': 3});
  final info = await link.next('system.info');
  link.reply(info, {
    'name': 'fixture-duck',
    'serial': 'fixture-serial-a',
    'uptime_seconds': 70,
  });
  await accepted;
  return session;
}

Matcher _failure(BleProvisioningFailure kind) =>
    isA<BleProvisioningException>().having((error) => error.kind, 'kind', kind);

List<int> _result(Object? id, Map<String, Object?> result) => utf8.encode(
  '${jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result})}\n',
);

class _TransportFixture implements BleProvisioningTransport {
  _TransportFixture(Iterable<_GattFixture> links) : _links = Queue.of(links);

  final Queue<_GattFixture> _links;
  final targets = <String>[];

  @override
  Future<BleGattLink> open(String id) async {
    targets.add(id);
    return _links.removeFirst();
  }

  @override
  Future<void> cancel() async {}
}

class _GattFixture implements BleGattLink {
  _GattFixture({this.version = 40, this.encryption = false}) {
    addTearDown(disconnect);
  }

  final int version;
  final bool encryption;
  final writes = <Map<String, Object?>>[];
  final _unread = Queue<Map<String, Object?>>();
  final _incoming = StreamController<Uint8List>.broadcast(sync: true);
  final _outbound = BytesBuilder(copy: false);
  Completer<void>? _wrote;
  bool closed = false;
  int chunks = 0;
  int? failChunk;
  bool writing = false;

  List<String> get methods => [
    for (final write in writes) write['method'] as String,
  ];

  @override
  int get apiVersion => version;

  @override
  bool get encryptionVerified => encryption;

  @override
  Stream<Uint8List> get notifications => _incoming.stream;

  @override
  Future<void> write(Uint8List bytes) async {
    expect(closed, isFalse);
    expect(writing, isFalse, reason: 'a prior ATT chunk is still pending');
    expect(bytes.length, inInclusiveRange(1, 20));
    writing = true;
    await Future<void>.value();
    writing = false;
    chunks++;
    if (chunks == failChunk) throw StateError('synthetic write rejection');
    for (final byte in bytes) {
      if (byte != 10) {
        _outbound.addByte(byte);
        continue;
      }
      final line = utf8.decode(_outbound.takeBytes());
      final request = (jsonDecode(line) as Map).cast<String, Object?>();
      expect(request['jsonrpc'], '2.0');
      expect(request['id'], isNotNull);
      writes.add(request);
      _unread.add(request);
      _wrote?.complete();
      _wrote = null;
    }
  }

  Future<Map<String, Object?>> next(String method) async {
    if (_unread.isEmpty) await (_wrote ??= Completer<void>()).future;
    final request = _unread.removeFirst();
    expect(request['method'], method);
    return request;
  }

  void reply(
    Map<String, Object?> request,
    Map<String, Object?> body, {
    int width = 20,
  }) {
    notifyBytes(_result(request['id'], body), width: width);
  }

  void error(
    Map<String, Object?> request, {
    required int code,
    required String message,
  }) {
    packet({
      'jsonrpc': '2.0',
      'id': request['id'],
      'error': {'code': code, 'message': message},
    });
  }

  void packet(Map<String, Object?> packet) {
    notifyBytes(utf8.encode('${jsonEncode(packet)}\n'), width: 20);
  }

  void notifyBytes(List<int> bytes, {required int width}) {
    for (var start = 0; start < bytes.length; start += width) {
      final end = (start + width).clamp(0, bytes.length);
      _incoming.add(Uint8List.fromList(bytes.sublist(start, end)));
    }
  }

  Future<void> disconnect() async {
    if (!_incoming.isClosed) await _incoming.close();
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}
