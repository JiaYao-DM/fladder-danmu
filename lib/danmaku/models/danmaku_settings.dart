import 'package:fladder/danmaku/models/danmaku_comment.dart';

class DanmakuSettings {
  const DanmakuSettings({
    this.enabled = true,
    this.fontSize = 18.0,
    this.opacity = 0.85,
    this.displayArea = 0.75,
    this.bottomSubtitleAvoidanceRatio = 0.12,
    this.scrollDurationSec = 8.0,
    this.strokeWidth = 1.5,
    this.preventOverlap = true,
    this.hideScroll = false,
    this.hideTop = false,
    this.hideBottom = false,
    this.hideColorful = false,
    this.maxPerSecond = 18,
    this.blockedKeywords = const [],
    this.itemOffsetsMs = const {},
  });

  final bool enabled;
  final double fontSize;
  final double opacity;
  final double displayArea;

  /// Bottom fraction of video canvas reserved to avoid overlapping ASS/SRT subtitles.
  final double bottomSubtitleAvoidanceRatio;

  /// Base scroll traversal time in seconds at 1.0x playback speed.
  final double scrollDurationSec;
  final double strokeWidth;
  final bool preventOverlap;
  final bool hideScroll;
  final bool hideTop;
  final bool hideBottom;
  final bool hideColorful;

  /// Maximum comments emitted per playback second to protect frame pacing.
  final int maxPerSecond;

  /// Plain substring rules or `/regex/` rules.
  final List<String> blockedKeywords;

  /// Per-item time offset in milliseconds (`itemId -> offsetMs`).
  final Map<String, int> itemOffsetsMs;

  int offsetMsFor(String? itemId) {
    if (itemId == null || itemId.isEmpty) return 0;
    return itemOffsetsMs[itemId] ?? 0;
  }

  /// Effective scroll duration scaled by [playbackRate].
  double effectiveScrollDurationSec(double playbackRate) {
    final safeRate = playbackRate.isFinite ? playbackRate.clamp(0.5, 3.0) : 1.0;
    return (scrollDurationSec / safeRate).clamp(2.5, 20.0);
  }

  bool isBlocked(DanmakuComment comment) {
    if (hideScroll && comment.mode == DanmakuMode.scroll) return true;
    if (hideTop && comment.mode == DanmakuMode.top) return true;
    if (hideBottom && comment.mode == DanmakuMode.bottom) return true;
    if (hideColorful && comment.isColorful) return true;

    if (blockedKeywords.isNotEmpty) {
      final textLower = comment.text.toLowerCase();
      for (final rawRule in blockedKeywords) {
        final rule = rawRule.trim();
        if (rule.isEmpty) continue;
        if (rule.length >= 2 && rule.startsWith('/') && rule.endsWith('/')) {
          final pattern = rule.substring(1, rule.length - 1);
          if (pattern.isEmpty) continue;
          try {
            if (RegExp(pattern, caseSensitive: false).hasMatch(comment.text)) {
              return true;
            }
          } catch (_) {
            // Invalid user regex: treat as literal substring fallback.
            if (textLower.contains(rule.toLowerCase())) return true;
          }
        } else if (textLower.contains(rule.toLowerCase())) {
          return true;
        }
      }
    }
    return false;
  }

