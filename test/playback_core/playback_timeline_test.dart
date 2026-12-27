import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:fladder/playback_core/playback_timeline.dart';
import 'package:fladder/wrappers/players/player_states.dart';

void main() {
  group('PlaybackTimelineController', () {
    test(
      'extrapolates sub-second playback position using monotonic clock and rate',
      () {
        var nowMicros = 1_000_000;
        final controller = PlaybackTimelineController(
          clockMicros: () => nowMicros,
        );
        addTearDown(controller.dispose);

        controller.ingestState(
          PlayerState(
            playing: true,
            buffering: false,
            position: const Duration(seconds: 10),
            duration: const Duration(minutes: 5),
            rate: 1.5,
          ),
        );

        // Advance monotonic clock by 400ms -> at 1.5x should extrapolate +600ms.
        nowMicros += 400_000;
        expect(controller.currentPosition, const Duration(milliseconds: 10600));

        // Clamps at duration boundary.
        nowMicros += 500_000_000;
        expect(controller.currentPosition, const Duration(minutes: 5));
      },
    );

    test('does not advance position while paused, buffering, or completed', () {
      var nowMicros = 0;
      final controller = PlaybackTimelineController(
        clockMicros: () => nowMicros,
      );
      addTearDown(controller.dispose);

      controller.ingestState(
        PlayerState(
          playing: false,
          buffering: false,
          position: const Duration(seconds: 25),
          duration: const Duration(minutes: 5),
        ),
      );
      nowMicros += 5_000_000;
      expect(controller.currentPosition, const Duration(seconds: 25));

      controller.ingestState(
        PlayerState(
          playing: true,
          buffering: true,
          position: const Duration(seconds: 25),
          duration: const Duration(minutes: 5),
        ),
      );
      nowMicros += 5_000_000;
      expect(controller.currentPosition, const Duration(seconds: 25));
    });

    test(
      'updates position immediately on seek while paused and emits discontinuity',
      () async {
        var nowMicros = 0;
        final controller = PlaybackTimelineController(
          clockMicros: () => nowMicros,
        );
        addTearDown(controller.dispose);

        final discontinuities = <PlaybackTimelineDiscontinuity>[];
        final sub = controller.discontinuities.listen(discontinuities.add);
        addTearDown(sub.cancel);

        controller.ingestState(
          PlayerState(
            playing: false,
            buffering: false,
            position: const Duration(seconds: 30),
            duration: const Duration(minutes: 10),
          ),
        );

        controller.notifySeekApplied(const Duration(seconds: 90));
        expect(controller.currentPosition, const Duration(seconds: 90));

        await Future<void>.delayed(Duration.zero);
        expect(discontinuities, hasLength(1));
        expect(discontinuities.first.reason, TimelineDiscontinuityReason.seek);
        expect(discontinuities.first.fromPosition, const Duration(seconds: 30));
        expect(discontinuities.first.toPosition, const Duration(seconds: 90));
      },
    );

    test(
      'detects forward seek, backward jump, rate change, and item epoch reset',
      () async {
        var nowMicros = 0;
        final controller = PlaybackTimelineController(
          clockMicros: () => nowMicros,
        );
        addTearDown(controller.dispose);

        final events = <PlaybackTimelineDiscontinuity>[];
        final sub = controller.discontinuities.listen(events.add);
        addTearDown(sub.cancel);

        final stream = StreamController<PlayerState>.broadcast();
        addTearDown(stream.close);
        controller.attachToStream(stream.stream);

        stream.add(
          PlayerState(
            playing: true,
            buffering: false,
            position: const Duration(seconds: 10),
            duration: const Duration(minutes: 5),
            rate: 1.0,
          ),
        );
        await Future<void>.delayed(Duration.zero);

        // Normal 300ms progression -> no discontinuity.
        nowMicros += 300_000;
        stream.add(
          PlayerState(
            playing: true,
            buffering: false,
            position: const Duration(milliseconds: 10300),
            duration: const Duration(minutes: 5),
            rate: 1.0,
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(events, isEmpty);

        // Forward seek (+5s).
        stream.add(
          PlayerState(
            playing: true,
            buffering: false,
            position: const Duration(milliseconds: 15300),
            duration: const Duration(minutes: 5),
            rate: 1.0,
          ),
        );
        await Future<void>.delayed(Duration.zero);

        // Backward jump (-2s).
        stream.add(
          PlayerState(
            playing: true,
            buffering: false,
            position: const Duration(milliseconds: 13300),
            duration: const Duration(minutes: 5),
            rate: 1.0,
          ),
        );
        await Future<void>.delayed(Duration.zero);

        // Rate change (1.0 -> 1.25).
        stream.add(
          PlayerState(
            playing: true,
            buffering: false,
            position: const Duration(milliseconds: 13300),
            duration: const Duration(minutes: 5),
            rate: 1.25,
          ),
        );
        await Future<void>.delayed(Duration.zero);

        // Item reset advances epoch.
        controller.resetForNewItem(startPosition: const Duration(seconds: 3));
        await Future<void>.delayed(Duration.zero);

        expect(events.map((e) => e.reason).toList(), [
          TimelineDiscontinuityReason.seek,
          TimelineDiscontinuityReason.backwardJump,
          TimelineDiscontinuityReason.rateChanged,
          TimelineDiscontinuityReason.itemChanged,
        ]);
        expect(controller.currentSnapshot.epoch, 1);
        expect(controller.currentPosition, const Duration(seconds: 3));
      },
    );
  });
}
