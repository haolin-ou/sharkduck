import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'ble_provisioning.dart';

class AndroidBleProvisioningTransport implements BleProvisioningTransport {
  static const _channel = MethodChannel('sharkduck/ble-provisioning');
  static int _nextLinkId = 0;

  _AndroidGattLink? _current;

  @override
  Future<BleGattLink> open(String id) async {
    if (!Platform.isAndroid) {
      throw const BleProvisioningException(BleProvisioningFailure.unavailable);
    }
    final active = _AndroidGattLink(++_nextLinkId);
    _current = active;
    _channel.setMethodCallHandler(_event);
    try {
      final metadata = await _channel.invokeMapMethod<String, Object?>('open', {
        'candidate': id,
        'link': active.id,
      });
      if (!identical(_current, active) || active.closed) {
        throw const BleProvisioningException(
          BleProvisioningFailure.disconnected,
        );
      }
      active.version = metadata?['apiVersion'] as int? ?? 0;
      return active;
    } on PlatformException catch (error) {
      await active.close();
      throw BleProvisioningException(_platformFailure(error.code));
    } catch (_) {
      await active.close();
      rethrow;
    }
  }

  Future<void> _event(MethodCall call) async {
    final active = _current, args = call.arguments;
    if (active == null ||
        active.closed ||
        args is! Map ||
        args['link'] != active.id) {
      return;
    }
    if (call.method == 'data' && args['bytes'] is Uint8List) {
      active.data.add(args['bytes'] as Uint8List);
    } else if (call.method == 'closed') {
      active.finish();
    }
  }

  @override
  Future<void> cancel() async {
    final active = _current;
    _current = null;
    await active?.close();
  }

  static BleProvisioningFailure _platformFailure(String code) => switch (code) {
    'permission' => BleProvisioningFailure.permission,
    'disabled' => BleProvisioningFailure.disabled,
    'busy' => BleProvisioningFailure.busy,
    'unsupported' => BleProvisioningFailure.unsupported,
    'timeout' => BleProvisioningFailure.timedOut,
    'disconnected' => BleProvisioningFailure.disconnected,
    _ => BleProvisioningFailure.unavailable,
  };
}

class _AndroidGattLink implements BleGattLink {
  _AndroidGattLink(this.id);

  final int id;
  final data = StreamController<Uint8List>.broadcast(sync: true);
  bool closed = false;
  int version = 0;

  @override
  int get apiVersion => version;

  @override
  // Android may pair while handling a protected read. Its success does not
  // attest to the current encryption state when the caller later writes.
  bool get encryptionVerified => false;

  @override
  Stream<Uint8List> get notifications => data.stream;

  @override
  Future<void> write(Uint8List bytes) async {
    if (closed) {
      throw const BleProvisioningException(BleProvisioningFailure.disconnected);
    }
    try {
      await AndroidBleProvisioningTransport._channel.invokeMethod<void>(
        'write',
        {'link': id, 'bytes': bytes},
      );
    } on PlatformException catch (error) {
      throw BleProvisioningException(
        AndroidBleProvisioningTransport._platformFailure(error.code),
      );
    }
  }

  void finish() {
    if (closed) return;
    closed = true;
    unawaited(data.close());
  }

  @override
  Future<void> close() async {
    if (closed) return;
    finish();
    try {
      await AndroidBleProvisioningTransport._channel.invokeMethod<void>(
        'close',
        {'link': id},
      );
    } on PlatformException catch (_) {
      // Activity teardown may already have closed the handle.
    }
  }
}
