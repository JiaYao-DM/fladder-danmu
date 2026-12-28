import 'package:material_ui/material_ui.dart';

import 'package:fladder/models/items/trick_play_model.dart';
import 'package:fladder/playback_core/playback_gesture_math.dart';
import 'package:fladder/util/duration_extensions.dart';
import 'package:fladder/widgets/shared/trick_play_image.dart';

/// Center HUD shown while the user horizontally drags across the video canvas to scrub.
class VideoPlayerScrubOverlay extends StatelessWidget {
  const VideoPlayerScrubOverlay({
    required this.visible,
    required this.startPosition,
    required this.targetPosition,
    required this.duration,
    required this.cancelled,
    this.trickPlay,
    super.key,
  });

  final bool visible;
  final Duration startPosition;
  final Duration targetPosition;
  final Duration duration;
  final bool cancelled;
  final TrickPlayModel? trickPlay;

  @override
  Widget build(BuildContext context) {
    final delta = targetPosition - startPosition;
    final deltaLabel = PlaybackGestureMath.formatSignedDelta(delta);
    final progress = duration.inMilliseconds > 0
        ? (targetPosition.inMilliseconds / duration.inMilliseconds).clamp(
            0.0,
            1.0,
          )
        : 0.0;
    final hasTrickPlay =
        trickPlay != null &&
        trickPlay!.images.isNotEmpty &&
        trickPlay!.width > 0 &&
        trickPlay!.height > 0;
    final accentColor = cancelled
        ? Theme.of(context).colorScheme.error
        : Theme.of(context).colorScheme.primary;

    return IgnorePointer(
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 120),
        opacity: visible ? 1.0 : 0.0,
        child: Center(
          child: Container(
            constraints: const BoxConstraints(minWidth: 210, maxWidth: 280),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.84),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: cancelled
                    ? accentColor.withValues(alpha: 0.7)
                    : Colors.white.withValues(alpha: 0.14),
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (hasTrickPlay && !cancelled) ...[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: SizedBox(
                      width: 216,
                      child: AspectRatio(
                        aspectRatio:
                            trickPlay!.width.toDouble() /
                            trickPlay!.height.toDouble(),
                        child: TrickPlayImage(
                          trickPlay!,
                          position: targetPosition,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
                if (cancelled)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.undo_rounded, color: accentColor, size: 18),
                      const SizedBox(width: 6),
                      Text(
                        '松手取消进度调整',
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          color: accentColor,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  )
                else ...[
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Text(
                        targetPosition.readAbleDuration,
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                            ),
                      ),
                      Text(
                        ' / ${duration.readAbleDuration}',
                        style: Theme.of(
                          context,
                        ).textTheme.bodySmall?.copyWith(color: Colors.white70),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    deltaLabel,
                    style: Theme.of(context).textTheme.labelLarge?.copyWith(
                      color: accentColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: progress,
                      minHeight: 4,
                      backgroundColor: Colors.white24,
                      valueColor: AlwaysStoppedAnimation<Color>(accentColor),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '上滑可取消',
                    style: Theme.of(
                      context,
                    ).textTheme.labelSmall?.copyWith(color: Colors.white54),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Persistent top banner while long-press speed boost is active (or notice when locked in SyncPlay).
class VideoPlayerSpeedBoostBanner extends StatelessWidget {
  const VideoPlayerSpeedBoostBanner({
    required this.active,
    required this.currentRate,
    required this.baseBoostRate,
    this.syncPlayLockedNotice = false,
    super.key,
  });

  final bool active;
  final double currentRate;
  final double baseBoostRate;
  final bool syncPlayLockedNotice;

  @override
  Widget build(BuildContext context) {
    final visible = active || syncPlayLockedNotice;
    final primaryColor = Theme.of(context).colorScheme.primary;
    final safeBase = baseBoostRate.isFinite
        ? baseBoostRate.clamp(1.25, 3.0).toDouble()
        : 2.0;
    final lowTier = safeBase > 1.5 ? 1.5 : (safeBase * 0.75).clamp(1.25, 1.5);
    final highTier = safeBase < 3.0 ? 3.0 : safeBase;
    final tiers = <double>[
      lowTier,
      if ((safeBase - lowTier).abs() > 0.01 &&
          (highTier - safeBase).abs() > 0.01)
        safeBase,
      if ((highTier - lowTier).abs() > 0.01) highTier,
    ];

    return IgnorePointer(
      child: SafeArea(
        bottom: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: Padding(
            padding: const EdgeInsets.only(top: 18),
            child: AnimatedOpacity(
              duration: const Duration(milliseconds: 140),
              opacity: visible ? 1.0 : 0.0,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.80),
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.16),
                  ),
                ),
                child: syncPlayLockedNotice && !active
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.sync_lock_rounded,
                            color: primaryColor,
                            size: 16,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            '一起看模式已锁定 1.0x，不支持长按倍速',
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(color: Colors.white),
                          ),
                        ],
                      )
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.fast_forward_rounded,
                                color: primaryColor,
                                size: 18,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                '倍速播放中 ${_formatRate(currentRate)}x',
                                style: Theme.of(context).textTheme.labelLarge
                                    ?.copyWith(
                                      color: Colors.white,
                                      fontWeight: FontWeight.bold,
                                    ),
                              ),
                              const SizedBox(width: 10),
                              for (var i = 0; i < tiers.length; i++) ...[
                                if (i > 0)
                                  const Padding(
                                    padding: EdgeInsets.symmetric(
                                      horizontal: 4,
                                    ),
                                    child: Text(
                                      '·',
                                      style: TextStyle(color: Colors.white38),
                                    ),
                                  ),
                                Text(
                                  '${_formatRate(tiers[i])}x',
                                  style: Theme.of(context).textTheme.labelSmall
                                      ?.copyWith(
                                        color:
                                            (currentRate - tiers[i]).abs() <
                                                0.01
                                            ? primaryColor
                                            : Colors.white54,
                                        fontWeight:
                                            (currentRate - tiers[i]).abs() <
                                                0.01
                                            ? FontWeight.bold
                                            : FontWeight.normal,
                                      ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '左右滑动切换倍速 · 松手恢复',
                            style: Theme.of(context).textTheme.labelSmall
                                ?.copyWith(color: Colors.white60, fontSize: 10),
                          ),
                        ],
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _formatRate(double rate) {
    final fixed = rate.toStringAsFixed(2);
    if (fixed.endsWith('0')) {
      return rate.toStringAsFixed(1);
    }
    return fixed;
  }
}
