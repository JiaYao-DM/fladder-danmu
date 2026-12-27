import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:fladder/playback_core/playback_command_coordinator.dart';

void main() {
  group('PlaybackCommandCoordinator', () {
    test('executes queued commands strictly in FIFO serial order', () async {
      final coordinator = PlaybackCommandCoordinator();
      final trace = <String>[];
      final firstGate = Completer<void>();

      final f1 = coordinator.submit(
        const PlaybackCommandRequest(
          kind: PlaybackCommandKind.pause,
          source: PlaybackCommandSource.local,
        ),
        () async {
          trace.add('start-1:${coordinator.activeSource?.name}');
          await firstGate.future;
          trace.add('end-1');
        },
      );

      final f2 = coordinator.submit(
        const PlaybackCommandRequest(
          kind: PlaybackCommandKind.seek,
          source: PlaybackCommandSource.remote,
          position: Duration(seconds: 42),
        ),
        () async {
          trace.add('run-2:${coordinator.activeSource?.name}');
        },
      );

      await Future<void>.delayed(Duration.zero);
      expect(trace, ['start-1:local']);

      firstGate.complete();
      final r1 = await f1;
      final r2 = await f2;

      expect(r1.executed, isTrue);
      expect(r2.executed, isTrue);
      expect(trace, ['start-1:local', 'end-1', 'run-2:remote']);
      expect(coordinator.activeSource, isNull);
    });

    test('drops stale commands after epoch advance or expiry', () async {
      var now = DateTime.utc(2026, 12, 27, 12, 0, 0);
      final coordinator = PlaybackCommandCoordinator(clock: () => now);
      final gate = Completer<void>();
      var staleExecuted = false;

      final epoch0 = coordinator.sessionEpoch;
      final first = coordinator.submit(
        PlaybackCommandRequest(
          kind: PlaybackCommandKind.play,
          source: PlaybackCommandSource.remote,
          expectedEpoch: epoch0,
        ),
        () => gate.future,
      );

      final queuedStale = coordinator.submit(
        PlaybackCommandRequest(
          kind: PlaybackCommandKind.seek,
          source: PlaybackCommandSource.remote,
          expectedEpoch: epoch0,
          position: const Duration(seconds: 20),
        ),
        () async {
          staleExecuted = true;
        },
      );

      // Advance epoch while first command is still running.
      coordinator.advanceEpoch();
      gate.complete();
      await first;
      final staleResult = await queuedStale;

      expect(staleExecuted, isFalse);
      expect(staleResult.executed, isFalse);
      expect(staleResult.droppedStale, isTrue);

      // Expired command is dropped immediately.
      final expiredResult = await coordinator.submit(
        PlaybackCommandRequest(
          kind: PlaybackCommandKind.pause,
          source: PlaybackCommandSource.remote,
          expiresAt: now.subtract(const Duration(seconds: 1)),
        ),
        () async {
          staleExecuted = true;
        },
      );
      expect(expiredResult.droppedStale, isTrue);
      expect(staleExecuted, isFalse);
    });

    test(
      'intercepts local commands when SyncPlay interceptor is registered while allowing remote and recovery',
      () async {
        final coordinator = PlaybackCommandCoordinator();
        final interceptedKinds = <PlaybackCommandKind>[];
        final executedSources = <PlaybackCommandSource>[];

        coordinator.setLocalInterceptor((req) async {
          interceptedKinds.add(req.kind);
          return true;
        });

        final localRes = await coordinator.submit(
          const PlaybackCommandRequest(
            kind: PlaybackCommandKind.pause,
            source: PlaybackCommandSource.local,
          ),
          () async => executedSources.add(PlaybackCommandSource.local),
        );
        final remoteRes = await coordinator.submit(
          const PlaybackCommandRequest(
            kind: PlaybackCommandKind.pause,
            source: PlaybackCommandSource.remote,
          ),
          () async => executedSources.add(PlaybackCommandSource.remote),
        );
        final recoveryRes = await coordinator.submit(
          const PlaybackCommandRequest(
            kind: PlaybackCommandKind.loadItem,
            source: PlaybackCommandSource.recovery,
          ),
          () async => executedSources.add(PlaybackCommandSource.recovery),
        );

        expect(localRes.intercepted, isTrue);
        expect(localRes.executed, isFalse);
        expect(remoteRes.executed, isTrue);
        expect(recoveryRes.executed, isTrue);
        expect(interceptedKinds, [PlaybackCommandKind.pause]);
        expect(executedSources, [
          PlaybackCommandSource.remote,
          PlaybackCommandSource.recovery,
        ]);
      },
    );

    test(
      'tracks suppressAutoPlayOnLoad toggle for SyncPlay load-paused state',
      () {
        final coordinator = PlaybackCommandCoordinator();
        expect(coordinator.suppressAutoPlayOnLoad, isFalse);
        coordinator.setSuppressAutoPlayOnLoad(true);
        expect(coordinator.suppressAutoPlayOnLoad, isTrue);
        coordinator.setSuppressAutoPlayOnLoad(false);
        expect(coordinator.suppressAutoPlayOnLoad, isFalse);
      },
    );
  });
}
