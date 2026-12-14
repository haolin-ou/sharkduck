import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:sharkduck/adaptive_robot_api.dart';
import 'package:sharkduck/api40_session.dart';
import 'package:sharkduck/robot_api.dart';

import 'support/running_fixture.dart';

void main() {
  final endpoint = RobotEndpoint.parse('127.0.0.1');
  late _LocalLink link;
  late Api40Session native;

  setUp(() {
    link = _LocalLink();
    native = Api40Session(endpoint, link: link);
    addTearDown(() async {
      await native.close();
      await link.dispose();
    });
  });

  test(
    'requires API 40 on the negotiated channel and the advertisement',
    () async {
      link.metadata = {'api_version': 41, 'name': 'local-fixture'};
      await expectLater(
        native.connect(),
        throwsA(_failure(RobotFailure.invalidResponse)),
      );
      expect(link.requests, isEmpty);
      expect(link.closed, isTrue);
    },
  );

  test(
    'requires the channel hello even after an exact advertisement',
    () async {
      final connected = native.connect();
      final check = expectLater(
        connected,
        throwsA(_failure(RobotFailure.invalidResponse)),
      );
      await link.expectRequest('hello', {'api_version': 40});
      link.reply('hello', {'api_version': 41});
      await check;
      expect(link.requests.map((row) => row['method']), ['hello']);
      expect(link.closed, isTrue);
    },
  );

  test(
    'stock updater absence requires verified robot health and a state',
    () async {
      var accepted = false;
      final connected = native.connect().then((result) {
        accepted = true;
        return result;
      });
      await link.expectRequest('hello', {'api_version': 40});
      link.error('hello', _updaterUnavailable);
      await link.expectRequest('robot.health', {});
      link.reply('robot.health', {'healthy': false, 'degraded': true});
      await link.expectRequest('robot.subscribe', {'hz': 5});
      link.reply('robot.subscribe', {'accepted': true});
      await Future<void>.delayed(Duration.zero);
      expect(accepted, isFalse);
      link.state({
        't': 10.0,
        'safety': {'fallen': true},
      });
      final verified = await connected;
      expect(verified.protocol, RobotProtocol.api40);
      expect(verified.version, 'API 40');
      expect((await native.readStatus()).fallen, isTrue);
    },
  );

  test(
    'updater absence with unknown robot health cannot verify a producer',
    () async {
      final connected = native.connect();
      final check = expectLater(
        connected,
        throwsA(_failure(RobotFailure.invalidResponse)),
      );
      await link.expectRequest('hello', {'api_version': 40});
      link.error('hello', _updaterUnavailable);
      await link.expectRequest('robot.health', {});
      link.reply('robot.health', {'healthy': 'false'});
      await check;
      expect(link.requests.map((row) => row['method']), [
        'hello',
        'robot.health',
      ]);
    },
  );

  final rejectedHelloErrors = <(String, JsonMap, JsonMap?)>[
    (
      'unrelated error message',
      {'code': -32603, 'message': 'Unrelated internal error'},
      null,
    ),
    (
      'different error code',
      {'code': -32601, 'message': 'Updater is not answering: fixture'},
      null,
    ),
    (
      'contradictory version and updater error',
      _updaterUnavailable,
      {'api_version': 41},
    ),
  ];
  for (final (description, error, result) in rejectedHelloErrors) {
    test('refuses fallback for $description', () async {
      final connected = native.connect();
      final check = expectLater(
        connected,
        throwsA(_failure(RobotFailure.invalidResponse)),
      );
      await link.expectRequest('hello', {'api_version': 40});
      link.error('hello', error, result: result);
      await check;
      expect(link.requests.map((row) => row['method']), ['hello']);
    });
  }

  test(
    'requires an accepted subscription and valid first notification',
    () async {
      var accepted = false;
      final connected = native.connect().then((result) {
        accepted = true;
        return result;
      });
      await _throughSubscribe(link);
      link.state({
        't': 10.0,
        'safety': {'fallen': true},
      });
      await Future<void>.delayed(Duration.zero);
      expect(accepted, isFalse);

      link.reply('robot.subscribe', {'accepted': true});
      final verified = await connected;
      expect(verified.hostname, 'local-fixture');
      expect(verified.protocol, RobotProtocol.api40);
      expect((await native.readStatus()).fallen, isTrue);
    },
  );

  test(
    'rejects a denied subscription despite an otherwise valid state',
    () async {
      final connected = native.connect();
      final check = expectLater(
        connected,
        throwsA(_failure(RobotFailure.invalidResponse)),
      );
      await _throughSubscribe(link);
      link.state({
        't': 10.0,
        'safety': {'fallen': false},
      });
      link.reply('robot.subscribe', {'accepted': false});
      await check;
      expect(link.requests.map((row) => row['method']), [
        'hello',
        'robot.subscribe',
      ]);
    },
  );

  test(
    'missing, malformed and non-notification frames do not verify the device',
    () async {
      var accepted = false;
      final connected = native.connect().then((result) {
        accepted = true;
        return result;
      });
      await _throughSubscribe(link);
      link.reply('robot.subscribe', {'accepted': true});
      for (final row in <JsonMap>[
        {
          'safety': {'fallen': false},
        },
        {
          't': double.nan,
          'safety': {'fallen': false},
        },
        {
          't': -1,
          'safety': {'fallen': false},
        },
        {'t': 1, 'safety': {}},
      ]) {
        link.state(row);
      }
      link.emit({
        'jsonrpc': '2.0',
        'id': 999,
        'method': 'robot.state',
        'params': {
          't': 500,
          'safety': {'fallen': true},
        },
      });
      await Future<void>.delayed(Duration.zero);
      expect(accepted, isFalse);
      link.state({
        't': 2.0,
        'safety': {'fallen': false},
        'future_extension': true,
      });
      await connected;
      expect((await native.readStatus()).statusTickMs, 2000);
    },
  );

  test(
    'ignores duplicate or backward device ticks and preserves unknown values',
    () async {
      final states = <RobotStatus>[];
      final stream = native.watchStatus().listen(states.add);
      addTearDown(stream.cancel);
      final connected = native.connect();
      await _throughSubscribe(link);
      link.reply('robot.subscribe', {'accepted': true});
      link.state({
        't': 10,
        'safety': {'fallen': false},
        'joints': [math.pi / 2, null, ...List.filled(13, 0)],
      });
      await connected;
      final first = await native.readStatus();
      expect(first.batteryVolts, isNull);
      expect(first.hottestServo, isNull);
      expect(first.imuReady, isNull);
      expect(first.joints, hasLength(15));
      expect(first.joints.first.angleDegrees, closeTo(90, 0.0001));
      expect(first.joints[1].angleDegrees, isNull);

      await link.expectRequest('robot.health', {});
      await link.expectRequest('robot.policies', {});
      link.reply('robot.health', {
        'battery': {'volts': 12.2},
        'imu': {'ready': true, 'frozen': true},
      });
      link.reply('robot.policies', {
        'skills': ['fixture_skill'],
      });
      expect(await native.readSkills(), ['fixture_skill']);

      link.state({
        't': 10,
        'safety': {'fallen': true},
      });
      link.state({
        't': 9,
        'safety': {'fallen': true},
      });
      link.state({
        't': 10.2,
        'safety': {'fallen': false},
        'joints': [0, 0],
        'imu': {
          'quat': [1, 0, 0, 0],
        },
      });
      await Future<void>.delayed(Duration.zero);
      expect(states.map((state) => state.statusTickMs), [10000, 10200]);
      final last = await native.readStatus();
      expect(last.fallen, isFalse);
      expect(last.joints, isEmpty);
      expect(last.batteryVolts, 12.2);
      expect(last.imuReady, isFalse);
      expect(last.rollDegrees, isNull);
      expect(last.pitchDegrees, isNull);
      expect(link.requests.map((row) => row['method']), [
        'hello',
        'robot.subscribe',
        'robot.health',
        'robot.policies',
      ]);
    },
  );

  test('health request measures the RPC independently of policy and cached reads', () async {
    final connected = native.connect();
    await _throughSubscribe(link);
    link.reply('robot.subscribe', {'accepted': true});
    link.state({'t': 1, 'safety': {'fallen': false}});
    await connected;
    await link.expectRequest('robot.health', {});
    expect((await native.readStatus()).healthLatency, isNull);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    link.reply('robot.health', {'healthy': true, 'battery': {'volts': 12.3}});
    await Future<void>.delayed(const Duration(milliseconds: 10));
    link.state({'t': 2, 'safety': {'fallen': false}});
    await Future<void>.delayed(Duration.zero);
    final status = await native.readStatus();
    expect(status.healthLatency, greaterThanOrEqualTo(const Duration(milliseconds: 55)));
    expect(status.batteryVolts, 12.3);
    link.reply('robot.policies', {'skills': <String>[]});
    await Future<void>.delayed(const Duration(milliseconds: 40));
    link.state({'t': 3, 'safety': {'fallen': false}});
    await Future<void>.delayed(Duration.zero);
    final fresh = await native.readStatus();
    expect(fresh.healthLatency, status.healthLatency);
    expect(fresh.healthAge, greaterThan(status.healthAge));
  });

  test(
    'an old endpoint reopening cannot resurrect a cancelled negotiation',
    () async {
      link.openGate = Completer<JsonMap>();
      final old = native.connect();
      final cancelled = expectLater(
        old,
        throwsA(_failure(RobotFailure.closed)),
      );
      await link.openStarted.future;
      await native.close();
      final replacement = _LocalLink();
      final fresh = Api40Session(endpoint, link: replacement);
      addTearDown(replacement.dispose);
      addTearDown(fresh.close);
      final attempt = fresh.connect();
      await _throughSubscribe(replacement);
      replacement.reply('robot.subscribe', {'accepted': true});
      replacement.state({
        't': 2,
        'safety': {'fallen': false},
      });
      await attempt;

      link.openGate!.complete({'api_version': 40, 'name': 'old-fixture'});
      link.state({
        't': 999,
        'safety': {'fallen': true},
      });
      await cancelled;
      expect(link.requests, isEmpty);
      expect((await fresh.readStatus()).statusTickMs, 2000);
      expect((await fresh.readStatus()).fallen, isFalse);
    },
  );

  test(
    'verified V340 remains on mobile HTTP and never opens the native link',
    () async {
      final fixture = await RunningFixture.start();
      var nativeLinkCount = 0;
      final adaptive = AdaptiveRobotApi(
        fixture.endpoint,
        api40LinkFactory: (_) {
          nativeLinkCount++;
          return link;
        },
      );
      addTearDown(adaptive.close);
      expect((await adaptive.connect()).version, '1.0.340');
      expect((await adaptive.readStatus()).batteryVolts, 7.4);
      expect(nativeLinkCount, 0);
    },
  );
}

