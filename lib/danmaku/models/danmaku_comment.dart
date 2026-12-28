import 'dart:math' as math;

enum DanmakuMode { scroll, top, bottom }

enum DanmakuSourceType { none, localXml, danmuApi, cache }

enum DanmakuErrorKind {
  none,
  localNotFound,
  emptyPayload,
  unauthorized,
  rateLimited,
  timeout,
  serverError,
  parseError,
  networkError,
}

class DanmakuComment {
  const DanmakuComment({
    required this.timeSec,
    required this.mode,
    required this.color,
    required this.text,
    this.sourceTag,
    this.userHash,
  });

  final double timeSec;
  final DanmakuMode mode;

  /// 24-bit RGB color (0x000000 - 0xFFFFFF).
  final int color;
  final String text;
  final String? sourceTag;
  final String? userHash;

  bool get isColorful => (color & 0xFFFFFF) != 0xFFFFFF;
}

class DanmakuTrack {
  DanmakuTrack({
    required this.itemId,
    required List<DanmakuComment> comments,
    required this.source,
    this.matchedTitle,
    this.matchedEpisodeId,
    this.sourceLabel,
    DateTime? loadedAt,
    this.errorKind = DanmakuErrorKind.none,
    this.errorMessage,
  }) : comments = List.unmodifiable(comments),
       loadedAt = loadedAt ?? DateTime.now();

  factory DanmakuTrack.empty({
    required String itemId,
    DanmakuSourceType source = DanmakuSourceType.none,
    DanmakuErrorKind errorKind = DanmakuErrorKind.none,
    String? errorMessage,
    String? sourceLabel,
  }) {
    return DanmakuTrack(
      itemId: itemId,
      comments: const [],
      source: source,
      sourceLabel: sourceLabel,
      errorKind: errorKind,
      errorMessage: errorMessage,
    );
  }

  final String itemId;
  final List<DanmakuComment> comments;
  final DanmakuSourceType source;
  final String? matchedTitle;
  final int? matchedEpisodeId;
  final String? sourceLabel;
  final DateTime loadedAt;
  final DanmakuErrorKind errorKind;
  final String? errorMessage;

  bool get hasComments => comments.isNotEmpty;

  /// Binary search returning the smallest index `i` where `comments[i].timeSec >= targetSec`.
  int lowerBoundIndex(double targetSec) {
    var low = 0;
    var high = comments.length;
    while (low < high) {
      final mid = low + ((high - low) >> 1);
      if (comments[mid].timeSec < targetSec) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return math.min(low, comments.length);
  }
}

class DanmakuMatchCandidate {
  const DanmakuMatchCandidate({
    required this.episodeId,
    required this.animeId,
    required this.animeTitle,
    required this.episodeTitle,
    this.sourcePlatform,
    this.shift = 0,
  });

  final int episodeId;
  final int animeId;
  final String animeTitle;
  final String episodeTitle;
  final String? sourcePlatform;
  final int shift;
}

/// Persisted manual `danmu-api` episode mapping keyed by `(serverId, itemId)`.
///
/// Includes title and season/episode metadata so if the server-side `episodeId`
/// mapping expires (HTTP 404), the client can invalidate and cleanly re-match.
class DanmakuManualOverride {
  const DanmakuManualOverride({
    required this.serverId,
    required this.itemId,
    required this.episodeId,
    required this.animeId,
    required this.animeTitle,
    required this.episodeTitle,
    this.sourcePlatform,
    this.seasonNumber,
    this.episodeNumber,
    required this.updatedAtIso,
  });

  final String serverId;
  final String itemId;
  final int episodeId;
  final int animeId;
  final String animeTitle;
  final String episodeTitle;
  final String? sourcePlatform;
  final int? seasonNumber;
  final int? episodeNumber;
  final String updatedAtIso;

  String get storageKey => '${serverId.trim().toLowerCase()}::${itemId.trim()}';

  Map<String, dynamic> toJson() => {
    'serverId': serverId,
    'itemId': itemId,
    'episodeId': episodeId,
    'animeId': animeId,
    'animeTitle': animeTitle,
    'episodeTitle': episodeTitle,
    if (sourcePlatform != null) 'sourcePlatform': sourcePlatform,
    if (seasonNumber != null) 'seasonNumber': seasonNumber,
    if (episodeNumber != null) 'episodeNumber': episodeNumber,
    'updatedAtIso': updatedAtIso,
  };

  factory DanmakuManualOverride.fromJson(Map<String, dynamic> json) {
    return DanmakuManualOverride(
      serverId: (json['serverId'] as String? ?? '').trim(),
      itemId: (json['itemId'] as String? ?? '').trim(),
      episodeId: (json['episodeId'] as num?)?.toInt() ?? 0,
      animeId: (json['animeId'] as num?)?.toInt() ?? 0,
      animeTitle: (json['animeTitle'] as String? ?? '').trim(),
      episodeTitle: (json['episodeTitle'] as String? ?? '').trim(),
      sourcePlatform: (json['sourcePlatform'] as String?)?.trim(),
      seasonNumber: (json['seasonNumber'] as num?)?.toInt(),
      episodeNumber: (json['episodeNumber'] as num?)?.toInt(),
      updatedAtIso: (json['updatedAtIso'] as String? ?? '').trim(),
    );
  }
}
