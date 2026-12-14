import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'robot_api.dart';

enum LanPeerFailure {
  unavailable,
  disconnected,
  negotiation,
  sessionEnded,
  transport,
  incompatible,
}

/// Local WebRTC negotiation. The caller owns the lifetime and the end-to-end deadline.
class LanWebRtc {
  LanWebRtc({
    required this.onFailure,
    this.onProducer,
    this.onTrack,
    this.onTrackRemoved,
    this.onDataChannel,
    this.apiVersion,
    this.receiveMedia = true,
  });

  final void Function(LanPeerFailure) onFailure;
  final void Function(JsonMap)? onProducer;
  final void Function(RTCTrackEvent)? onTrack;
  final void Function(MediaStreamTrack)? onTrackRemoved;
  final void Function(RTCDataChannel)? onDataChannel;
  final int? apiVersion;
  final bool receiveMedia;
  final _LanAttempt _attempt = _LanAttempt();
  bool _closed = false;

  Future<void> start(RobotEndpoint endpoint) async {
    if (_closed) return;
    final next = _attempt;
    try {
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
                _fail(next, LanPeerFailure.negotiation);
              });
        },
        onDone: () => _fail(next, LanPeerFailure.disconnected),
        onError: (Object _) => _fail(next, LanPeerFailure.unavailable),
      );
    } catch (_) {
      _fail(next, LanPeerFailure.unavailable);
    }
  }

  Future<void> _signal(_LanAttempt attempt, JsonMap message) async {
    final type = message['type'];
    if (type == 'welcome') {
      attempt.send({'type': 'list'});
    } else if (type == 'list' && !attempt.requested) {
      final producers = message['producers'];
      final candidates = producers is List
          ? producers
                .map(asMap)
                .whereType<JsonMap>()
                .where((candidate) {
                  final version = asMap(candidate['meta'])?['api_version'];
                  return candidate['id'] is String &&
                      (apiVersion == null ||
                          version == apiVersion ||
                          version == apiVersion.toString());
                })
                .toList(growable: false)
          : <JsonMap>[];
      if (apiVersion != null &&
          (candidates.length > 1 ||
              (producers is List &&
                  producers.isNotEmpty &&
                  candidates.isEmpty))) {
        _fail(attempt, LanPeerFailure.incompatible);
        return;
      }
      final producerRow = candidates.firstOrNull;
      final producer = producerRow?['id'];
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
      attempt.listRetry?.cancel();
      onProducer?.call(asMap(producerRow?['meta']) ?? const {});
      attempt.send({'type': 'startSession', 'peerId': producer});
    } else if (type == 'sessionStarted') {
      final id = message['sessionId'];
      if (!attempt.requested || id is! String || attempt.peer != null) return;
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
      peer.onTrack = (event) {
        if (_current(attempt) && receiveMedia) onTrack?.call(event);
      };
      peer.onRemoveTrack = (_, track) {
        if (_current(attempt) && receiveMedia) onTrackRemoved?.call(track);
      };
      peer.onDataChannel = (channel) {
        if (_current(attempt)) onDataChannel?.call(channel);
      };
      peer.onConnectionState = (state) {
        if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
            state ==
                RTCPeerConnectionState.RTCPeerConnectionStateDisconnected ||
            state == RTCPeerConnectionState.RTCPeerConnectionStateClosed) {
          _fail(attempt, LanPeerFailure.transport);
        }
      };
    } else if (type == 'peer' && message['sessionId'] == attempt.sessionId) {
      final peer = attempt.peer;
      if (peer == null) return;
      final sdp = asMap(message['sdp']);
      final incoming = asMap(message['ice']);
      if (sdp?['type'] == 'offer' && sdp?['sdp'] is String) {
        final offer = sdp!['sdp'] as String;
        final sections = RemoteIceSections.parse(offer);
        await peer.setRemoteDescription(RTCSessionDescription(offer, 'offer'));
        if (!_current(attempt)) return;
        if (!receiveMedia) {
          for (final transceiver in await peer.getTransceivers()) {
            if (!_current(attempt)) return;
            await transceiver.setDirection(TransceiverDirection.Inactive);
          }
        }
        if (!_current(attempt)) return;
        attempt.sections = sections;
        for (final item in attempt.ice) {
          final candidate = sections.candidate(item);
          if (candidate != null) await peer.addCandidate(candidate);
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
        final sections = attempt.sections;
        if (sections == null) {
          if (attempt.ice.length < 256) attempt.ice.add(incoming!);
        } else {
          final candidate = sections.candidate(incoming!);
          if (candidate != null) await peer.addCandidate(candidate);
        }
      }
    } else if (type == 'error' ||
        (type == 'endSession' && message['sessionId'] == attempt.sessionId)) {
      _fail(attempt, LanPeerFailure.sessionEnded);
    }
  }

  bool _current(_LanAttempt attempt) =>
      !_closed && identical(attempt, _attempt);

  void _fail(_LanAttempt attempt, LanPeerFailure issue) {
    if (!_current(attempt)) return;
    unawaited(close());
    onFailure(issue);
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _attempt.close();
  }
}

/// An ICE candidate must give Android's JNI both media identifiers. GStreamer
/// can send only the m-line index, so resolve it using this peer's own offer.
class RemoteIceSections {
  RemoteIceSections._(this._mids);

  static final _midPattern = RegExp(r'^[!-~]{1,64}$');

  final List<String?> _mids;

  factory RemoteIceSections.parse(String sdp) {
    final mids = <String?>[];
    final seen = <String>{};
    var malformed = false;
    for (final line in const LineSplitter().convert(sdp)) {
      if (line.startsWith('m=')) {
        mids.add(null);
      } else if (line.startsWith('a=mid:') && mids.isNotEmpty) {
        final mid = line.substring('a=mid:'.length);
        if (!_midPattern.hasMatch(mid) || mids.last != null || !seen.add(mid)) {
          malformed = true;
        } else {
          mids[mids.length - 1] = mid;
        }
      }
    }
    return RemoteIceSections._(malformed ? const [] : mids);
  }

  RTCIceCandidate? candidate(JsonMap item) {
    final value = item['candidate'];
    final index = item['sdpMLineIndex'], mid = item['sdpMid'];
    if (value is! String ||
        value.isEmpty ||
        value.length > 8192 ||
        (index != null && index is! int) ||
        (mid != null && mid is! String)) {
      return null;
    }
    final line = index is int
        ? index
        : mid is String
        ? _mids.indexOf(mid)
        : -1;
    if (line < 0 || line >= _mids.length) return null;
    final offeredMid = _mids[line];
    if (offeredMid == null || (mid != null && mid != offeredMid)) return null;
    return RTCIceCandidate(value, offeredMid, line);
  }
}

class _LanAttempt {
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 5)
    ..findProxy = (_) => 'DIRECT';

  Timer? listRetry;
  WebSocket? socket;
  StreamSubscription<dynamic>? signals;
  RTCPeerConnection? peer;
  Future<void> queue = Future.value();
  final ice = <JsonMap>[];
  RemoteIceSections? sections;
  bool requested = false;
  String? sessionId;

  void send(JsonMap value) => socket?.add(jsonEncode(value));
  void sendPeer(JsonMap value) =>
      send({'type': 'peer', 'sessionId': sessionId, ...value});

  Future<void> close() async {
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
  }

  Future<void> _bestEffort(Future<dynamic>? Function() cleanup) async {
    try {
      await cleanup();
    } catch (_) {
      // A plugin failure must not skip the remaining resources.
    }
  }
}
