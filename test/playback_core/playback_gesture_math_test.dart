import 'package:flutter_test/flutter_test.dart';

import 'package:fladder/playback_core/playback_gesture_math.dart';

void main() {
  group('PlaybackGestureMath', () {
    test('horizontal scrub scales span dynamically and clamps to bounds', () {
      // 2.5 hour movie (9000s): 25% would be 2250s -> capped at 180s per full width.
      final movieTarget = PlaybackGestureMath.computeHorizontalScrubTarget(
        startPosition: const Duration(minutes: 30),
        duration: const Duration(minutes: 150),
        totalDeltaDx: 200,
        viewportWidth: 400, // half screen -> +90s
      );
      expect(movieTarget, const Duration(minutes: 31, seconds: 30));

      // 20 minute episode (1200s): 25% = 300s -> capped at 180s;
      // 5 minute clip (300s): 25% = 75s per full width.
      final clipTarget = PlaybackGestureMath.computeHorizontalScrubTarget(
        startPosition: const Duration(seconds: 60),
        duration: const Duration(minutes: 5),
        totalDeltaDx: -100,
        viewportWidth: 400, // -1/4 width -> -18.75s -> -18750ms
      );
      expect(clipTarget, const Duration(milliseconds: 41250));

      // Clamps cleanly to [0, duration].
      final clampedStart = PlaybackGestureMath.computeHorizontalScrubTarget(
        startPosition: const Duration(seconds: 10),
        duration: const Duration(minutes: 10),
        totalDeltaDx: -500,
        viewportWidth: 400,
      );
      expect(clampedStart, Duration.zero);

      final clampedEnd = PlaybackGestureMath.computeHorizontalScrubTarget(
        startPosition: const Duration(minutes: 9, seconds: 50),
        duration: const Duration(minutes: 10),
        totalDeltaDx: 500,
        viewportWidth: 400,
      );
      expect(clampedEnd, const Duration(minutes: 10));
    });

    test(
      'horizontal scrub cancel triggers on upward slide beyond threshold',
      () {
        expect(
          PlaybackGestureMath.isHorizontalScrubCancelled(totalDeltaDy: -20),
          isFalse,
        );
        expect(
          PlaybackGestureMath.isHorizontalScrubCancelled(totalDeltaDy: -71.9),
          isFalse,
        );
        expect(
          PlaybackGestureMath.isHorizontalScrubCancelled(totalDeltaDy: -72.0),
          isTrue,
        );
        expect(
          PlaybackGestureMath.isHorizontalScrubCancelled(totalDeltaDy: -120.0),
          isTrue,
        );
      },
    );

    test(
      'long-press speed tiers switch between 1.5x / 2.0x / 3.0x with hysteresis',
      () {
        expect(
          PlaybackGestureMath.resolveLongPressBoostRate(
            baseBoostRate: 2.0,
            horizontalOffsetPx: 0,
          ),
          2.0,
        );
        expect(
          PlaybackGestureMath.resolveLongPressBoostRate(
            baseBoostRate: 2.0,
            horizontalOffsetPx: -50,
          ),
          1.5,
        );
        expect(
          PlaybackGestureMath.resolveLongPressBoostRate(
            baseBoostRate: 2.0,
            horizontalOffsetPx: 50,
          ),
          3.0,
        );

        // Hysteresis: while at 3.0x, drifting slightly back to +40px stays at 3.0x
        // until dropping below (48 - 12 = 36px).
        expect(
          PlaybackGestureMath.resolveLongPressBoostRate(
            baseBoostRate: 2.0,
            horizontalOffsetPx: 40,
            currentRate: 3.0,
          ),
          3.0,
        );
        expect(
          PlaybackGestureMath.resolveLongPressBoostRate(
            baseBoostRate: 2.0,
            horizontalOffsetPx: 30,
            currentRate: 3.0,
          ),
          2.0,
        );

        // Hysteresis: while at 2.0x, jittering slightly past 48px to 55px holds 2.0x
        // until passing (48 + 12 = 60px).
        expect(
          PlaybackGestureMath.resolveLongPressBoostRate(
            baseBoostRate: 2.0,
            horizontalOffsetPx: 55,
            currentRate: 2.0,
          ),
          2.0,
        );
        expect(
          PlaybackGestureMath.resolveLongPressBoostRate(
            baseBoostRate: 2.0,
            horizontalOffsetPx: 62,
            currentRate: 2.0,
          ),
          3.0,
        );
      },
    );

    test(
      'vertical safe band excludes top/bottom 10% edges and formats deltas',
      () {
        expect(
          PlaybackGestureMath.isInsideGestureSafeVerticalBand(
            dy: 30,
            viewportHeight: 400,
          ),
          isFalse,
        );
        expect(
          PlaybackGestureMath.isInsideGestureSafeVerticalBand(
            dy: 200,
            viewportHeight: 400,
          ),
          isTrue,
        );
        expect(
          PlaybackGestureMath.isInsideGestureSafeVerticalBand(
            dy: 370,
            viewportHeight: 400,
          ),
          isFalse,
        );

        expect(
          PlaybackGestureMath.formatSignedDelta(const Duration(seconds: 42)),
          '+00:42',
        );
        expect(
          PlaybackGestureMath.formatSignedDelta(const Duration(seconds: -75)),
          '-01:15',
        );
        expect(
          PlaybackGestureMath.formatSignedDelta(
            const Duration(hours: 1, minutes: 2, seconds: 5),
          ),
          '+01:02:05',
        );
      },
    );
  });
}
