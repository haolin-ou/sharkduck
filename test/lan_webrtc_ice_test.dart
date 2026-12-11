import 'package:flutter_test/flutter_test.dart';
import 'package:sharkduck/lan_webrtc.dart';
import 'package:sharkduck/robot_api.dart';

const _candidate =
    'candidate:fixture 1 udp 2122260223 127.0.0.1 42220 typ host';
const _offer =
    'v=0\r\n'
    'm=video 9 UDP/TLS/RTP/SAVPF 96\r\n'
    'a=mid:video0\r\n'
    'm=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\n'
    'a=mid:data1\r\n';

void main() {
  test('stock index-only ICE resolves to the actual remote media ID', () {
    final sections = RemoteIceSections.parse(_offer);
    final video = sections.candidate({
      'candidate': _candidate,
      'sdpMLineIndex': 0,
    });
    expect(video?.sdpMid, 'video0');
    expect(video?.sdpMLineIndex, 0);
    expect(video?.candidate, _candidate);

    final data = sections.candidate({
      'candidate': _candidate,
      'sdpMLineIndex': 1,
    });
    expect(data?.sdpMid, 'data1');
    expect(data?.sdpMLineIndex, 1);
  });

  test(
    'mid-only ICE resolves by SDP and ambiguous locations are discarded',
    () {
      final sections = RemoteIceSections.parse(_offer);
      final data = sections.candidate({
        'candidate': _candidate,
        'sdpMid': 'data1',
      });
      expect(data?.sdpMid, 'data1');
      expect(data?.sdpMLineIndex, 1);

      for (final location in <JsonMap>[
        {},
        {'sdpMid': 'missing'},
        {'sdpMid': 'data1', 'sdpMLineIndex': 0},
        {'sdpMLineIndex': 2},
        {'sdpMLineIndex': -1},
        {'sdpMLineIndex': '0'},
      ]) {
        expect(
          sections.candidate({'candidate': _candidate, ...location}),
          isNull,
        );
      }
      expect(sections.candidate({'candidate': '', 'sdpMLineIndex': 0}), isNull);
    },
  );

  test('absent or duplicate offer MIDs never reach the native plugin', () {
    final missing = RemoteIceSections.parse(
      _offer.replaceAll('a=mid:video0\r\n', ''),
    );
    expect(
      missing.candidate({'candidate': _candidate, 'sdpMLineIndex': 0}),
      isNull,
    );
    expect(
      missing.candidate({'candidate': _candidate, 'sdpMLineIndex': 1})?.sdpMid,
      'data1',
    );
    final duplicate = RemoteIceSections.parse(
      _offer.replaceAll('data1', 'video0'),
    );
    expect(
      duplicate.candidate({'candidate': _candidate, 'sdpMLineIndex': 1}),
      isNull,
    );
  });
}