  DanmakuSettings copyWith({
    bool? enabled,
    double? fontSize,
    double? opacity,
    double? displayArea,
    double? bottomSubtitleAvoidanceRatio,
    double? scrollDurationSec,
    double? strokeWidth,
    bool? preventOverlap,
    bool? hideScroll,
    bool? hideTop,
    bool? hideBottom,
    bool? hideColorful,
    int? maxPerSecond,
    List<String>? blockedKeywords,
    Map<String, int>? itemOffsetsMs,
  }) {
    return DanmakuSettings(
      enabled: enabled ?? this.enabled,
      fontSize: fontSize ?? this.fontSize,
      opacity: opacity ?? this.opacity,
      displayArea: displayArea ?? this.displayArea,
      bottomSubtitleAvoidanceRatio:
          bottomSubtitleAvoidanceRatio ?? this.bottomSubtitleAvoidanceRatio,
      scrollDurationSec: scrollDurationSec ?? this.scrollDurationSec,
      strokeWidth: strokeWidth ?? this.strokeWidth,
      preventOverlap: preventOverlap ?? this.preventOverlap,
      hideScroll: hideScroll ?? this.hideScroll,
      hideTop: hideTop ?? this.hideTop,
      hideBottom: hideBottom ?? this.hideBottom,
      hideColorful: hideColorful ?? this.hideColorful,
      maxPerSecond: maxPerSecond ?? this.maxPerSecond,
      blockedKeywords: blockedKeywords ?? this.blockedKeywords,
      itemOffsetsMs: itemOffsetsMs ?? this.itemOffsetsMs,
    );
  }

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'fontSize': fontSize,
    'opacity': opacity,
    'displayArea': displayArea,
    'bottomSubtitleAvoidanceRatio': bottomSubtitleAvoidanceRatio,
    'scrollDurationSec': scrollDurationSec,
    'strokeWidth': strokeWidth,
    'preventOverlap': preventOverlap,
    'hideScroll': hideScroll,
    'hideTop': hideTop,
    'hideBottom': hideBottom,
    'hideColorful': hideColorful,
    'maxPerSecond': maxPerSecond,
    'blockedKeywords': blockedKeywords,
    'itemOffsetsMs': itemOffsetsMs,
  };

  /// Non-sensitive subset suitable for `ShareableConfigBundle.danmakuPreferences`.
  Map<String, dynamic> toShareablePreferences() => {
    'enabled': enabled,
    'fontSize': fontSize,
    'opacity': opacity,
    'displayArea': displayArea,
    'bottomSubtitleAvoidanceRatio': bottomSubtitleAvoidanceRatio,
    'scrollDurationSec': scrollDurationSec,
    'strokeWidth': strokeWidth,
    'preventOverlap': preventOverlap,
    'hideScroll': hideScroll,
    'hideTop': hideTop,
    'hideBottom': hideBottom,
    'hideColorful': hideColorful,
    'maxPerSecond': maxPerSecond,
  };

  /// Merges imported shareable display preferences while keeping local
  /// [blockedKeywords] and per-item [itemOffsetsMs] untouched.
  DanmakuSettings applyShareablePreferences(Map<String, dynamic> prefs) {
    if (prefs.isEmpty) return this;
    return copyWith(
      enabled: prefs['enabled'] is bool ? prefs['enabled'] as bool : enabled,
      fontSize: prefs['fontSize'] is num
          ? (prefs['fontSize'] as num).toDouble().clamp(12.0, 32.0)
          : fontSize,
      opacity: prefs['opacity'] is num
          ? (prefs['opacity'] as num).toDouble().clamp(0.15, 1.0)
          : opacity,
      displayArea: prefs['displayArea'] is num
          ? (prefs['displayArea'] as num).toDouble().clamp(0.25, 1.0)
          : displayArea,
      bottomSubtitleAvoidanceRatio: prefs['bottomSubtitleAvoidanceRatio'] is num
          ? (prefs['bottomSubtitleAvoidanceRatio'] as num).toDouble().clamp(
              0.0,
              0.35,
            )
          : bottomSubtitleAvoidanceRatio,
      scrollDurationSec: prefs['scrollDurationSec'] is num
          ? (prefs['scrollDurationSec'] as num).toDouble().clamp(4.0, 14.0)
          : scrollDurationSec,
      strokeWidth: prefs['strokeWidth'] is num
          ? (prefs['strokeWidth'] as num).toDouble().clamp(0.0, 4.0)
          : strokeWidth,
      preventOverlap: prefs['preventOverlap'] is bool
          ? prefs['preventOverlap'] as bool
          : preventOverlap,
      hideScroll: prefs['hideScroll'] is bool
          ? prefs['hideScroll'] as bool
          : hideScroll,
      hideTop: prefs['hideTop'] is bool ? prefs['hideTop'] as bool : hideTop,
      hideBottom: prefs['hideBottom'] is bool
          ? prefs['hideBottom'] as bool
          : hideBottom,
      hideColorful: prefs['hideColorful'] is bool
          ? prefs['hideColorful'] as bool
          : hideColorful,
      maxPerSecond: prefs['maxPerSecond'] is num
          ? (prefs['maxPerSecond'] as num).toInt().clamp(4, 60)
          : maxPerSecond,
    );
  }

  factory DanmakuSettings.fromJson(Map<String, dynamic> json) {
    final rawBlocked = (json['blockedKeywords'] as List<dynamic>? ?? const [])
        .whereType<String>()
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();

    final rawOffsets = json['itemOffsetsMs'];
    final offsets = <String, int>{};
    if (rawOffsets is Map<String, dynamic>) {
      for (final entry in rawOffsets.entries) {
        final v = (entry.value as num?)?.toInt();
        if (v != null && v != 0) {
          offsets[entry.key] = v;
        }
      }
    }

    return DanmakuSettings(
      enabled: json['enabled'] as bool? ?? true,
      fontSize: ((json['fontSize'] as num?)?.toDouble() ?? 18.0).clamp(
        12.0,
        32.0,
      ),
      opacity: ((json['opacity'] as num?)?.toDouble() ?? 0.85).clamp(0.15, 1.0),
      displayArea: ((json['displayArea'] as num?)?.toDouble() ?? 0.75).clamp(
        0.25,
        1.0,
      ),
      bottomSubtitleAvoidanceRatio:
          ((json['bottomSubtitleAvoidanceRatio'] as num?)?.toDouble() ?? 0.12)
              .clamp(0.0, 0.35),
      scrollDurationSec:
          ((json['scrollDurationSec'] as num?)?.toDouble() ?? 8.0).clamp(
            4.0,
            14.0,
          ),
      strokeWidth: ((json['strokeWidth'] as num?)?.toDouble() ?? 1.5).clamp(
        0.0,
        4.0,
      ),
      preventOverlap: json['preventOverlap'] as bool? ?? true,
      hideScroll: json['hideScroll'] as bool? ?? false,
      hideTop: json['hideTop'] as bool? ?? false,
      hideBottom: json['hideBottom'] as bool? ?? false,
      hideColorful: json['hideColorful'] as bool? ?? false,
      maxPerSecond: ((json['maxPerSecond'] as num?)?.toInt() ?? 18).clamp(
        4,
        60,
      ),
      blockedKeywords: rawBlocked,
      itemOffsetsMs: offsets,
    );
  }
}
