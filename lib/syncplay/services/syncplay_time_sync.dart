import 'dart:math' as math;

import 'package:fladder/jellyfin/jellyfin_open_api.enums.swagger.dart';
import 'package:fladder/syncplay/models/syncplay_messages.dart';

/// Jellyfin `PositionTicks` resolution: 10,000 ticks per millisecond.
const int jellyfinTicksPerMs = 10000;

class TimeSyncSample {
  const TimeSyncSample({
    required this.offsetMs,
    required this.rttMs,
    required this.oneWayLatencyMs,
    required this.capturedAtUtc,
  });

  /// `estimatedServerUtcMs = localUtcMs + offsetMs`.
  final int offsetMs;
  final int rttMs;
  final int oneWayLatencyMs;
  final DateTime capturedAtUtc;
}

class SyncPlayCommandSchedule {
  const SyncPlayCommandSchedule({
    required this.command,
    required this.targetPosition,
    required this.executeAfter,
    required this.shouldPlay,
  });

  final SendCommandType command;
  final Duration targetPosition;
  final Duration executeAfter;
  final bool shouldPlay;
}

enum DriftCorrectionAction { none, hardSeek }

class DriftCorrectionDecision {
  const DriftCorrectionDecision({
    required this.action,
    required this.driftMs,
    this.targetPosition,
  });

  final DriftCorrectionAction action;
  final int driftMs;
  final Duration? targetPosition;
}

/// Implements Jellyfin `10.10.7` NTP-style clock sync over `GET /GetUtcTime`
/// (`RequestReceptionTime` / `ResponseTransmissionTime`), reports one-way
/// latency to `POST /SyncPlay/Ping`, and computes exact tick-to-ms command timing.
class SyncPlayTimeSync {
  SyncPlayTimeSync({this.maxSamples = 8, DateTime Function()? localUtcClock})
    : _localUtcClock = localUtcClock ?? (() => DateTime.now().toUtc());

  final int maxSamples;
  final DateTime Function() _localUtcClock;
  final List<TimeSyncSample> _samples = [];

  int _offsetMs = 0;
  int _rttMs = 0;
  int _oneWayLatencyMs = 0;

  bool get hasEstimate => _samples.isNotEmpty;
  int get serverTimeOffsetMs => _offsetMs;
  int get lastRttMs => _rttMs;
  int get oneWayLatencyMs => _oneWayLatencyMs;

  DateTime estimatedServerNowUtc([DateTime? localNowUtc]) {
    final now = (localNowUtc ?? _localUtcClock()).toUtc();
    return now.add(Duration(milliseconds: _offsetMs));
  }

  void reset() {
    _samples.clear();
    _offsetMs = 0;
    _rttMs = 0;
    _oneWayLatencyMs = 0;
  }

  /// Records one `GET /GetUtcTime` round-trip sample following NTP / `TimeSyncCore.js`:
  /// - `t0`: client request send time (UTC)
  /// - `t1`: server `RequestReceptionTime` (UTC)
  /// - `t2`: server `ResponseTransmissionTime` (UTC)
  /// - `t3`: client response receive time (UTC)
  TimeSyncSample recordUtcTimeSample({
    required DateTime requestSentUtc,
    required DateTime serverReceptionUtc,
    required DateTime serverTransmissionUtc,
    required DateTime responseReceivedUtc,
  }) {
    final t0 = requestSentUtc.toUtc().millisecondsSinceEpoch;
    final t1 = serverReceptionUtc.toUtc().millisecondsSinceEpoch;
    final t2 = serverTransmissionUtc.toUtc().millisecondsSinceEpoch;
    final t3 = responseReceivedUtc.toUtc().millisecondsSinceEpoch;

    final rawRtt = (t3 - t0) - (t2 - t1);
    final rttMs = math.max(0, rawRtt);
    final offsetMs = (((t1 - t0) + (t2 - t3)) / 2.0).round();
    final oneWayMs = (rttMs / 2.0).round();

    final sample = TimeSyncSample(
      offsetMs: offsetMs,
      rttMs: rttMs,
      oneWayLatencyMs: oneWayMs,
      capturedAtUtc: responseReceivedUtc.toUtc(),
    );

    _samples.add(sample);
    while (_samples.length > maxSamples) {
      _samples.removeAt(0);
    }

    // Select the lowest-RTT sample (matching Jellyfin Web TimeSync low-latency filter)
    // to reject asymmetric latency spikes.
    var best = _samples.first;
    for (final s in _samples) {
      if (s.rttMs < best.rttMs) {
        best = s;
      }
    }
    _offsetMs = best.offsetMs;
    _rttMs = best.rttMs;
    _oneWayLatencyMs = best.oneWayLatencyMs;

    return sample;
  }

