import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'package:fladder/danmaku/models/danmaku_comment.dart';
import 'package:fladder/danmaku/parsers/bilibili_xml_parser.dart';

/// Parses `logvar/danmu-api` (dandanplay-compatible v2 API) JSON/XML payloads.
class DanmuApiParser {
  DanmuApiParser._();

  /// Parses `POST /{token}/api/v2/match` response checking `success`, `isMatched`, and `matches[]`.
  static List<DanmakuMatchCandidate> parseMatchResponse(String body) {
    if (body.trim().isEmpty) return const [];
    final dynamic decoded;
    try {
      decoded = jsonDecode(body);
    } catch (e) {
      throw DanmakuParseException('Invalid danmu-api match JSON: $e');
    }
    if (decoded is! Map<String, dynamic>) {
      throw const DanmakuParseException(
        'danmu-api match payload is not a JSON object.',
      );
    }

    final success = decoded['success'] as bool? ?? true;
    final isMatched = decoded['isMatched'] as bool? ?? false;
    if (!success || !isMatched) return const [];

    final rawMatches = decoded['matches'] as List<dynamic>? ?? const [];
    final results = <DanmakuMatchCandidate>[];
    for (final entry in rawMatches.whereType<Map<String, dynamic>>()) {
      final epId = (entry['episodeId'] as num?)?.toInt();
      if (epId == null || epId <= 0) continue;
      final animeId = (entry['animeId'] as num?)?.toInt() ?? 0;
      final animeTitle = (entry['animeTitle'] as String? ?? '').trim();
      final epTitle = (entry['episodeTitle'] as String? ?? '').trim();
      final shift = (entry['shift'] as num?)?.toInt() ?? 0;
      results.add(
        DanmakuMatchCandidate(
          episodeId: epId,
          animeId: animeId,
          animeTitle: animeTitle,
          episodeTitle: epTitle,
          sourcePlatform: _extractPlatformTag(epTitle, animeTitle),
          shift: shift,
        ),
      );
    }
    return results;
  }

  /// Parses `GET /{token}/api/v2/search/episodes?anime=...` into selectable episode candidates.
  static List<DanmakuMatchCandidate> parseSearchEpisodesResponse(String body) {
    if (body.trim().isEmpty) return const [];
    final dynamic decoded;
    try {
      decoded = jsonDecode(body);
    } catch (e) {
      throw DanmakuParseException('Invalid danmu-api search JSON: $e');
    }
    if (decoded is! Map<String, dynamic>) {
      throw const DanmakuParseException(
        'danmu-api search payload is not a JSON object.',
      );
    }

    final success = decoded['success'] as bool? ?? true;
    if (!success) return const [];

    final animes = decoded['animes'] as List<dynamic>? ?? const [];
    final candidates = <DanmakuMatchCandidate>[];
    for (final anime in animes.whereType<Map<String, dynamic>>()) {
      final animeId = (anime['animeId'] as num?)?.toInt() ?? 0;
      final animeTitle = (anime['animeTitle'] as String? ?? '').trim();
      final episodes = anime['episodes'] as List<dynamic>? ?? const [];
      for (final ep in episodes.whereType<Map<String, dynamic>>()) {
        final epId = (ep['episodeId'] as num?)?.toInt();
        if (epId == null || epId <= 0) continue;
        final epTitle = (ep['episodeTitle'] as String? ?? '').trim();
        candidates.add(
          DanmakuMatchCandidate(
            episodeId: epId,
            animeId: animeId,
            animeTitle: animeTitle,
            episodeTitle: epTitle,
            sourcePlatform: _extractPlatformTag(epTitle, animeTitle),
          ),
        );
      }
    }
    return candidates;
  }

  /// Parses `GET /{token}/api/v2/comment/{episodeId}?format=json` (or XML fallback) on an isolate.
  static Future<List<DanmakuComment>> parseCommentsInIsolate(
    String body, {
    int maxBytes = BilibiliXmlParser.defaultMaxBytes,
    int maxComments = BilibiliXmlParser.defaultMaxComments,
    int maxTextLength = BilibiliXmlParser.defaultMaxTextLength,
  }) {
    return compute(
      _parseCommentsIsolateEntry,
      _CommentParseArgs(
        body: body,
        maxBytes: maxBytes,
        maxComments: maxComments,
        maxTextLength: maxTextLength,
      ),
    );
  }

