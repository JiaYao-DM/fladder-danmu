import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fladder/providers/video_player_provider.dart';
import 'package:fladder/wrappers/players/player_states.dart';

/// High-precision immutable snapshot of underlying playback state captured
/// directly from [PlayerState], bypassing UI-level throttling.
class PlaybackTimelineSnapshot {
  const PlaybackTimelineSnapshot({
    this.rawPosition = Duration.zero,
    this.duration = Duration.zero,
    this.buffer = Duration.zero,
    this.playing = false,
    this.buffering = false,
    this.completed = false,
    this.rate = 1.0,
    this.capturedAtMicros = 0,
    this.epoch = 0,
  });

  final Duration rawPosition;
  final Duration duration;
  final Duration buffer;
  final bool playing;
  final bool buffering;
  final bool completed;
  final double rate;
  final int capturedAtMicros;
  final int epoch;

  /// Estimates the playback position at monotonic clock timestamp [nowMicros].
  ///
  /// When paused, buffering, or completed, the position never advances beyond
  /// [rawPosition].
  Duration estimatedPositionAt(int nowMicros) {
    if (!playing || buffering || completed || rate <= 0) {
      return _clampDuration(rawPosition);
    }
    final elapsedMicros = math.max(0, nowMicros - capturedAtMicros);
    final extrapolatedMicros =
        rawPosition.inMicroseconds + (elapsedMicros * rate).round();
    return _clampDuration(Duration(microseconds: extrapolatedMicros));
  }

  Duration _clampDuration(Duration value) {
    if (value < Duration.zero) return Duration.zero;
    if (duration > Duration.zero && value > duration) return duration;
    return value;
  }

  PlaybackTimelineSnapshot copyWith({
    Duration? rawPosition,
    Duration? duration,
    Duration? buffer,
    bool? playing,
    bool? buffering,
    bool? completed,
    double? rate,
    int? capturedAtMicros,
    int? epoch,
  }) {
    return PlaybackTimelineSnapshot(
      rawPosition: rawPosition ?? this.rawPosition,
      duration: duration ?? this.duration,
      buffer: buffer ?? this.buffer,
      playing: playing ?? this.playing,
      buffering: buffering ?? this.buffering,
      completed: completed ?? this.completed,
      rate: rate ?? this.rate,
      capturedAtMicros: capturedAtMicros ?? this.capturedAtMicros,
      epoch: epoch ?? this.epoch,
    );
  }
}

enum TimelineDiscontinuityReason {
  seek,
  backwardJump,
  itemChanged,
  rateChanged,
  externalReset,
}

class PlaybackTimelineDiscontinuity {
  const PlaybackTimelineDiscontinuity({
    required this.fromPosition,
    required this.toPosition,
    required this.reason,
    required this.epoch,
  });

  final Duration fromPosition;
  final Duration toPosition;
  final TimelineDiscontinuityReason reason;
  final int epoch;
}

typedef MonotonicClockMicros = int Function();

int _defaultMonotonicMicros() => _sharedStopwatch.elapsedMicroseconds;
final Stopwatch _sharedStopwatch = Stopwatch()..start();

/// Shared high-precision playback timeline used by danmaku rendering and
/// SyncPlay drift calculation without altering Fladder's UI refresh throttling.
class PlaybackTimelineController {
  PlaybackTimelineController({
    MonotonicClockMicros? clockMicros,
    this.seekJumpThreshold = const Duration(milliseconds: 1200),
    this.backwardJumpThreshold = const Duration(milliseconds: 200),
  }) : _clockMicros = clockMicros ?? _defaultMonotonicMicros {
    _snapshot = PlaybackTimelineSnapshot(capturedAtMicros: _clockMicros());
  }

  final MonotonicClockMicros _clockMicros;
  final Duration seekJumpThreshold;
  final Duration backwardJumpThreshold;

  final StreamController<PlaybackTimelineSnapshot> _snapshotController =
      StreamController<PlaybackTimelineSnapshot>.broadcast();
  final StreamController<PlaybackTimelineDiscontinuity>
  _discontinuityController =
      StreamController<PlaybackTimelineDiscontinuity>.broadcast();

  StreamSubscription<PlayerState>? _subscription;
  late PlaybackTimelineSnapshot _snapshot;
  bool _hasReceivedSampleInEpoch = false;
  bool _disposed = false;

  PlaybackTimelineSnapshot get currentSnapshot => _snapshot;

  Duration get currentPosition => _snapshot.estimatedPositionAt(_clockMicros());

  Stream<PlaybackTimelineSnapshot> get snapshots => _snapshotController.stream;

  Stream<PlaybackTimelineDiscontinuity> get discontinuities =>
      _discontinuityController.stream;

  void attachToStream(Stream<PlayerState> stream, {PlayerState? initialState}) {
    _subscription?.cancel();
    if (initialState != null) {
      ingestState(initialState);
    }
    _subscription = stream.listen(ingestState);
  }

