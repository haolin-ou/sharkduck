import 'dart:io';

import 'package:flutter/services.dart';

import 'robot_api.dart';

class RecentDevice {
  const RecentDevice({
    required this.endpoint,
    required this.nickname,
    this.serial,
  });

  final RobotEndpoint endpoint;
  final String nickname;
  final String? serial;
  String? get verifiedSerial => usableSerial(serial);
}

abstract interface class RecentDeviceStore {
  Future<RecentDevice?> load();
  Future<void> save(RecentDevice device);
  Future<void> clear();
}

class AndroidRecentDeviceStore implements RecentDeviceStore {
  const AndroidRecentDeviceStore();

  static const _channel = MethodChannel('sharkduck/recent-device');

  @override
  Future<RecentDevice?> load() async {
    if (!Platform.isAndroid) return null;
    final data = await _channel.invokeMapMethod<String, String>('load');
    final address = data?['address'];
    final nickname = safeString(data?['nickname'])?.trim();
    if (address == null || nickname == null || nickname.isEmpty) return null;
    try {
      return RecentDevice(
        endpoint: RobotEndpoint.parse(address),
        nickname: nickname,
        serial: usableSerial(data?['serial']),
      );
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> save(RecentDevice device) async {
    if (!Platform.isAndroid) return;
    await _channel.invokeMethod<void>('save', {
      'address': device.endpoint.toString(),
      'nickname': device.nickname,
      if (device.verifiedSerial != null) 'serial': device.verifiedSerial,
    });
  }

  @override
  Future<void> clear() async {
    if (Platform.isAndroid) await _channel.invokeMethod<void>('clear');
  }
}
