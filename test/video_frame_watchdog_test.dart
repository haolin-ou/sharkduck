import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' show StatsReport;
import 'package:sharkduck/robot_video.dart';

StatsReport _row(
  int count, {
  String id = 'feed',
  String type = 'inbound-rtp',
  String kind = 'video',
  String track = 'track-a',
  int? decoded,
  bool legacy = false,
}) => StatsReport(id, type, 0.0, {
  if (legacy) 'mediaType': kind else 'kind': kind,
  'trackIdentifier': track,
  'framesDecoded': ?decoded,
  'framesReceived': count,
  'bytesReceived': count * 100,
  'packetsReceived': count * 4,
});

Future<void> _ticks(WidgetTester tester, int n) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 400));
  }
}

void main() {
  for (final legacy in [false, true]) {
    testWidgets('real frame progress keeps watch alive, legacy=$legacy', (
      tester,
    ) async {
      int count = 0, stalls = 0;
      final guard = VideoFrameWatchdog(
        trackId: 'track-a',
        readStats: () async => [
          _row(++count, decoded: legacy ? null : count, legacy: legacy),
        ],
        onStall: () => stalls++,
      );
      guard.start();
      await tester.pump();
      await _ticks(tester, 14);
      expect(stalls, 0);
      expect(count, greaterThan(5));
      guard.trackEnded();
      expect(stalls, 1);
      guard.trackEnded();
      await _ticks(tester, 6);
      expect(stalls, 1);
      guard.close();
    });
  }
  testWidgets(
    'decoded frames stall despite arriving packets and unrelated media',
    (tester) async {
      int seq = 0, stalls = 0;
      final guard = VideoFrameWatchdog(
        trackId: 'track-a',
        readStats: () async {
          seq++;
          return [
            _row(seq, decoded: seq, kind: 'audio', id: 'audio'),
            _row(seq, decoded: seq, type: 'outbound-rtp', id: 'outbound'),
            _row(seq, decoded: seq, track: 'other', id: 'other'),
            _row(seq, decoded: 10),
            if (seq > 1) _row(seq, decoded: seq, id: 'new-report'),
          ];
        },
        onStall: () => stalls++,
      );
      guard.start();
      await tester.pump();
      await _ticks(tester, 4);
      expect(stalls, 0);
      await _ticks(tester, 2);
      expect(stalls, 1);
      guard.close();
    },
  );
  for (final reason in [
    'missing',
    'error',
    'decrease',
    'late',
    'wrong-track',
    'packets-only',
  ]) {
    testWidgets('watchdog expires exactly once on $reason', (tester) async {
      int seq = 0, stalls = 0;
      final late = Completer<List<StatsReport>>();
      final guard = VideoFrameWatchdog(
        trackId: 'track-a',
        readStats: () async {
          seq++;
          return switch (reason) {
            'missing' => <StatsReport>[],
            'error' => throw StateError('stats failed'),
            'decrease' => [_row(seq, decoded: 30 - seq)],
            'late' => await late.future,
            'packets-only' => [
              StatsReport('feed', 'inbound-rtp', 0.0, {
                'kind': 'video',
                'bytesReceived': seq * 100,
                'packetsReceived': seq * 4,
              }),
            ],
            _ => [_row(seq, decoded: seq, track: 'wrong')],
          };
        },
        onStall: () => stalls++,
      );
      guard.start();
      await tester.pump();
      await _ticks(tester, 6);
      expect(stalls, 1);
      late.complete([_row(500, decoded: 500)]);
      await _ticks(tester, 7);
      expect(stalls, 1);
      guard.close();
    });
  }
  testWidgets('closed watch ignores late statistics and old track events', (
    tester,
  ) async {
    final pending = Completer<List<StatsReport>>();
    int reads = 0, stalls = 0;
    final guard = VideoFrameWatchdog(
      trackId: 'track-a',
      readStats: () {
        reads++;
        return pending.future;
      },
      onStall: () => stalls++,
    );
    guard.start();
    await tester.pump();
    expect(reads, 1);
    guard.close();
    guard.trackEnded();
    pending.complete([_row(3)]);
    await _ticks(tester, 7);
    expect(reads, 1);
    expect(stalls, 0);
  });
}
