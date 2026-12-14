import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sharkduck/robot_api.dart';
import 'package:sharkduck/robot_session.dart';

import 'support/running_fixture.dart';

const _hello = '/api/mobile/hello';
const _status = '/api/mobile/status';
const _capabilities = '/api/mobile/sharkduck/capabilities';
const _arm = '/api/mobile/sharkduck/arm';
const _action = '/api/mobile/sharkduck/action';
const _held = InputFrame(ly: 0.45);

void main() {
  late RunningFixture fixture;
  late RobotSession session;

  setUp(() async {
    fixture = await RunningFixture.start();
    session = RobotSession(inputInterval: const Duration(milliseconds: 70));
    addTearDown(session.dispose);
  });

  Future<void> connectAdapted() async {
    await fixture.scenario({'extension': true});
    await session.connect(fixture.endpoint);
    await waitUntil(() => session.canDrive);
  }

  Future<List<JsonObject>> acceptedActions() async {
    final rows = await fixture.rows('actions');
    return rows.where((row) => row['accepted'] == true).toList();
  }

  test('cancel settles while hello is blocked and late failure cannot override retry', () async {
    await fixture.scenario({
      'fault': {'path': _hello, 'gate': 'old-hello', 'code': 503},
    });
    final old = session.connect(fixture.endpoint);
    await fixture.waitForRequest(_hello);
    expect(session.state, RobotConnectionState.connecting);
    await session.cancelConnect().timeout(const Duration(seconds: 1));
    expect(session.state, RobotConnectionState.disconnected);

    final replacement = await RunningFixture.start();
    await session.connect(replacement.endpoint);
    expect(session.state, RobotConnectionState.connected);
    expect(session.endpoint, replacement.endpoint);

    await fixture.scenario({'open_gate': 'old-hello'});
    await old.timeout(const Duration(seconds: 1));
    expect(session.state, RobotConnectionState.connected);
    expect(session.endpoint, replacement.endpoint);
    expect(session.feedback, isNull);
  });

  test('status latency measures a delayed HTTP response and clears on disconnect', () async {
    await fixture.scenario({
      'fault': {'path': _status, 'gate': 'status-latency'},
    });
    final connected = session.connect(fixture.endpoint);
    await fixture.waitForRequest(_status);
    expect(session.requestLatency, isNull);
    await Future<void>.delayed(const Duration(milliseconds: 75));
    await fixture.scenario({'open_gate': 'status-latency'});
    await connected;
    expect(session.requestLatency, greaterThanOrEqualTo(const Duration(milliseconds: 70)));
    await session.disconnect();
    expect(session.requestLatency, isNull);
    expect(session.meterVoltage, isNull);
  });

  test('current hello failures remain observable', () async {
    await fixture.scenario({
      'fault': {'path': _hello, 'code': 503},
    });
    await session.connect(fixture.endpoint);
    expect(session.state, RobotConnectionState.failed);
    expect(session.feedback, isNotEmpty);
    expect(session.authority, ControlAuthority.unavailable);
    await session.disconnect();
  });

  test(
    'capability timeout or error can be retried within the verified session',
    () async {
      await fixture.scenario({
        'extension': true,
        'fault': {
          'path': _capabilities,
          'gate': 'initial-capability',
          'code': 503,
        },
      });
      await session.connect(fixture.endpoint);
      await fixture.waitForRequest(_capabilities);
      final generation = session.connectionGeneration;
      expect(session.hasVerifiedConnection, isTrue);
      expect(session.capabilityState, RobotCapabilityState.checking);
      expect(session.canDrive, isFalse);

      await fixture.scenario({'open_gate': 'initial-capability'});
      await waitUntil(
        () => session.capabilityState == RobotCapabilityState.failed,
      );
      expect(session.state, RobotConnectionState.connected);
      expect(session.canDrive, isFalse);

      await session.retryCapabilities();
      expect(session.capabilityState, RobotCapabilityState.available);
      expect(session.canDrive, isTrue);
      expect(session.connectionGeneration, generation);
      final requests =
          (await fixture.observations())['requests'] as List<dynamic>;
      expect(requests.where((path) => path == _hello), hasLength(1));
      expect(requests.where((path) => path == _capabilities), hasLength(2));
    },
  );

  test(
    'a malformed capability reply is distinct from a missing adapter',
    () async {
      await fixture.scenario({
        'extension': true,
        'fault': {
          'path': _capabilities,
          'code': 200,
          'body': {'version': 1, 'commands': [], 'timed_input': 'yes'},
        },
      });
      await session.connect(fixture.endpoint);
      await waitUntil(
        () => session.capabilityState != RobotCapabilityState.checking,
      );
      expect(session.capabilityState, RobotCapabilityState.failed);
      expect(session.hasVerifiedConnection, isTrue);
      expect(session.canDrive, isFalse);
    },
  );

  test('hello alone does not verify an invalid status response', () async {
    await fixture.scenario({
      'fault': {
        'path': _status,
        'code': 200,
        'body': {'hostname': 'fake'},
      },
    });
    await session.connect(fixture.endpoint);
    expect(session.state, RobotConnectionState.failed);
    expect(session.hasVerifiedConnection, isFalse);
    expect(session.capabilityState, RobotCapabilityState.idle);
    await session.disconnect();
  });

  test(
    'stock V340 remains read-only, including direct session input attempts',
    () async {
      await session.connect(fixture.endpoint);
      await waitUntil(
        () => session.capabilityState == RobotCapabilityState.missing,
      );
      expect(session.hasVerifiedConnection, isTrue);
      expect(session.state, RobotConnectionState.connected);
      expect(session.authority, ControlAuthority.unavailable);
      session.setInput(_held);
      expect(
        await session.perform(RobotCommand.stand),
        CommandOutcome.unsupported,
      );
      expect(await fixture.rows('frames'), isEmpty);
      expect(await fixture.rows('arms'), isEmpty);
      expect(await fixture.rows('actions'), isEmpty);
    },
  );

  test(
    'a steady held gesture renews and old intent stays clear after suspend',
    () async {
      await connectAdapted();
      session.setInput(_held);
      await waitUntil(() async => (await acceptedActions()).length >= 4);
      final first = await acceptedActions();
      expect(first.map((row) => (row['axes'] as JsonObject)['ly']).toSet(), {
        0.45,
      });
      expect(await fixture.rows('arms'), hasLength(1));
      final version = session.inputResetVersion;

      await session.suspend();
      expect(session.state, RobotConnectionState.suspended);
      expect(session.inputResetVersion, greaterThan(version));
      expect(await fixture.rows('timed_releases'), isNotEmpty);
      final beforeResume = (await acceptedActions()).length;

      await session.resume();
      await waitUntil(() => session.canDrive);
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(await acceptedActions(), hasLength(beforeResume));
      expect(await fixture.rows('arms'), hasLength(1));

      session.setInput(_held);
      await waitUntil(
        () async => (await acceptedActions()).length > beforeResume,
      );
      expect(await fixture.rows('arms'), hasLength(2));
    },
  );

  test(
    'physical preemption while arm reply is pending retires the remote gesture',
    () async {
      await connectAdapted();
      await fixture.scenario({
        'fault': {'path': _arm, 'reply_gate': 'old-arm'},
      });
      final oldVersion = session.inputResetVersion;
      session.setInput(_held);
      await waitUntil(() async => (await fixture.rows('arms')).length == 1);

      await fixture.scenario({'physical': true});
      await waitUntil(() => session.authority == ControlAuthority.physical);
      expect(session.inputResetVersion, greaterThan(oldVersion));
      await fixture.scenario({'physical': false, 'open_gate': 'old-arm'});
      await waitUntil(() => session.canDrive);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(await fixture.rows('actions'), isEmpty);
      expect(await fixture.rows('arms'), hasLength(1));

      session.setInput(_held);
      await waitUntil(() async => (await acceptedActions()).isNotEmpty);
      expect(await fixture.rows('arms'), hasLength(2));
    },
  );

  test(
    'lost release plus delayed expired frame cannot restore old input',
    () async {
      await connectAdapted();
      await fixture.scenario({
        'fault': {'path': _action, 'gate': 'old-frame'},
      });
      session.setInput(_held);
      await fixture.waitForRequest(_action);
      await fixture.scenario({
        'fault': {'path': '/api/mobile/sharkduck/release', 'drop': true},
      });

      await session.stopInput();
      await fixture.scenario({'advance_ms': 350, 'open_gate': 'old-frame'});
      await waitUntil(() async => (await fixture.rows('actions')).isNotEmpty);
      expect(await acceptedActions(), isEmpty);
      expect(await fixture.rows('arms'), hasLength(1));
    },
  );

  test(
    'disconnect and reconnect never replay the previous held input',
    () async {
      await connectAdapted();
      session.setInput(_held);
      await waitUntil(() async => (await acceptedActions()).isNotEmpty);
      final previousVersion = session.inputResetVersion;
      await fixture.scenario({
        'status': {'online': false},
      });
      await waitUntil(() => session.status?.online == false);
      expect(session.inputResetVersion, greaterThan(previousVersion));
      expect(session.authority, ControlAuthority.unavailable);

      await waitUntil(
        () async => (await fixture.rows('timed_releases')).isNotEmpty,
      );
      final stopped = (await acceptedActions()).length;
      await fixture.scenario({
        'status': {'online': true},
      });
      await waitUntil(() => session.canDrive);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(await acceptedActions(), hasLength(stopped));
      expect(await fixture.rows('arms'), hasLength(1));
    },
  );

  test('a late telemetry sample does not replace a newer one', () async {
    await fixture.scenario({
      'status': {'timestamp': 300},
    });
    await connectAdapted();
    await fixture.scenario({
      'status': {'timestamp': 301, 'battery_v': 6.7},
    });
    await waitUntil(() => session.status?.batteryVolts == 6.7);
    await fixture.scenario({
      'status': {'timestamp': 300, 'battery_v': 8.2},
    });
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(session.status?.batteryVolts, 6.7);
  });

  test(
    'diagnostics omits endpoint, identity, and injected server secrets',
    () async {
      await fixture.scenario({
        'status': {
          'firmware': 'http://secret.local/?password=credential-marker',
          'hostname': 'identity-marker',
          'message': 'token=permit-marker',
        },
      });
      await session.connect(fixture.endpoint);
      final output = session.sanitizedDiagnostics();
      expect(output, contains('连接状态 已连接'));
      expect(output, contains('连接尝试 1'));
      expect(output, matches(RegExp(r'遥测接收 [1-9]\d*')));
      for (final secret in [
        '127.0.0.1',
        'identity-marker',
        'credential-marker',
        'permit-marker',
        'secret.local',
      ]) {
        expect(output, isNot(contains(secret)));
      }
    },
  );

  test(
    'a connected App cannot start motion using an aged servo sample',
    () async {
      await connectAdapted();
      await fixture.scenario({
        'status': {'servo_sample_fresh': false, 'servo_sample_age_ms': 10000},
      });
      await waitUntil(() => session.status?.servoSampleFresh == false);
      session.setInput(_held);
      await Future<void>.delayed(const Duration(milliseconds: 170));
      expect(await fixture.rows('arms'), isEmpty);
      expect(await fixture.rows('actions'), isEmpty);
    },
  );

  test(
    'a late action acknowledgement cannot report acceptance on another robot',
    () async {
      final replacement = await RunningFixture.start();
      final first = _DelayedActionApi(fixture.endpoint);
      final owner = RobotSession(
        apiFactory: (endpoint) =>
            endpoint == fixture.endpoint ? first : RobotApi(endpoint),
      );
      addTearDown(owner.dispose);
      await fixture.scenario({
        'extension': true,
        'status': {
          'sharkduck': {
            'fresh': true,
            'homed': true,
            'policy_enabled': false,
            'torque_state': 'on',
          },
        },
      });
      await owner.connect(fixture.endpoint);
      await waitUntil(() => owner.canPerform(RobotCommand.stand));
      final operation = owner.perform(RobotCommand.stand);
      await first.submitted.future.timeout(const Duration(seconds: 1));
      await owner.connect(replacement.endpoint);
      first.reply.complete(const ControlReply(accepted: true));
      expect(await operation, isNot(CommandOutcome.accepted));
      expect(owner.endpoint, replacement.endpoint);
      expect(owner.feedback, isNot(contains('已受理')));
    },
  );

  test(
    'diagnostics does not accept an arbitrary alphanumeric device label',
    () async {
      const secret = 'SensitiveAlpha999';
      await fixture.scenario({
        'status': {'firmware': secret},
      });
      await session.connect(fixture.endpoint);
      expect(session.sanitizedDiagnostics(), isNot(contains(secret)));
    },
  );

  test(
    'wall-clock fallback yields to the device monotonic status domain',
    () async {
      await fixture.scenario({
        'extension': true,
        'status': {
          'timestamp': 400,
          'battery_v': 7.1,
          'sharkduck': {'status_tick_ms': 12345, 'sample_tick_ms': 12345},
        },
        'fault': {
          'path': '/api/mobile/status',
          'code': 200,
          'body': {'online': true, 'timestamp': 1700000000, 'battery_v': 6.8},
        },
      });
      await session.connect(fixture.endpoint);
      await waitUntil(() => session.status?.statusTickMs == 12345);
      expect(session.status?.batteryVolts, 7.1);
      expect(session.status?.sampleTickMs, 12345);
    },
  );

  test('a newer status envelope cannot revive an older joint sample', () async {
    await fixture.scenario({
      'status': {
        'timestamp': 400,
        'sharkduck': {
          'status_tick_ms': 1000,
          'sample_tick_ms': 1000,
          'joints': [
            {'id': 1, 'name': 'stable', 'angle_deg': 12},
          ],
        },
      },
    });
    await connectAdapted();
    expect(session.status?.joints.single.angleDegrees, 12);
    await fixture.scenario({
      'status': {
        'timestamp': 401,
        'sharkduck': {
          'status_tick_ms': 1010,
          'sample_tick_ms': 980,
          'joints': [
            {'id': 1, 'name': 'old', 'angle_deg': 45},
          ],
        },
      },
    });
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(session.jointTelemetryFresh, isFalse);
    expect(session.canDrive, isFalse);
  });

  test(
    'frame acknowledgement without explicit ownership never claims control',
    () async {
      await connectAdapted();
      await fixture.scenario({
        'fault': {
          'path': _action,
          'code': 200,
          'body': {'accepted': true, 'permit': 'synthetic-next-token'},
        },
      });
      final reset = session.inputResetVersion;
      session.setInput(_held);
      await fixture.waitForRequest(_action);
      await waitUntil(() => session.inputResetVersion > reset);
      expect(session.authority, isNot(ControlAuthority.local));
      expect(await fixture.rows('timed_releases'), isNotEmpty);
    },
  );
}

class _DelayedActionApi extends RobotApi {
  _DelayedActionApi(super.endpoint);

  final submitted = Completer<void>();
  final reply = Completer<ControlReply>();

  @override
  Future<ControlReply> perform(
    String client,
    int seq,
    String permit,
    RobotCommand command, {
    InputCancellation? cancellation,
  }) {
    submitted.complete();
    return reply.future;
  }
}
