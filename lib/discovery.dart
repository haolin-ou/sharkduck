import 'dart:io';

import 'package:flutter/services.dart';

import 'robot_api.dart';

abstract interface class DeviceDiscovery {
  Future<List<RobotEndpoint>> scan();
  Future<void> cancel();
}

class AndroidDeviceDiscovery implements DeviceDiscovery {
  const AndroidDeviceDiscovery();

  static const _channel = MethodChannel('sharkduck/discovery');

  @override
  Future<List<RobotEndpoint>> scan() async {
    if (!Platform.isAndroid) return const [];
    final found = await _channel.invokeListMethod<String>('scan') ?? const [];
    return found
        .where(RobotEndpoint.isLanAddress)
        .map(RobotEndpoint.parse)
        .toSet()
        .toList();
  }

  @override
  Future<void> cancel() async {
    if (Platform.isAndroid) await _channel.invokeMethod<void>('cancel');
  }
}
