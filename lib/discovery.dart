import 'dart:io';

import 'package:flutter/services.dart';

import 'robot_api.dart';

class BleRobotCandidate {
  const BleRobotCandidate({
    required this.id,
    this.name,
    this.endpoint,
    this.connectable = true,
    this.native = false,
    this.nameComplete = true,
  });

  final String id;
  final String? name;
  final RobotEndpoint? endpoint;
  final bool connectable, nameComplete, native;
}

abstract interface class DeviceDiscovery {
  Future<List<RobotEndpoint>> scan();
  Future<void> cancel();
}

abstract interface class ProvisionableDeviceDiscovery
    implements DeviceDiscovery {
  Future<List<BleRobotCandidate>> scanRobots();
}

/// May look for nearby devices without showing permission prompts.
abstract interface class PassiveDeviceDiscovery
    implements ProvisionableDeviceDiscovery {
  Future<List<BleRobotCandidate>> scanAutomatically();
}

class AndroidDeviceDiscovery implements PassiveDeviceDiscovery {
  const AndroidDeviceDiscovery();

  static const _channel = MethodChannel('sharkduck/discovery');

  static Future<void> openSettings({required bool app}) =>
      _channel.invokeMethod<void>('openSettings', app);

  @override
  Future<List<BleRobotCandidate>> scanAutomatically() =>
      scanRobots(automatic: true);

  @override
  Future<List<RobotEndpoint>> scan() async =>
      {for (final candidate in await scanRobots()) ?candidate.endpoint}
          .toList();

  @override
  Future<List<BleRobotCandidate>> scanRobots({bool automatic = false}) async {
    if (!Platform.isAndroid) return const [];
    final found =
        await _channel.invokeListMethod<Object?>('scanRobots', automatic) ??
        const [];
    return [for (final value in found) ?_candidate(value)];
  }

  BleRobotCandidate? _candidate(Object? value) {
    if (value is! Map) return null;
    final id = value['id'], ip = value['address'];
    if (id is! String || id.isEmpty || id.length > 80) return null;
    final endpoint = ip is String && RobotEndpoint.isLanAddress(ip)
        ? RobotEndpoint.parse(ip)
        : null;
    if (endpoint == null && value['native'] != true) return null;
    final name = safeString(value['name'])?.trim();
    return BleRobotCandidate(
      id: id,
      name: name == '' ? null : name,
      endpoint: endpoint,
      native: value['native'] == true,
      connectable: value['connectable'] == true,
      nameComplete: value['nameComplete'] == true,
    );
  }

  @override
  Future<void> cancel() async {
    if (Platform.isAndroid) await _channel.invokeMethod<void>('cancel');
  }
}