  void ingestState(PlayerState state) {
    if (_disposed) return;

    final now = _clockMicros();
    final previous = _snapshot;
    final expectedPosition = previous.estimatedPositionAt(now);
    final incomingPosition = state.position < Duration.zero
        ? Duration.zero
        : state.position;
    final incomingRate = state.rate.isFinite && state.rate > 0
        ? state.rate
        : previous.rate;

    if (_hasReceivedSampleInEpoch) {
      final delta = incomingPosition - expectedPosition;
      if (delta < -backwardJumpThreshold) {
        _emitDiscontinuity(
          fromPosition: expectedPosition,
          toPosition: incomingPosition,
          reason: TimelineDiscontinuityReason.backwardJump,
          epoch: previous.epoch,
        );
      } else if (delta > seekJumpThreshold) {
        _emitDiscontinuity(
          fromPosition: expectedPosition,
          toPosition: incomingPosition,
          reason: TimelineDiscontinuityReason.seek,
          epoch: previous.epoch,
        );
      } else if ((incomingRate - previous.rate).abs() > 0.001) {
        _emitDiscontinuity(
          fromPosition: expectedPosition,
          toPosition: incomingPosition,
          reason: TimelineDiscontinuityReason.rateChanged,
          epoch: previous.epoch,
        );
      }
    }

    _hasReceivedSampleInEpoch = true;
    _snapshot = PlaybackTimelineSnapshot(
      rawPosition: incomingPosition,
      duration: state.duration < Duration.zero ? Duration.zero : state.duration,
      buffer: state.buffer < Duration.zero ? Duration.zero : state.buffer,
      playing: state.playing,
      buffering: state.buffering,
      completed: state.completed,
      rate: incomingRate,
      capturedAtMicros: now,
      epoch: previous.epoch,
    );

    if (!_snapshotController.isClosed) {
      _snapshotController.add(_snapshot);
    }
  }

  /// Explicitly records an applied seek (including while paused) so consumers
  /// immediately re-anchor without waiting for backend position events.
  void notifySeekApplied(Duration targetPosition) {
    if (_disposed) return;
    final now = _clockMicros();
    final from = _snapshot.estimatedPositionAt(now);
    final clamped = targetPosition < Duration.zero
        ? Duration.zero
        : targetPosition;
    _snapshot = _snapshot.copyWith(rawPosition: clamped, capturedAtMicros: now);
    _hasReceivedSampleInEpoch = true;
    _emitDiscontinuity(
      fromPosition: from,
      toPosition: clamped,
      reason: clamped < from
          ? TimelineDiscontinuityReason.backwardJump
          : TimelineDiscontinuityReason.seek,
      epoch: _snapshot.epoch,
    );
    if (!_snapshotController.isClosed) {
      _snapshotController.add(_snapshot);
    }
  }

  /// Advances the timeline epoch when switching media items or reloading streams.
  void resetForNewItem({
    Duration startPosition = Duration.zero,
    TimelineDiscontinuityReason reason =
        TimelineDiscontinuityReason.itemChanged,
  }) {
    if (_disposed) return;
    final now = _clockMicros();
    final from = _snapshot.estimatedPositionAt(now);
    final clamped = startPosition < Duration.zero
        ? Duration.zero
        : startPosition;
    final nextEpoch = _snapshot.epoch + 1;
    _hasReceivedSampleInEpoch = false;
    _snapshot = PlaybackTimelineSnapshot(
      rawPosition: clamped,
      duration: Duration.zero,
      buffer: Duration.zero,
      playing: false,
      buffering: true,
      completed: false,
      rate: 1.0,
      capturedAtMicros: now,
      epoch: nextEpoch,
    );
    _emitDiscontinuity(
      fromPosition: from,
      toPosition: clamped,
      reason: reason,
      epoch: nextEpoch,
    );
    if (!_snapshotController.isClosed) {
      _snapshotController.add(_snapshot);
    }
  }

  void _emitDiscontinuity({
    required Duration fromPosition,
    required Duration toPosition,
    required TimelineDiscontinuityReason reason,
    required int epoch,
  }) {
    if (!_discontinuityController.isClosed) {
      _discontinuityController.add(
        PlaybackTimelineDiscontinuity(
          fromPosition: fromPosition,
          toPosition: toPosition,
          reason: reason,
          epoch: epoch,
        ),
      );
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _subscription?.cancel();
    _snapshotController.close();
    _discontinuityController.close();
  }
}

final playbackTimelineProvider = Provider<PlaybackTimelineController>((ref) {
  final controller = PlaybackTimelineController();
  final wrapper = ref.watch(videoPlayerProvider);
  controller.attachToStream(
    wrapper.stateStream,
    initialState: wrapper.lastState,
  );
  ref.onDispose(controller.dispose);
  return controller;
});
