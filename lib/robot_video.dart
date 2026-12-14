import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
// The public track interface omits the native peer ID for streamless tracks.
// This adapter is pinned to flutter_webrtc 1.7.0 in pubspec.yaml.
// ignore: implementation_imports
import 'package:flutter_webrtc/src/native/media_stream_track_impl.dart'
    show MediaStreamTrackNative;

import 'app_strings.dart';
import 'lan_webrtc.dart';
import 'robot_api.dart';

enum VideoPhase { idle, connecting, live, failed }

abstract class RobotVideo extends ChangeNotifier {
  String? get captureTrackId => null;
  String? get capturePeerId => null;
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
  String? get captureTrackId => _attempt?.track?.id;
  @override
  String? get capturePeerId {
    final track = _attempt?.track;
    return track is MediaStreamTrackNative ? track.peerConnectionId : null;
  }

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
        if (_phase != VideoPhase.connecting || next.watchdog == null) return;
        next.timeout?.cancel();
        next.watchdog!.start();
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
        onTrackRemoved: (track) {
          if (_current(next) &&
              track.kind == 'video' &&
              next.track?.id == track.id) {
            next.watchdog?.trackEnded();
          }
        },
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
    // The selected receiver and the renderer must refer to the same track.
    // Never let an additional track extend the first one's watchdog.
    if (attempt.track != null) return;
    final track = event.track;
    final receiver = event.receiver;
    if (track.id == null ||
        track.id!.isEmpty ||
        receiver == null ||
        receiver.track?.id != track.id) {
      _fail(attempt, (strings) => strings.videoNegotiationFailed);
      return;
    }
    attempt.track = track;
    final watchdog = VideoFrameWatchdog(
      trackId: track.id,
      readStats: receiver.getStats,
      onStall: () => _fail(attempt, (strings) => strings.videoStalled),
    );
    attempt.watchdog = watchdog;
    track.onEnded = watchdog.trackEnded;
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
      await attempt.renderer.setSrcObject(stream: stream, trackId: track.id);
      if (!_current(attempt)) return;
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
  MediaStreamTrack? track;
  VideoFrameWatchdog? watchdog;
  MediaStream? inboundStream;
  bool rendererReady = false, rendererDisposed = false;

  Future<void> close() async {
    timeout?.cancel();
    watchdog?.close();
    track?.onEnded = null;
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

/// A first frame is not evidence of continued playback. Each receiver owns
/// a single monitor and an independent deadline even if getStats never returns.
class VideoFrameWatchdog {
  VideoFrameWatchdog({
    required this.trackId,
    required this.readStats,
    required this.onStall,
  });
  final String? trackId;
  final Future<List<StatsReport>> Function() readStats;
  final void Function() onStall;
  Timer? _poll, _deadline;
  bool _closed = false, _reading = false;
  String? _reportId, _field;
  int? _frames;

  void start() {
    if (_closed || _poll != null) return;
    _armDeadline();
    _poll = Timer.periodic(
      const Duration(milliseconds: 400),
      (_) => unawaited(_sample()),
    );
    unawaited(_sample());
  }

  void _armDeadline() {
    _deadline?.cancel();
    _deadline = Timer(const Duration(seconds: 2), trackEnded);
  }

  Future<void> _sample() async {
    if (_reading || _closed) return;
    _reading = true;
    try {
      final reports = await readStats();
      if (_closed) return;
      for (final report in reports) {
        if (report.type != 'inbound-rtp' ||
            report.id.isEmpty ||
            (_reportId != null && report.id != _reportId)) {
          continue;
        }
        final data = report.values;
        if ((data['kind'] ?? data['mediaType']) != 'video') continue;
        final identifier = data['trackIdentifier'];
        if (identifier != null && identifier != trackId) continue;
        // Prefer decoded frames. Packet and byte counters can advance even if
        // a decoder freezes. Never switch metrics to refresh an existing deadline.
        final field =
            _field ??
            (data['framesDecoded'] != null
                ? 'framesDecoded'
                : 'framesReceived');
        final value = data[field];
        if (value is! num ||
            !value.isFinite ||
            value < 0 ||
            value != value.toInt()) {
          continue;
        }
        final previous = _frames;
        if (previous != null && value <= previous) return;
        _reportId = report.id;
        _field = field;
        _frames = value.toInt();
        if (previous != null) _armDeadline();
        return;
      }
    } catch (_) {
      // A transient stats error must not extend the deadline.
    } finally {
      _reading = false;
    }
  }

  void trackEnded() {
    if (_closed) return;
    close();
    onStall();
  }

  void close() {
    _closed = true;
    _poll?.cancel();
    _deadline?.cancel();
  }
}
