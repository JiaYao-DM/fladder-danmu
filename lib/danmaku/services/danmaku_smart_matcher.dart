import 'dart:math' as math;

import 'package:fladder/danmaku/models/danmaku_comment.dart';

/// Structured media identity extracted from Jellyfin items for multi-stage danmaku matching.
class DanmakuMediaQuery {
  const DanmakuMediaQuery({
    required this.title,
    this.originalTitle,
    this.seriesName,
    this.season,
    this.episode,
    this.yearAired,
    required this.isMovie,
  });

  final String title;
  final String? originalTitle;
  final String? seriesName;
  final int? season;
  final int? episode;
  final int? yearAired;
  final bool isMovie;

  String get primaryTitle =>
      (!isMovie && seriesName != null && seriesName!.trim().isNotEmpty)
      ? seriesName!.trim()
      : title.trim();
}

class ScoredDanmakuCandidate {
  const ScoredDanmakuCandidate({required this.candidate, required this.score});

  final DanmakuMatchCandidate candidate;
  final double score;
}

/// Multi-stage smart matcher for `danmu-api` (handles domestic shows, anime,
/// overseas movies, remastered re-release year mismatches, and platform ranking).
class DanmakuSmartMatcher {
  DanmakuSmartMatcher._();

  /// Minimum score required to auto-select a candidate from `/api/v2/search/episodes`.
  static const double minAutoSelectScore = 38.0;

  static final RegExp _editionSuffixPattern = RegExp(
    r'[\s（(\[【]*(?:加长版|导演剪辑版|导剪版|重映版|未删减版|蓝光版|国语版|粤语版|中字|4k|2160p|1080p|hdr10?\+?|dv|remux|bluray|web-?dl|extended(?:\s+edition)?|director.?s\s+cut|imax)[\s）)\]】]*',
    caseSensitive: false,
  );

  static final RegExp _nonFeatureKeywords = RegExp(
    r'(?:预告|花絮|特辑|彩蛋|幕后|20周年|周年纪念|回到霍格沃茨|纪录片|访谈|专访|番外|混剪|解说|速看|片花|剪辑|试看|抢先|先导|纯享|reaction|vlog|ost|mv|making\s+of|behind\s+the\s+scenes|trailer)',
    caseSensitive: false,
  );

  static final RegExp _platformPrefixPattern = RegExp(
    r'^\s*(?:【[^】]+】|\[[^\]]+\])\s*',
  );

  static final RegExp _sourceSuffixPattern = RegExp(
    r'\s*(?:【(?:电影|电视剧|动漫|综艺|纪录片)】|from\s+[^\s]+)\s*',
    caseSensitive: false,
  );

  static final RegExp _yearBracketPattern = RegExp(
    r'[（(]\s*((?:19|20)\d{2})\s*[）)]',
  );

  static final RegExp _punctuationPattern = RegExp(
    r'''[\s·•・:：\-—_~～,，.。!?！？'"“”‘’()（）\[\]【】《》/\\|&]+''',
  );

  /// Cleans edition/quality noise from a raw title while preserving readable words.
  static String cleanDisplayTitle(String raw) {
    var cleaned = raw.trim();
    cleaned = cleaned.replaceAll(_editionSuffixPattern, ' ');
    cleaned = cleaned.replaceAll(RegExp(r'\s+'), ' ').trim();
    return cleaned;
  }

  /// Normalizes a title into a compact comparable string ignoring dots and punctuation.
  static String normalizeTitle(String raw) {
    var cleaned = raw.trim();
    cleaned = cleaned.replaceAll(_platformPrefixPattern, '');
    cleaned = cleaned.replaceAll(_sourceSuffixPattern, ' ');
    cleaned = cleaned.replaceAll(_yearBracketPattern, ' ');
    cleaned = cleaned.replaceAll(_editionSuffixPattern, ' ');
    cleaned = cleaned.replaceAll(_punctuationPattern, '');
    return cleaned.toLowerCase();
  }

