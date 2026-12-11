import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'app_strings.dart';
import 'lan_webrtc.dart';
import 'robot_api.dart';

enum VideoPhase { idle, connecting, live, failed }

abstract class RobotVideo extends ChangeNotifier {
  VideoPhase get phase;
  String? get message;
  int get quarterTurns;
  int? get width;
  int? get height;

  Future<void> start(RobotEndpoint endpoint);
  Future<void> stop();
  void rotate();
  Widget view();
}

class WebRtcRobotVideo extends RobotVideo {
  WebRtcRobotVideo({this.strings = AppStrings.zh});

  AppStrings strings;
  _VideoAttempt? _attempt;
  VideoPhase _phase = VideoPhase.idle;
  LocalizedAppMessage? _message;
  int _rotation = 0, _manualRotation = 0;
  int? _width, _height;
  bool _disposed = false;

  @override
  VideoPhase get phase => _phase;
  @override
  String? get message => _message?.call(strings);
  @override
  int get quarterTurns => (_rotation + _manualRotation) % 4;
  @override
  int? get width => _width;
  @override
  int? get height => _height;

  @override
  Future<void> start(RobotEndpoint endpoint) async {
    if (_disposed) return;
    final previous = _attempt;
    final next = _VideoAttempt();
    _attempt = next;
    unawaited(previous?.close());
    _phase = VideoPhase.connecting;
    _message = null;
    _rotation = 0;
    _width = null;
    _height = null;
    notifyListeners();

    next.timeout = Timer(
      const Duration(seconds: 18),
      () => _fail(next, (strings) => strings.videoTimeout),
    );
    try {
      await next.renderer.initialize();
      next.rendererReady = true;
      next.renderer.onFirstFrameRendered = () {
        if (!_current(next) || next.renderer.srcObject == null) return;
        next.timeout?.cancel();
        _phase = VideoPhase.live;
        notifyListeners();
      };
      if (!_current(next)) {
        await next.disposeRenderer();
        return;
      }
      final link = LanWebRtc(
        onFailure: (failure) => _fail(
          next,
          (strings) => switch (failure) {
            LanPeerFailure.negotiation => strings.videoNegotiationFailed,
            LanPeerFailure.disconnected => strings.videoSignalingDisconnected,
            LanPeerFailure.sessionEnded => strings.videoSessionEnded,
            LanPeerFailure.transport => strings.videoTransportLost,
            _ => strings.videoSignalingUnavailable,
          },
        ),
        onTrack: (event) => unawaited(_attach(next, event)),
        onDataChannel: (channel) {
          channel.onMessage = (packet) {
            if (_current(next) && !packet.isBinary) _metadata(packet.text);
          };
        },
      );
      next.link = link;
      await link.start(endpoint);
    } catch (_) {
      _fail(next, (strings) => strings.videoCameraUnavailable);
    }
  }

  Future<void> _attach(_VideoAttempt attempt, RTCTrackEvent event) async {
    if (!_current(attempt) || event.track.kind != 'video') return;
    try {
      var stream = event.streams.isEmpty ? null : event.streams.first;
      if (stream == null) {
        stream = await createLocalMediaStream('sharkduck-inbound');
        if (!_current(attempt)) {
          await stream.dispose();
          return;
        }
        attempt.inboundStream = stream;
        await stream.addTrack(event.track);
      }
      if (!_current(attempt)) return;
      attempt.renderer.srcObject = stream;
      notifyListeners();
    } catch (_) {
      _fail(attempt, (strings) => strings.videoNegotiationFailed);
    }
  }

  void _metadata(String message) {
    if (message.length > 16384) return;
    try {
      final json = asMap(jsonDecode(message));
      if (json?['method'] != 'media.video') return;
      final params = asMap(json?['params']);
      final width = params?['width'],
          height = params?['height'],
          angle = params?['rotate'];
      if (width is int && width > 0 && width <= 8192) _width = width;
      if (height is int && height > 0 && height <= 8192) _height = height;
      if (angle is int && angle % 90 == 0) _rotation = (angle ~/ 90) % 4;
      notifyListeners();
    } on FormatException {
      // Metadata is optional. A malformed notification leaves video playing.
    }
  }

  bool _current(_VideoAttempt attempt) =>
      !_disposed && identical(_attempt, attempt);

  void _fail(_VideoAttempt attempt, LocalizedAppMessage detail) {
    if (!_current(attempt)) return;
    _attempt = null;
    _phase = VideoPhase.failed;
    _message = detail;
    notifyListeners();
    unawaited(attempt.close());
  }

  @override
  void rotate() {
    _manualRotation = (_manualRotation + 1) % 4;
    notifyListeners();
  }

  @override
  Widget view() {
    final attempt = _attempt;
    if (attempt == null ||
        !attempt.rendererReady ||
        attempt.renderer.srcObject == null) {
      return const SizedBox.expand();
    }
    return RotatedBox(
      quarterTurns: quarterTurns,
      child: RTCVideoView(
        attempt.renderer,
        objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
      ),
    );
  }

  @override
  Future<void> stop() async {
    final attempt = _attempt;
    _attempt = null;
    _phase = VideoPhase.idle;
    _message = null;
    if (!_disposed) notifyListeners();
    await attempt?.close();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(stop());
    super.dispose();
  }
}

class _VideoAttempt {
  final renderer = RTCVideoRenderer();
  LanWebRtc? link;
  Timer? timeout;
  MediaStream? inboundStream;
  bool rendererReady = false, rendererDisposed = false;

  Future<void> close() async {
    timeout?.cancel();
    await _bestEffort(() => link?.close());
    await _bestEffort(disposeRenderer);
    await _bestEffort(() => inboundStream?.dispose());
  }

  Future<void> _bestEffort(Future<dynamic>? Function() cleanup) async {
    try {
      await cleanup();
    } catch (_) {
      // A plugin failure must not skip the remaining resources.
    }
  }

  Future<void> disposeRenderer() async {
    if (!rendererReady || rendererDisposed) return;
    rendererDisposed = true;
    renderer.srcObject = null;
    await renderer.dispose();
  }
}
