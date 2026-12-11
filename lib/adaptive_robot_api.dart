import 'dart:async';

import 'api40_session.dart';
import 'robot_api.dart';

/// Uses the original mobile protocol when positively identified. The stock
/// API 40 link is a separate, read-only mode on the same selected host.
class AdaptiveRobotApi extends RobotApi {
  AdaptiveRobotApi(
    this.target, {
    Api40Link Function(RobotEndpoint)? api40LinkFactory,
  }) : _makeLink = api40LinkFactory,
       super(target.port == 8080 ? RobotEndpoint.parse(target.host) : target);

  final RobotEndpoint target;
  final Api40Link Function(RobotEndpoint)? _makeLink;
  Api40Session? _native, _identityProbe;
  bool _closed = false;

  @override
  bool get permitsHttpWrites =>
      !_closed && _native == null && verifiedMobileHealth;

  @override
  Future<RobotHello> connect() async {
    try {
      return await super.connect();
    } on RobotException catch (error) {
      if (_closed ||
          verifiedMobileHealth ||
          (target.port != 8091 && target.port != 8080) ||
          (error.kind != RobotFailure.unavailable &&
              error.kind != RobotFailure.timeout &&
              error.kind != RobotFailure.invalidResponse)) {
        rethrow;
      }
    }
    if (_closed) throw const RobotException(RobotFailure.closed);
    final native = Api40Session(target, link: _makeLink?.call(target));
    _native = native;
    return native.connect();
  }

  Future<RobotHello> verifyNativeIdentity() async {
    if (_closed) throw const RobotException(RobotFailure.closed);
    final probe = Api40Session(target, link: _makeLink?.call(target));
    _identityProbe = probe;
    try {
      return await probe.connect();
    } finally {
      _identityProbe = null;
      await probe.close();
    }
  }

  @override
  Future<RobotStatus> readStatus() =>
      _native?.readStatus() ?? super.readStatus();

  @override
  Stream<RobotStatus> watchStatus() =>
      _native?.watchStatus() ?? super.watchStatus();

  @override
  Future<RobotCapabilities> readCapabilities() async {
    if (_native != null) return const RobotCapabilities();
    return super.readCapabilities();
  }

  @override
  Future<List<String>> readSkills() =>
      _native?.readSkills() ?? super.readSkills();

  @override
  void close() {
    _closed = true;
    unawaited(_native?.close());
    unawaited(_identityProbe?.close());
    super.close();
  }
}