  /// Builds ordered `fileName` attempts for `POST /api/v2/match`.
  ///
  /// For movies, tries WITH `(year)` first so remakes pick the exact edition, then
  /// retries WITHOUT `(year)` so `danmu-api`'s strict `matchYear` does not reject
  /// re-release/streaming years (e.g. Jellyfin 2001 vs platform 2020 for Harry Potter).
  static List<String> buildMatchFileNameCandidates(DanmakuMediaQuery query) {
    final result = <String>[];
    final seen = <String>{};

    void addCandidate(String value) {
      final trimmed = value.trim();
      if (trimmed.isEmpty) return;
      if (seen.add(trimmed.toLowerCase())) {
        result.add(trimmed);
      }
    }

    if (!query.isMovie && query.season != null && query.episode != null) {
      final base = query.primaryTitle;
      if (base.isNotEmpty) {
        final s = query.season!.toString().padLeft(2, '0');
        final e = query.episode!.toString().padLeft(2, '0');
        addCandidate('$base S${s}E$e.mkv');
        final clean = cleanDisplayTitle(base).replaceAll(RegExp(r'[·•・]'), '');
        if (clean.isNotEmpty) {
          addCandidate('$clean S${s}E$e.mkv');
        }
        final orig = query.originalTitle?.trim();
        if (orig != null && orig.isNotEmpty) {
          addCandidate('$orig S${s}E$e.mkv');
        }
      }
      return result;
    }

    final title = query.primaryTitle;
    if (title.isNotEmpty) {
      if (query.yearAired != null && query.yearAired! > 1900) {
        addCandidate('$title (${query.yearAired}).mkv');
      }
      addCandidate('$title.mkv');
      final noDot = cleanDisplayTitle(title).replaceAll(RegExp(r'[·•・]'), '');
      if (noDot.isNotEmpty) {
        addCandidate('$noDot.mkv');
      }
    }

    final orig = query.originalTitle?.trim();
    if (orig != null && orig.isNotEmpty) {
      final cleanOrig = cleanDisplayTitle(orig);
      if (cleanOrig.isNotEmpty) {
        addCandidate('$cleanOrig.mkv');
      }
    }

    return result;
  }

  /// Builds ordered search keywords for `GET /api/v2/search/episodes?anime=...`
  /// fallback when `POST /api/v2/match` returns no matches.
  static List<String> buildSearchKeywords(DanmakuMediaQuery query) {
    final keywords = <String>[];
    final seen = <String>{};

    void addKeyword(String raw) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return;
      if (seen.add(trimmed.toLowerCase())) {
        keywords.add(trimmed);
      }
    }

    final primary = cleanDisplayTitle(query.primaryTitle);
    if (primary.isNotEmpty) {
      addKeyword(primary);
      final noDot = primary.replaceAll(RegExp(r'[·•・]'), '');
      addKeyword(noDot);
      // For subtitled titles like "指环王：护戒使者" or "哈利·波特与魔法石",
      // also allow colon-prefix if long and no earlier keyword succeeds.
      final colonIdx = primary.indexOf(RegExp(r'[:：]'));
      if (colonIdx >= 2) {
        addKeyword(primary.substring(0, colonIdx).trim());
      }
    }

    final orig = query.originalTitle?.trim();
    if (orig != null && orig.isNotEmpty) {
      addKeyword(cleanDisplayTitle(orig));
    }