  static Duration ticksToDuration(int? positionTicks) {
    if (positionTicks == null || positionTicks <= 0) return Duration.zero;
    return Duration(milliseconds: positionTicks ~/ jellyfinTicksPerMs);
  }

  static int durationToTicks(Duration position) {
    if (position <= Duration.zero) return 0;
    return position.inMilliseconds * jellyfinTicksPerMs;
  }

  /// Computes exact target playback position and scheduling delay for [cmd].
  ///
  /// Rules strictly aligned with Jellyfin 10.10.7:
  /// - Only `Unpause` advances target position by elapsed server time after `When`.
  /// - Future `When` timestamps produce a positive `executeAfter` delay instead
  ///   of subtracting time or executing prematurely.
  /// - `Pause` and `Stop` NEVER accumulate elapsed time beyond `PositionTicks`.
  SyncPlayCommandSchedule computeCommandExecution(
    SyncPlayRemoteCommand cmd, {
    DateTime? localNowUtc,
  }) {
    final serverNow = estimatedServerNowUtc(localNowUtc);
    final baseMs = math.max(0, (cmd.positionTicks ?? 0) ~/ jellyfinTicksPerMs);
    final deltaUntilWhenMs = cmd.whenUtc
        .toUtc()
        .difference(serverNow)
        .inMilliseconds;

    switch (cmd.command) {
      case SendCommandType.unpause:
        if (deltaUntilWhenMs > 0) {
          return SyncPlayCommandSchedule(
            command: cmd.command,
            targetPosition: Duration(milliseconds: baseMs),
            executeAfter: Duration(milliseconds: deltaUntilWhenMs),
            shouldPlay: true,
          );
        }
        final elapsedMs = -deltaUntilWhenMs;
        return SyncPlayCommandSchedule(
          command: cmd.command,
          targetPosition: Duration(milliseconds: baseMs + elapsedMs),
          executeAfter: Duration.zero,
          shouldPlay: true,
        );

      case SendCommandType.pause:
        return SyncPlayCommandSchedule(
          command: cmd.command,
          targetPosition: Duration(milliseconds: baseMs),
          executeAfter: deltaUntilWhenMs > 0
              ? Duration(milliseconds: deltaUntilWhenMs)
              : Duration.zero,
          shouldPlay: false,
        );

      case SendCommandType.stop:
        return SyncPlayCommandSchedule(
          command: cmd.command,
          targetPosition: Duration.zero,
          executeAfter: Duration.zero,
          shouldPlay: false,
        );

      case SendCommandType.seek:
        return SyncPlayCommandSchedule(
          command: cmd.command,
          targetPosition: Duration(milliseconds: baseMs),
          executeAfter: Duration.zero,
          shouldPlay: false,
        );

      case SendCommandType.swaggerGeneratedUnknown:
        return SyncPlayCommandSchedule(
          command: cmd.command,
          targetPosition: Duration(milliseconds: baseMs),
          executeAfter: Duration.zero,
          shouldPlay: false,
        );
    }
  }

  /// Phase 3 first-edition drift policy: hard-seek correction only when active
  /// playback drifts beyond [hardSeekThreshold] (default 1000ms).
  static DriftCorrectionDecision evaluateDrift({
    required Duration actualPosition,
    required Duration expectedPosition,
    required bool isPlaying,
    Duration hardSeekThreshold = const Duration(milliseconds: 1000),
  }) {
    final driftMs = (actualPosition - expectedPosition).inMilliseconds;
    if (!isPlaying || driftMs.abs() <= hardSeekThreshold.inMilliseconds) {
      return DriftCorrectionDecision(
        action: DriftCorrectionAction.none,
        driftMs: driftMs,
      );
    }
    return DriftCorrectionDecision(
      action: DriftCorrectionAction.hardSeek,
      driftMs: driftMs,
      targetPosition: expectedPosition < Duration.zero
          ? Duration.zero
          : expectedPosition,
    );
  }
}
