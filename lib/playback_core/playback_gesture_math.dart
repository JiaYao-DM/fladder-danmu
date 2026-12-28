/// Pure math helpers for mobile video player touch gestures:
/// - Full-screen horizontal scrub-to-seek (with upward slide cancel)
/// - Full-screen long-press variable speed boost (1.5x / 2.0x / 3.0x with hysteresis)
/// - Vertical safe-band edge guard (avoiding iOS Home indicator & notification bar)
class PlaybackGestureMath {
  PlaybackGestureMath._();

  /// Minimum upward vertical drag distance (px) during a horizontal scrub to cancel.
  static const double horizontalScrubCancelDy = -72.0;

  /// Horizontal drag threshold (px) from long-press origin to step speed tier.
  static const double longPressSpeedTierStepPx = 48.0;

  /// Hysteresis margin (px) to prevent jitter when hovering near a tier boundary.
  static const double longPressSpeedHysteresisPx = 12.0;

  /// Available long-press boost speed tiers when sliding horizontally while holding.
  static const List<double> longPressSpeedTiers = <double>[1.5, 2.0, 3.0];

  /// Top/bottom fraction of the viewport excluded from horizontal/vertical gestures
  /// to avoid hijacking OS status bar / home indicator / bottom progress bar drags.
  static const double verticalEdgeMarginRatio = 0.10;

  /// Returns whether a touch vertical coordinate [dy] is safely inside the gesture band.
  static bool isInsideGestureSafeVerticalBand({
    required double dy,
    required double viewportHeight,
  }) {
    if (!dy.isFinite || !viewportHeight.isFinite || viewportHeight <= 0) {
      return false;
    }
    final minY = viewportHeight * verticalEdgeMarginRatio;
    final maxY = viewportHeight * (1.0 - verticalEdgeMarginRatio);
    return dy >= minY && dy <= maxY;
  }

  /// Maps a full-width horizontal drag across [viewportWidth] to a target playback
  /// position starting from [startPosition].
  ///
  /// Uses dynamic sensitivity: a full-width drag spans `25%` of total video duration,
  /// clamped to `[45s, 180s]` (and capped to [duration] for clips shorter than 45s)
  /// so both 20-minute episodes (~75s/width) and 2.5-hour movies (180s/width) feel crisp.
  static Duration computeHorizontalScrubTarget({
    required Duration startPosition,
    required Duration duration,
    required double totalDeltaDx,
    required double viewportWidth,
  }) {
    if (duration <= Duration.zero ||
        !totalDeltaDx.isFinite ||
        !viewportWidth.isFinite ||
        viewportWidth <= 0) {
      return startPosition.isNegative
          ? Duration.zero
          : (duration > Duration.zero && startPosition > duration
                ? duration
                : startPosition);
    }

    final totalSeconds = duration.inMilliseconds / 1000.0;
    final desiredSpanSec = (totalSeconds * 0.25).clamp(45.0, 180.0);
    final effectiveSpanSec = totalSeconds < desiredSpanSec
        ? totalSeconds
        : desiredSpanSec;

    final fraction = totalDeltaDx / viewportWidth;
    final deltaMs = (fraction * effectiveSpanSec * 1000.0).round();
    final targetMs = (startPosition.inMilliseconds + deltaMs).clamp(
      0,
      duration.inMilliseconds,
    );
    return Duration(milliseconds: targetMs);
  }

  /// Returns true when the finger has moved high enough upward during horizontal
  /// scrubbing to enter the cancel zone (`totalDeltaDy <= -72px`).
  static bool isHorizontalScrubCancelled({required double totalDeltaDy}) {
    if (!totalDeltaDy.isFinite) return false;
    return totalDeltaDy <= horizontalScrubCancelDy;
  }

  /// Resolves the active long-press boost rate while the user holds and optionally
  /// slides left (`1.5x`) or right (`3.0x`) from the press origin.
  ///
  /// When [currentRate] is provided, applies a `12px` hysteresis band around the
  /// tier boundaries to prevent rapid oscillation.
  static double resolveLongPressBoostRate({
    required double baseBoostRate,
    required double horizontalOffsetPx,
    double? currentRate,
  }) {
    final safeBase = baseBoostRate.isFinite
        ? baseBoostRate.clamp(1.25, 3.0).toDouble()
        : 2.0;
    final lowTier = safeBase > 1.5 ? 1.5 : (safeBase * 0.75).clamp(1.25, 1.5);
    final highTier = safeBase < 3.0 ? 3.0 : safeBase;

    if (!horizontalOffsetPx.isFinite) return currentRate ?? safeBase;

    const step = longPressSpeedTierStepPx;
    const hyst = longPressSpeedHysteresisPx;

    if (currentRate != null) {
      if ((currentRate - lowTier).abs() < 0.01) {
        if (horizontalOffsetPx < -step + hyst) return lowTier;
      } else if ((currentRate - highTier).abs() < 0.01) {
        if (horizontalOffsetPx > step - hyst) return highTier;
      } else {
        if (horizontalOffsetPx > -step - hyst &&
            horizontalOffsetPx < step + hyst) {
          return safeBase;
        }
      }
    }

    if (horizontalOffsetPx <= -step) return lowTier;
    if (horizontalOffsetPx >= step) return highTier;
    return safeBase;
  }

  /// Formats a signed scrub delta such as `+00:42`, `-01:15`, or `+01:02:05`.
  static String formatSignedDelta(Duration delta) {
    final sign = delta.isNegative ? '-' : '+';
    final abs = delta.abs();
    final hours = abs.inHours;
    final minutes = abs.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = abs.inSeconds.remainder(60).toString().padLeft(2, '0');
    if (hours > 0) {
      return '$sign${hours.toString().padLeft(2, '0')}:$minutes:$seconds';
    }
    return '$sign$minutes:$seconds';
  }
}