const _updaterUnavailable = <String, Object?>{
  'code': -32603,
  'message': 'Updater is not answering: fixture connection refused',
};

Matcher _failure(RobotFailure kind) =>
    isA<RobotException>().having((error) => error.kind, 'kind', kind);

Future<void> _throughSubscribe(_LocalLink link) async {
  await link.expectRequest('hello', {'api_version': 40});
  link.reply('hello', {'api_version': 40, 'daemon_version': 'fixture'});
  await link.expectRequest('robot.subscribe', {'hz': 5});
}

class _LocalLink implements Api40Link {
  final _input = StreamController<JsonMap>.broadcast();
  final requests = <JsonMap>[];
  final _sent = <String, Completer<JsonMap>>{};
  final openStarted = Completer<void>();
  Completer<JsonMap>? openGate;
  JsonMap metadata = {'api_version': 40, 'name': 'local-fixture'};
  bool closed = false;

  @override
  Stream<JsonMap> get packets => _input.stream;

  @override
  Future<JsonMap> open(RobotEndpoint endpoint) async {
    openStarted.complete();
    return openGate == null ? metadata : await openGate!.future;
  }

  @override
  Future<void> send(JsonMap request) async {
    requests.add(request);
    final method = request['method'] as String;
    final arrived = _sent.putIfAbsent(method, Completer<JsonMap>.new);
    if (!arrived.isCompleted) arrived.complete(request);
  }

  Future<void> expectRequest(String method, JsonMap params) async {
    final request = await _sent
        .putIfAbsent(method, Completer<JsonMap>.new)
        .future
        .timeout(const Duration(seconds: 1));
    expect(request['jsonrpc'], '2.0');
    expect(request['id'], isA<int>());
    expect(request['params'], params);
  }

  void reply(String method, JsonMap result) => emit({
    'jsonrpc': '2.0',
    'id': requests.lastWhere((request) => request['method'] == method)['id'],
    'result': result,
  });

  void error(String method, JsonMap data, {JsonMap? result}) => emit({
    'jsonrpc': '2.0',
    'id': requests.lastWhere((request) => request['method'] == method)['id'],
    'error': data,
    'result': ?result,
  });

  void state(JsonMap params) =>
      emit({'jsonrpc': '2.0', 'method': 'robot.state', 'params': params});

  void emit(JsonMap packet) => _input.add(packet);

  @override
  Future<void> close() async {
    closed = true;
  }

  Future<void> dispose() => _input.close();
}
