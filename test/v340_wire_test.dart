import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sharkduck/robot_api.dart';

import 'support/running_fixture.dart';

const _client = 'wire_client';
const _action = '/api/mobile/sharkduck/action';
const _heldInput = InputFrame(ly: 0.45, rx: -0.3);

void main() {
  late RunningFixture fixture;
  late RobotApi api;

  setUp(() async {
    fixture = await RunningFixture.start();
    api = RobotApi(fixture.endpoint);
    addTearDown(api.close);
  });

  test('V340 hello cookie authenticates status and legacy requests', () async {
    final hello = await api.connect();
    expect(hello.version, '1.0.340');
    expect(hello.hostname, 'fixture-duck');
    expect((await api.readStatus()).batteryVolts, 7.4);
    expect((await api.readCapabilities()).timedInput, isFalse);
    expect((await api.prepareControl(_client, 1)).accepted, isTrue);
    expect((await api.sendFrame(_client, 2, _heldInput)).inputActive, isTrue);
    expect((await api.release(_client, 3)).accepted, isTrue);

    final sent = await fixture.rows('frames');
    expect(sent.map((row) => row['action']), [
      'connect',
      'webpad_state',
      'release',
    ]);
    expect(sent.map((row) => row['session']).toSet(), hasLength(1));
    expect(sent[1]['axes'], containsPair('ly', 0.45));
  });

  test(
    'SSE preserves zero, missing fields, and fresh joint projection',
    () async {
      await api.connect();
      final events = StreamIterator(api.watchStatus());
      addTearDown(events.cancel);
      expect(await events.moveNext(), isTrue);
      expect(events.current.batteryVolts, 7.4);

      await fixture.scenario({
        'status': {
          'timestamp': 101,
          'battery_v': 0,
          'imu_ready': null,
          'sharkduck': {
            'fresh': true,
            'joints': [
              {'id': 1, 'name': 'zero', 'angle_deg': 0},
              {'id': 2, 'name': 'unknown', 'angle_deg': null},
            ],
          },
        },
      });
      expect(await events.moveNext(), isTrue);
      expect(events.current.batteryVolts, 0);
      expect(events.current.imuReady, isNull);
      expect(events.current.joints.map((joint) => joint.angleDegrees), [
        0,
        null,
      ]);

      await fixture.scenario({
        'status': {
          'timestamp': 102,
          'sharkduck': {
            'fresh': false,
            'joints': [
              {'id': 1, 'name': 'stale', 'angle_deg': 24},
            ],
          },
        },
      });
      expect(await events.moveNext(), isTrue);
      expect(events.current.jointStatusFresh, isFalse);
      expect(events.current.joints.single.angleDegrees, isNull);
      await fixture.scenario({'drop_streams': true});
      expect(await events.moveNext(), isFalse);
    },
  );

  test(
    'timed frames renew one held input and release fences older replies',
    () async {
      await fixture.scenario({'extension': true});
      await api.connect();
      expect((await api.readCapabilities()).timedInput, isTrue);
      var permit = (await api.arm(_client, 1)).permit!;
      final used = <String>{permit};
      for (var order = 2; order <= 5; order++) {
        await fixture.scenario({'advance_ms': 120});
        final response = await api.timedFrame(
          _client,
          order,
          permit,
          _heldInput,
        );
        expect(response.accepted, isTrue);
        permit = response.permit!;
        expect(used.add(permit), isTrue);
      }
      await api.timedRelease(_client, 6);
      await expectLater(
        api.timedFrame(_client, 7, permit, _heldInput),
        throwsA(isA<RobotException>()),
      );
      final accepted = (await fixture.rows('actions'))
          .where((row) => row['accepted'] == true);
      expect(
        accepted.map((row) => (row['axes'] as JsonObject)['ly']),
        List.filled(4, 0.45),
      );
      expect(await fixture.rows('timed_releases'), hasLength(1));
    },
  );

  test(
    'retained robot-local physical controller rejects remote sequences',
    () async {
      await fixture.scenario({'extension': true});
      await api.connect();
      final permit = (await api.arm(_client, 1)).permit!;
      await fixture.scenario({'physical': true});
      expect((await api.readStatus()).physicalGamepad, isTrue);
      await expectLater(
        api.timedFrame(_client, 2, permit, _heldInput),
        throwsA(isA<RobotException>()),
      );
      await fixture.scenario({'physical': false});
      await expectLater(
        api.timedFrame(_client, 3, permit, _heldInput),
        throwsA(isA<RobotException>()),
      );
      expect((await fixture.rows('actions')).map((row) => row['accepted']), [
        false,
        false,
      ]);
    },
  );

  test(
    'an unrecognized credential in an HTTP error stays out of public text',
    () async {
      await fixture.scenario({
        'fault': {
          'path': '/api/mobile/hello',
          'code': 503,
          'body': {
            'error':
                'token=sharkduck-test-secret&password=synthetic-passphrase',
          },
        },
      });
      await expectLater(
        api.connect(),
        throwsA(
          isA<RobotException>()
              .having(
                (error) => error.toString(),
                'public error',
                isNot(contains('test-secret')),
              )
              .having(
                (error) => error.toString(),
                'public error',
                isNot(contains('synthetic-passphrase')),
              ),
        ),
      );
    },
  );

  test(
    'a lost discrete action response is visible and leaves one wire request',
    () async {
      await fixture.scenario({
        'extension': true,
        'status': {
          'sharkduck': {'fresh': true},
        },
      });
      await api.connect();
      final permit = (await api.arm(_client, 1)).permit!;
      await fixture.scenario({
        'fault': {'path': _action, 'drop_reply': true},
      });
      await expectLater(
        api.perform(_client, 2, permit, RobotCommand.prepareHome),
        throwsA(isA<RobotException>()),
      );
      final received = await fixture.rows('actions');
      expect(received, hasLength(1));
      expect(received.single, containsPair('operation', 'prepare_home'));
      expect(received.single, containsPair('accepted', true));
    },
  );

  test('a 2xx response needs an explicit boolean action receipt', () async {
    await fixture.scenario({'extension': true});
    await api.connect();
    for (final malformed in <JsonObject>[
      {},
      {'accepted': 'true'},
      {'accepted': 1},
    ]) {
      await fixture.scenario({
        'fault': {'path': _action, 'code': 200, 'body': malformed},
      });
      try {
        final reply = await api.perform(
          _client,
          1,
          'fixture-permit',
          RobotCommand.stand,
        );
        expect(reply.accepted, isFalse, reason: 'Malformed receipt $malformed');
      } on RobotException catch (error) {
        expect(
          error.kind,
          anyOf(RobotFailure.invalidResponse, RobotFailure.rejected),
        );
      }
    }
  });
}