  static List<DanmakuComment> parseComments(
    String body, {
    int maxBytes = BilibiliXmlParser.defaultMaxBytes,
    int maxComments = BilibiliXmlParser.defaultMaxComments,
    int maxTextLength = BilibiliXmlParser.defaultMaxTextLength,
  }) {
    final trimmed = body.trimLeft();
    if (trimmed.isEmpty) return const [];

    final byteLength = utf8.encode(body).length;
    if (byteLength > maxBytes) {
      throw DanmakuParseException(
        'danmu-api payload exceeds maximum allowed size ($byteLength > $maxBytes bytes).',
      );
    }

    if (trimmed.startsWith('<')) {
      return BilibiliXmlParser.parse(
        body,
        maxBytes: maxBytes,
        maxComments: maxComments,
        maxTextLength: maxTextLength,
      );
    }

    final dynamic decoded;
    try {
      decoded = jsonDecode(body);
    } catch (e) {
      throw DanmakuParseException('Invalid danmu-api comment JSON: $e');
    }
    if (decoded is! Map<String, dynamic>) {
      throw const DanmakuParseException(
        'danmu-api comment payload is not a JSON object.',
      );
    }

    final rawList = decoded['comments'] as List<dynamic>? ?? const [];
    final parsed = <DanmakuComment>[];

    for (final entry in rawList.whereType<Map<String, dynamic>>()) {
      final pStr = (entry['p'] as String? ?? '').trim();
      var text = (entry['m'] as String? ?? '')
          .replaceAll(RegExp(r'[\r\n]+'), ' ')
          .trim();
      if (pStr.isEmpty || text.isEmpty) continue;
      if (text.length > maxTextLength) {
        text = '${text.substring(0, maxTextLength)}…';
      }

      // Format verified live on logvar/danmu-api: "0.00,1,16777215,[qq]"
      final parts = pStr.split(',');
      if (parts.length < 3) continue;

      final timeSec = double.tryParse(parts[0].trim());
      final modeCode = int.tryParse(parts[1].trim());
      final colorInt = int.tryParse(parts[2].trim()) ?? 0xFFFFFF;
      if (timeSec == null ||
          !timeSec.isFinite ||
          timeSec < 0 ||
          modeCode == null) {
        continue;
      }

      final mode = BilibiliXmlParser.mapBilibiliMode(modeCode);
      if (mode == null) continue;

      final tag = parts.length >= 4 ? parts[3].trim() : null;
      parsed.add(
        DanmakuComment(
          timeSec: timeSec,
          mode: mode,
          color: colorInt & 0xFFFFFF,
          text: text,
          sourceTag: (tag == null || tag.isEmpty) ? 'danmu-api' : tag,
        ),
      );
    }

    parsed.sort((a, b) => a.timeSec.compareTo(b.timeSec));
    return BilibiliXmlParser.downsampleIfNeeded(parsed, maxComments);
  }

  static String? _extractPlatformTag(String episodeTitle, String animeTitle) {
    final bracket = RegExp(r'【([^】]+)】').firstMatch(episodeTitle);
    if (bracket != null) return bracket.group(1);
    final from = RegExp(
      r'from\s+([^\s]+)$',
      caseSensitive: false,
    ).firstMatch(animeTitle);
    if (from != null) return from.group(1);
    return null;
  }
}

class _CommentParseArgs {
  const _CommentParseArgs({
    required this.body,
    required this.maxBytes,
    required this.maxComments,
    required this.maxTextLength,
  });

  final String body;
  final int maxBytes;
  final int maxComments;
  final int maxTextLength;
}

List<DanmakuComment> _parseCommentsIsolateEntry(_CommentParseArgs args) {
  return DanmuApiParser.parseComments(
    args.body,
    maxBytes: args.maxBytes,
    maxComments: args.maxComments,
    maxTextLength: args.maxTextLength,
  );
}
