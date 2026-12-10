import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'app_strings.dart';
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

  final AppStrings strings;
  _VideoAttempt? _attempt;
  VideoPhase _phase = VideoPhase.idle;
  String? _message;
  int _rotation = 0, _manualRotation = 0;
  int? _width, _height;
  bool _disposed = false;

  @override
  VideoPhase get phase => _phase;
  @override
  String? get message => _message;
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
      () => _fail(next, strings.videoTimeout),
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
      final socketRequest = WebSocket.connect(
        endpoint.cameraSignal.toString(),
        customClient: next.client,
      );
      final socket = await socketRequest.timeout(
        const Duration(seconds: 5),
        onTimeout: () {
          unawaited(
            socketRequest.then<void>((lateSocket) async {
              await lateSocket.close();
            }, onError: (_) {}),
          );
          throw TimeoutException('camera signaling');
        },
      );
      if (!_current(next)) {
        await socket.close();
        return;
      }
      next.socket = socket;
      next.signals = socket.listen(
        (event) {
          next.queue = next.queue
              .then((_) async {
                if (!_current(next) ||
                    event is! String ||
                    event.length > 262144) {
                  return;
                }
                final signal = asMap(jsonDecode(event));
                if (signal != null) await _signal(next, signal);
              })
              .catchError((Object _) {
                _fail(next, strings.videoNegotiationFailed);
              });
        },
        onDone: () => _fail(next, strings.videoSignalingDisconnected),
        onError: (Object _) => _fail(next, strings.videoSignalingUnavailable),
      );
    } catch (_) {
      _fail(next, strings.videoCameraUnavailable);
    }
  }

  Future<void> _signal(_VideoAttempt attempt, JsonMap message) async {
    final type = message['type'];
    if (type == 'welcome') {
      attempt.send({'type': 'list'});
    } else if (type == 'list' && !attempt.requested) {
      final producers = message['producers'];
      final producer = producers is List && producers.isNotEmpty
          ? (asMap(producers.first)?['id'])
          : null;
      if (producer is! String) {
        attempt.listRetry?.cancel();
        attempt.listRetry = Timer(const Duration(milliseconds: 300), () {
          if (_current(attempt) && !attempt.requested) {
            attempt.send({'type': 'list'});
          }
        });
        return;
      }
      attempt.requested = true;
      attempt.send({'type': 'startSession', 'peerId': producer});
    } else if (type == 'sessionStarted') {
      final id = message['sessionId'];
      if (id is! String || attempt.peer != null) return;
      attempt.sessionId = id;
      final peer = await createPeerConnection({
        'iceServers': [],
        'sdpSemantics': 'unified-plan',
      });
      if (!_current(attempt)) {
        await peer.close();
        await peer.dispose();
        return;
      }
      attempt.peer = peer;
      peer.onIceCandidate = (candidate) {
        if (_current(attempt) && candidate.candidate != null) {
          attempt.sendPeer({
            'ice': {
              'candidate': candidate.candidate,
              'sdpMLineIndex': candidate.sdpMLineIndex,
              if (candidate.sdpMid != null) 'sdpMid': candidate.sdpMid,
            },
          });
        }
      };
      peer.onTrack = (event) async {
        if (!_current(attempt) || event.track.kind != 'video') return;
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
        // Attach the native texture before reporting a rendered frame.
        notifyListeners();
      };
      peer.onDataChannel = (channel) {
        channel.onMessage = (packet) {
          if (_current(attempt) && !packet.isBinary) _metadata(packet.text);
        };
      };
      peer.onConnectionState = (state) {
        if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
            state ==
                RTCPeerConnectionState.RTCPeerConnectionStateDisconnected ||
            state == RTCPeerConnectionState.RTCPeerConnectionStateClosed) {
          _fail(attempt, strings.videoTransportLost);
        }
      };
    } else if (type == 'peer' && message['sessionId'] == attempt.sessionId) {
      final peer = attempt.peer;
      if (peer == null) return;
      final sdp = asMap(message['sdp']);
      final incoming = asMap(message['ice']);
      if (sdp?['type'] == 'offer' && sdp?['sdp'] is String) {
        await peer.setRemoteDescription(
          RTCSessionDescription(sdp!['sdp'] as String, 'offer'),
        );
        if (!_current(attempt)) return;
        attempt.haveOffer = true;
        for (final candidate in attempt.ice) {
          await peer.addCandidate(candidate);
          if (!_current(attempt)) return;
        }
        attempt.ice.clear();
        final answer = await peer.createAnswer();
        if (!_current(attempt)) return;
        await peer.setLocalDescription(answer);
        if (_current(attempt)) {
          attempt.sendPeer({
            'sdp': {'type': 'answer', 'sdp': answer.sdp},
          });
        }
      } else if (incoming?['candidate'] is String) {
        final candidate = RTCIceCandidate(
          incoming!['candidate'] as String,
          incoming['sdpMid'] as String?,
          incoming['sdpMLineIndex'] as int?,
        );
        if (attempt.haveOffer) {
          await peer.addCandidate(candidate);
        } else if (attempt.ice.length < 256) {
          attempt.ice.add(candidate);
        }
      }
    } else if (type == 'error' || type == 'endSession') {
      _fail(attempt, strings.videoSessionEnded);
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

  void _fail(_VideoAttempt attempt, String detail) {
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
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 5)
    ..findProxy = (_) => 'DIRECT';

  Timer? timeout, listRetry;
  WebSocket? socket;
  StreamSubscription<dynamic>? signals;
  RTCPeerConnection? peer;
  MediaStream? inboundStream;
  Future<void> queue = Future.value();
  final ice = <RTCIceCandidate>[];
  bool requested = false,
      haveOffer = false,
      rendererReady = false,
      rendererDisposed = false;
  String? sessionId;

  void send(JsonMap value) => socket?.add(jsonEncode(value));
  void sendPeer(JsonMap value) =>
      send({'type': 'peer', 'sessionId': sessionId, ...value});

  Future<void> close() async {
    timeout?.cancel();
    listRetry?.cancel();
    await _bestEffort(() async {
      if (sessionId != null && socket?.readyState == WebSocket.open) {
        send({'type': 'endSession', 'sessionId': sessionId});
      }
    });
    await _bestEffort(() => signals?.cancel());
    client.close(force: true);
    await _bestEffort(() => socket?.close());
    await _bestEffort(() => peer?.close());
    await _bestEffort(() => peer?.dispose());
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
