import 'package:fladder/danmaku/models/danmaku_comment.dart';
import 'package:fladder/danmaku/models/danmaku_settings.dart';

/// Deterministic cursor-based danmaku emitter that synchronizes a sorted
/// [DanmakuTrack] with a continuous playback timeline, handling seeks,
/// backward jumps, late-comment pruning, per-second density caps, and offsets.
class DanmakuScheduler {
  DanmakuScheduler({this.maxLateWindowSec = 0.8});

  /// Comments older than `currentSec - maxLateWindowSec` are skipped instead of
  /// bursting on resume or jitter.
  final double maxLateWindowSec;

  DanmakuTrack? _track;
  int _cursor = 0;
  int _lastBucketSec = -1;
  int _emittedInBucket = 0;

  DanmakuTrack? get track => _track;
  int get cursor => _cursor;

  void attachTrack(
    DanmakuTrack? track, {
    required double currentTimelineSec,
    int offsetMs = 0,
  }) {
    _track = track;
    reanchor(currentTimelineSec: currentTimelineSec, offsetMs: offsetMs);
  }

  /// Re-anchors the cursor via binary search (call on seek, backward jump,
  /// SyncPlay jump, offset change, or item load).
  void reanchor({required double currentTimelineSec, int offsetMs = 0}) {
    final active = _track;
    _lastBucketSec = -1;
    _emittedInBucket = 0;
    if (active == null || !active.hasComments) {
      _cursor = 0;
      return;
    }
    final adjustedSec = (currentTimelineSec + offsetMs / 1000.0).clamp(
      0.0,
      double.infinity,
    );
    _cursor = active.lowerBoundIndex(adjustedSec);
  }

  /// Collects comments due up to [currentTimelineSec] while enforcing
  /// [settings] filters, [maxLateWindowSec], and [DanmakuSettings.maxPerSecond].
  List<DanmakuComment> collectDue({
    required double currentTimelineSec,
    required DanmakuSettings settings,
    int offsetMs = 0,
  }) {
    final active = _track;
    if (!settings.enabled || active == null || !active.hasComments) {
      return const [];
    }

    final adjustedSec = currentTimelineSec + offsetMs / 1000.0;
    if (adjustedSec < 0) return const [];

    final comments = active.comments;
    if (_cursor >= comments.length) return const [];

    // Fast-forward stale comments that fell outside the late tolerance window.
    final minAcceptableSec = adjustedSec - maxLateWindowSec;
    while (_cursor < comments.length &&
        comments[_cursor].timeSec < minAcceptableSec) {
      _cursor++;
    }

    final due = <DanmakuComment>[];
    final currentBucket = adjustedSec.floor();
    if (currentBucket != _lastBucketSec) {
      _lastBucketSec = currentBucket;
      _emittedInBucket = 0;
    }

    while (_cursor < comments.length &&
        comments[_cursor].timeSec <= adjustedSec) {
      final comment = comments[_cursor++];
      if (settings.isBlocked(comment)) continue;
      if (_emittedInBucket >= settings.maxPerSecond) continue;
      _emittedInBucket++;
      due.add(comment);
    }

    return due;
  }
}
