import 'package:flutter_test/flutter_test.dart';

import 'package:fladder/jellyfin/jellyfin_open_api.enums.swagger.dart';
import 'package:fladder/syncplay/models/syncplay_messages.dart';
import 'package:fladder/syncplay/services/syncplay_time_sync.dart';

void main() {
  group('SyncPlayTimeSync', () {
    test(
      'computes NTP offset, RTT, one-way latency from GET /GetUtcTime and prefers lowest-RTT sample',
      () {
        final ts = SyncPlayTimeSync();

        // True server clock is +500ms ahead of local clock; symmetric 20ms RTT (10ms each way).
        final t0 = DateTime.utc(2026, 12, 27, 12, 0, 0, 0);
        final t1 = DateTime.utc(2026, 12, 27, 12, 0, 0, 510);
        final t2 = DateTime.utc(
          2026,
          12,
          27,
          12,
          0,
          0,
          512,
        ); // 2ms server processing
        final t3 = DateTime.utc(2026, 12, 27, 12, 0, 0, 22);

        final s1 = ts.recordUtcTimeSample(
          requestSentUtc: t0,
          serverReceptionUtc: t1,
          serverTransmissionUtc: t2,
          responseReceivedUtc: t3,
        );
        expect(s1.rttMs, 20);
        expect(s1.oneWayLatencyMs, 10);
        expect(s1.offsetMs, 500);
        expect(ts.serverTimeOffsetMs, 500);

        // Inject a noisy asymmetric latency spike (400ms RTT, skewed offset) -> should NOT overwrite best 20ms estimate.
        ts.recordUtcTimeSample(
          requestSentUtc: DateTime.utc(2026, 12, 27, 12, 0, 1, 0),
          serverReceptionUtc: DateTime.utc(2026, 12, 27, 12, 0, 1, 880),
          serverTransmissionUtc: DateTime.utc(2026, 12, 27, 12, 0, 1, 882),
          responseReceivedUtc: DateTime.utc(2026, 12, 27, 12, 0, 1, 402),
        );
        expect(ts.lastRttMs, 20);
        expect(ts.serverTimeOffsetMs, 500);
        expect(ts.oneWayLatencyMs, 10);
      },
    );

    test('converts PositionTicks strictly using 10,000 ticks/ms', () {
      expect(
        SyncPlayTimeSync.ticksToDuration(125_000_000),
        const Duration(milliseconds: 12500),
      );
      expect(
        SyncPlayTimeSync.durationToTicks(
          const Duration(seconds: 42, milliseconds: 500),
        ),
        425_000_000,
      );
    });

    test(
      'advances target position ONLY for past Unpause, schedules future When, and never advances Pause',
      () {
        final serverNow = DateTime.utc(2026, 12, 27, 12, 0, 10, 0);
        final ts = SyncPlayTimeSync(localUtcClock: () => serverNow);

        // 1) Past Unpause (When was 1500ms ago) -> executes now at 10s + 1.5s = 11.5s.
        final pastUnpause = ts.computeCommandExecution(
          SyncPlayRemoteCommand(
            groupId: 'g1',
            playlistItemId: 'pl1',
            whenUtc: serverNow.subtract(const Duration(milliseconds: 1500)),
            positionTicks: 100_000_000, // 10s
            command: SendCommandType.unpause,
          ),
        );
        expect(pastUnpause.executeAfter, Duration.zero);
        expect(pastUnpause.targetPosition, const Duration(milliseconds: 11500));
        expect(pastUnpause.shouldPlay, isTrue);

        // 2) Future Unpause (When is 800ms ahead) -> scheduled after 800ms at exact 10s.
        final futureUnpause = ts.computeCommandExecution(
          SyncPlayRemoteCommand(
            groupId: 'g1',
            playlistItemId: 'pl1',
            whenUtc: serverNow.add(const Duration(milliseconds: 800)),
            positionTicks: 100_000_000, // 10s
            command: SendCommandType.unpause,
          ),
        );
        expect(futureUnpause.executeAfter, const Duration(milliseconds: 800));
        expect(futureUnpause.targetPosition, const Duration(seconds: 10));

        // 3) Past Pause (When was 5s ago) -> MUST NOT advance beyond 10s!
        final pastPause = ts.computeCommandExecution(
          SyncPlayRemoteCommand(
            groupId: 'g1',
            playlistItemId: 'pl1',
            whenUtc: serverNow.subtract(const Duration(seconds: 5)),
            positionTicks: 100_000_000, // 10s
            command: SendCommandType.pause,
          ),
        );
        expect(pastPause.executeAfter, Duration.zero);
        expect(pastPause.targetPosition, const Duration(seconds: 10));
        expect(pastPause.shouldPlay, isFalse);
      },
    );

    test(
      'triggers hardSeek drift correction only while playing and drift exceeds threshold',
      () {
        final smallDrift = SyncPlayTimeSync.evaluateDrift(
          actualPosition: const Duration(seconds: 10, milliseconds: 400),
          expectedPosition: const Duration(seconds: 10),
          isPlaying: true,
        );
        expect(smallDrift.action, DriftCorrectionAction.none);

        final bigDrift = SyncPlayTimeSync.evaluateDrift(
          actualPosition: const Duration(seconds: 10),
          expectedPosition: const Duration(seconds: 11, milliseconds: 500),
          isPlaying: true,
        );
        expect(bigDrift.action, DriftCorrectionAction.hardSeek);
        expect(
          bigDrift.targetPosition,
          const Duration(seconds: 11, milliseconds: 500),
        );

        final pausedDrift = SyncPlayTimeSync.evaluateDrift(
          actualPosition: const Duration(seconds: 10),
          expectedPosition: const Duration(seconds: 25),
          isPlaying: false,
        );
        expect(pausedDrift.action, DriftCorrectionAction.none);
      },
    );
  });
}