    return keywords.take(3).toList();
  }

  /// Ranks search candidates against [query], filtering out low-confidence or
  /// wrong-episode candidates while preferring feature films & top danmaku platforms.
  static List<ScoredDanmakuCandidate> rankCandidates(
    List<DanmakuMatchCandidate> candidates,
    DanmakuMediaQuery query,
  ) {
    if (candidates.isEmpty) return const [];

    final queryTitles = <String>{
      normalizeTitle(query.primaryTitle),
      normalizeTitle(query.title),
      if (query.originalTitle != null && query.originalTitle!.trim().isNotEmpty)
        normalizeTitle(query.originalTitle!),
    }..removeWhere((s) => s.isEmpty);

    if (queryTitles.isEmpty) return const [];

    final queryAllowsSpecial =
        _nonFeatureKeywords.hasMatch(query.title) ||
        (query.seriesName != null &&
            _nonFeatureKeywords.hasMatch(query.seriesName!));

    final bestByEpisodeId = <int, ScoredDanmakuCandidate>{};

    for (final candidate in candidates) {
      final score = _scoreSingle(
        candidate: candidate,
        query: query,
        queryTitles: queryTitles,
        queryAllowsSpecial: queryAllowsSpecial,
      );
      if (score < minAutoSelectScore) continue;

      final existing = bestByEpisodeId[candidate.episodeId];
      if (existing == null || score > existing.score) {
        bestByEpisodeId[candidate.episodeId] = ScoredDanmakuCandidate(
          candidate: candidate,
          score: score,
        );
      }
    }

    final ranked = bestByEpisodeId.values.toList()
      ..sort((a, b) => b.score.compareTo(a.score));
    return ranked;
  }

  static double _scoreSingle({
    required DanmakuMatchCandidate candidate,
    required DanmakuMediaQuery query,
    required Set<String> queryTitles,
    required bool queryAllowsSpecial,
  }) {
    final normAnime = normalizeTitle(candidate.animeTitle);
    final normEp = normalizeTitle(candidate.episodeTitle);
    if (normAnime.isEmpty && normEp.isEmpty) return 0;

    // 1. Title similarity (0..60)
    var bestTitleScore = 0.0;
    for (final q in queryTitles) {
      final sAnime = _titleSimilarityScore(q, normAnime);
      final sEp = query.isMovie ? _titleSimilarityScore(q, normEp) : 0.0;
      bestTitleScore = math.max(bestTitleScore, math.max(sAnime, sEp));
    }
    if (bestTitleScore < 18.0) return 0;

    var total = bestTitleScore;

    // 2. Penalize trailers, behind-the-scenes, 20th-anniversary specials, etc.
    if (!queryAllowsSpecial) {
      if (_nonFeatureKeywords.hasMatch(candidate.animeTitle) ||
          _nonFeatureKeywords.hasMatch(candidate.episodeTitle)) {
        total -= 45.0;
      }
    }

    // 3. Movie vs Series alignment
    if (query.isMovie) {
      if (candidate.animeTitle.contains('电影') ||
          candidate.animeTitle.toLowerCase().contains('movie')) {
        total += 12.0;
      }
      final epNum = extractEpisodeNumber(candidate.episodeTitle);
      if (epNum != null && epNum > 1) {
        total -= 30.0;
      }
      final candidateYear = extractYear(candidate.animeTitle);
      if (query.yearAired != null && candidateYear != null) {
        final diff = (query.yearAired! - candidateYear).abs();
        if (diff == 0) {
          total += 12.0;
        } else if (diff <= 2) {
          total += 6.0;
        }
      }
    } else {
      if (candidate.animeTitle.contains('电影')) {
        total -= 20.0;
      }
      if (query.episode != null && query.episode! > 0) {
        final epNum = extractEpisodeNumber(candidate.episodeTitle);
        if (epNum == null) {
          total -= 15.0;
        } else if (epNum == query.episode) {
          total += 40.0;
        } else {
          // Wrong episode number is a hard disqualifier.
          return 0;
        }
      }
      if (query.season != null && query.season! > 0) {
        final candidateSeason = extractSeasonNumber(candidate.animeTitle);
        if (candidateSeason != null) {
          if (candidateSeason == query.season) {
            total += 14.0;
          } else {
            total -= 32.0;
          }
        }
      }
    }

    // 4. Platform danmaku quality tie-breaker
    total += _platformPriorityBonus(
      candidate.sourcePlatform,
      candidate.animeTitle,
      candidate.episodeTitle,
    );

    return total;
  }

  static double _titleSimilarityScore(String queryNorm, String targetNorm) {
    if (queryNorm.isEmpty || targetNorm.isEmpty) return 0;
    if (queryNorm == targetNorm) return 60.0;
    if (targetNorm.contains(queryNorm)) {
      final ratio = queryNorm.length / targetNorm.length;
      return 38.0 + (ratio * 18.0);
    }
    if (queryNorm.contains(targetNorm) && targetNorm.length >= 3) {
      final ratio = targetNorm.length / queryNorm.length;
      return 30.0 + (ratio * 16.0);
    }
    // Character bigram Dice similarity for partial/CJK variants.
    final qBigrams = _bigrams(queryNorm);
    final tBigrams = _bigrams(targetNorm);
    if (qBigrams.isEmpty || tBigrams.isEmpty) return 0;
    var overlap = 0;
    for (final bg in qBigrams) {
      if (tBigrams.contains(bg)) overlap++;
    }
    final dice = (2.0 * overlap) / (qBigrams.length + tBigrams.length);
    return dice * 48.0;
  }

  static Set<String> _bigrams(String s) {
    if (s.length < 2) return {s};
    final set = <String>{};
    for (var i = 0; i < s.length - 1; i++) {
      set.add(s.substring(i, i + 2));
    }
    return set;
  }

  static int? extractYear(String text) {
    final m = _yearBracketPattern.firstMatch(text);
    if (m != null) return int.tryParse(m.group(1)!);
    return null;
  }

  /// Extracts an episode index from common Chinese/English episode titles.
  static int? extractEpisodeNumber(String episodeTitle) {
    final cleaned = episodeTitle.replaceAll(_platformPrefixPattern, '').trim();
    if (cleaned.isEmpty) return null;

    final patterns = <RegExp>[
      RegExp(r'第\s*(\d{1,4})\s*[集话話期回]'),
      RegExp(r'(?:S\d{1,2})?\s*E(?:P)?\s*0*(\d{1,4})\b', caseSensitive: false),
      RegExp(r'\bEP\s*0*(\d{1,4})\b', caseSensitive: false),
      RegExp(r'^0*(\d{1,4})(?:\s|$|[-._：:])'),
    ];
    for (final p in patterns) {
      final m = p.firstMatch(cleaned);
      if (m != null) {
        final parsed = int.tryParse(m.group(1)!);
        if (parsed != null && parsed > 0) return parsed;
      }
    }
    return null;
  }

  /// Extracts season number from titles like "权力的游戏 第二季" / "S02" / "Season 2".
  static int? extractSeasonNumber(String animeTitle) {
    final numeric = RegExp(
      r'(?:第\s*(\d{1,2})\s*季|Season\s*(\d{1,2})|\bS0?(\d{1,2})\b)',
      caseSensitive: false,
    ).firstMatch(animeTitle);
    if (numeric != null) {
      for (var i = 1; i <= 3; i++) {
        final g = numeric.group(i);
        if (g != null) return int.tryParse(g);
      }
    }
    const cnDigits = <String, int>{
      '一': 1,
      '二': 2,
      '三': 3,
      '四': 4,
      '五': 5,
      '六': 6,
      '七': 7,
      '八': 8,
      '九': 9,
      '十': 10,
    };
    final cnMatch = RegExp(r'第([一二三四五六七八九十])季').firstMatch(animeTitle);
    if (cnMatch != null) {
      return cnDigits[cnMatch.group(1)];
    }
    return null;
  }

  static double _platformPriorityBonus(
    String? sourcePlatform,
    String animeTitle,
    String episodeTitle,
  ) {
    final raw = '${sourcePlatform ?? ''} $animeTitle $episodeTitle'
        .toLowerCase();
    if (raw.contains('bilibili')) return 12.0;
    if (raw.contains('【qq】') || raw.contains('tencent') || raw.contains('腾讯')) {
      return 11.0;
    }
    if (raw.contains('qiyi') || raw.contains('iqiyi') || raw.contains('爱奇艺')) {
      return 10.0;
    }
    if (raw.contains('youku') || raw.contains('优酷')) return 9.0;
    if (raw.contains('imgo') || raw.contains('mango') || raw.contains('芒果')) {
      return 8.5;
    }
    if (raw.contains('aiyifan') ||
        raw.contains('yfsp') ||
        raw.contains('爱壹帆')) {
      return 8.5;
    }
    if (raw.contains('renren') || raw.contains('人人')) return 7.5;
    if (raw.contains('dandan') || raw.contains('bahamut')) return 6.5;
    if (raw.contains('hanjutv')) return 5.5;
    return 2.0;
  }
}
