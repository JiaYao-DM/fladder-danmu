import 'package:flutter_test/flutter_test.dart';

import 'package:fladder/danmaku/models/danmaku_comment.dart';
import 'package:fladder/danmaku/models/danmaku_settings.dart';
import 'package:fladder/danmaku/services/danmaku_scheduler.dart';

void main() {
  final sampleTrack = DanmakuTrack(
    itemId: 'ep-1',
    source: DanmakuSourceType.localXml,
    comments: const [
      DanmakuComment(
        timeSec: 1.0,
        mode: DanmakuMode.scroll,
        color: 0xFFFFFF,
        text: 'hello 1',
      ),
      DanmakuComment(
        timeSec: 5.0,
        mode: DanmakuMode.scroll,
        color: 0xFFFFFF,
        text: 'spoiler alert',
      ),
      DanmakuComment(
        timeSec: 5.1,
        mode: DanmakuMode.top,
        color: 0xFF0000,
        text: 'red top',
      ),
      DanmakuComment(
        timeSec: 5.2,
        mode: DanmakuMode.scroll,
        color: 0xFFFFFF,
        text: 'normal A',
      ),
      DanmakuComment(
        timeSec: 5.3,
        mode: DanmakuMode.scroll,
        color: 0xFFFFFF,
        text: 'normal B',
      ),
      DanmakuComment(
        timeSec: 5.4,
        mode: DanmakuMode.scroll,
        color: 0xFFFFFF,
        text: 'normal C',
      ),
      DanmakuComment(
        timeSec: 12.0,
        mode: DanmakuMode.bottom,
        color: 0xFFFFFF,
        text: 'regex 2刷',
      ),
    ],
  );

  group('DanmakuScheduler & DanmakuSettings', () {
    test(
      'prunes late comments outside tolerance window, enforces filters and per-second density cap',
      () {
        final scheduler = DanmakuScheduler(maxLateWindowSec: 0.8);
        const settings = DanmakuSettings(
          maxPerSecond: 2,
          hideColorful: true,
          blockedKeywords: ['spoiler', r'/\d+刷/'],
        );

        scheduler.attachTrack(sampleTrack, currentTimelineSec: 0.0);

        // Jump straight to 5.5s without reanchor -> 1.0s is pruned (>0.8s late),
        // 'spoiler alert' blocked by keyword, 'red top' blocked by hideColorful,
        // remaining 3 normal items capped to maxPerSecond=2.
        final due = scheduler.collectDue(
          currentTimelineSec: 5.5,
          settings: settings,
        );
        expect(due.map((c) => c.text).toList(), ['normal A', 'normal B']);

        // Regex rule blocks 'regex 2刷' at 12.0s.
        final dueAt12 = scheduler.collectDue(
          currentTimelineSec: 12.2,
          settings: settings,
        );
        expect(dueAt12, isEmpty);
      },
    );

    test(
      're-anchors cleanly on backward seek and applies per-item offsetMs',
      () {
        final scheduler = DanmakuScheduler();
        const settings = DanmakuSettings(maxPerSecond: 20);

        scheduler.attachTrack(sampleTrack, currentTimelineSec: 10.0);
        expect(
          scheduler
              .collectDue(currentTimelineSec: 12.1, settings: settings)
              .single
              .text,
          'regex 2刷',
        );

        // Backward seek to 0.5s -> reanchor allows 1.0s comment to emit again.
        scheduler.reanchor(currentTimelineSec: 0.5);
        final afterSeek = scheduler.collectDue(
          currentTimelineSec: 1.2,
          settings: settings,
        );
        expect(afterSeek.map((c) => c.text).toList(), ['hello 1']);

        // With +1000ms offset, playback at 0.2s reads comments at 1.2s.
        scheduler.reanchor(currentTimelineSec: 0.0, offsetMs: 1000);
        final withOffset = scheduler.collectDue(
          currentTimelineSec: 0.2,
          settings: settings,
          offsetMs: 1000,
        );
        expect(withOffset.map((c) => c.text).toList(), ['hello 1']);
      },
    );

    test('scales scroll duration inversely with playbackRate', () {
      const settings = DanmakuSettings(scrollDurationSec: 8.0);
      expect(settings.effectiveScrollDurationSec(1.0), closeTo(8.0, 0.001));
      expect(settings.effectiveScrollDurationSec(2.0), closeTo(4.0, 0.001));
      expect(settings.effectiveScrollDurationSec(0.5), closeTo(16.0, 0.001));
    });
  });
}
