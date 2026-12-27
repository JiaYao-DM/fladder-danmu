import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:xml/xml.dart';

import 'package:fladder/danmaku/models/danmaku_comment.dart';

class DanmakuParseException implements Exception {
  const DanmakuParseException(this.message);

  final String message;

  @override
  String toString() => 'DanmakuParseException: $message';
}

/// Parses Bilibili / `Jellyfin.Plugin.Danmu` standard `<d p="...">text</d>` XML
/// using `xml: ^7.0.1` with size, malformed-node, text-length, and count guards.
class BilibiliXmlParser {
  BilibiliXmlParser._();

  static const int defaultMaxBytes = 16 * 1024 * 1024; // 16 MB
  static const int defaultMaxComments = 80000;
  static const int defaultMaxTextLength = 160;

  static final RegExp _illegalXmlControlChars = RegExp(
    r'[\x00-\x08\x0B\x0C\x0E-\x1F]',
  );

  /// Parses [xmlContent] on a background Dart isolate to avoid UI/video jank.
  static Future<List<DanmakuComment>> parseInIsolate(
    String xmlContent, {
    int maxBytes = defaultMaxBytes,
    int maxComments = defaultMaxComments,
    int maxTextLength = defaultMaxTextLength,
  }) {
    return compute(
      _parseIsolateEntry,
      _XmlParseArgs(
        content: xmlContent,
        maxBytes: maxBytes,
        maxComments: maxComments,
        maxTextLength: maxTextLength,
      ),
    );
  }

  static List<DanmakuComment> parse(
    String xmlContent, {
    int maxBytes = defaultMaxBytes,
    int maxComments = defaultMaxComments,
    int maxTextLength = defaultMaxTextLength,
  }) {
    if (xmlContent.trim().isEmpty) return const [];

    final byteLength = utf8.encode(xmlContent).length;
    if (byteLength > maxBytes) {
      throw DanmakuParseException(
        'Danmaku XML exceeds maximum allowed size ($byteLength > $maxBytes bytes).',
      );
    }

    final sanitized = xmlContent.replaceAll(_illegalXmlControlChars, '');
    final XmlDocument document;
    try {
      document = XmlDocument.parse(sanitized);
    } on XmlException catch (e) {
      throw DanmakuParseException('Invalid danmaku XML: ${e.message}');
    }

    final parsed = <DanmakuComment>[];
    for (final element in document.findAllElements('d')) {
      final rawP = element.getAttribute('p');
      if (rawP == null || rawP.isEmpty) continue;

      final parts = rawP.split(',');
      if (parts.length < 4) continue;

      final timeSec = double.tryParse(parts[0].trim());
      final modeCode = int.tryParse(parts[1].trim());
      if (timeSec == null ||
          !timeSec.isFinite ||
          timeSec < 0 ||
          modeCode == null) {
        continue;
      }

      final mode = mapBilibiliMode(modeCode);
      if (mode == null) continue;

      // Standard Bilibili XML: time,mode,size,color,ts,pool,uid,dmid,weight
      // Some compact feeds use 4 fields: time,mode,color,sourceTag
      int colorInt;
      String? userHash;
      String? sourceTag;
      if (parts.length >= 7) {
        colorInt = int.tryParse(parts[3].trim()) ?? 0xFFFFFF;
        final uid = parts[6].trim();
        userHash = uid.isEmpty ? null : uid;
      } else {
        colorInt =
            int.tryParse(parts[3].trim()) ??
            int.tryParse(parts[2].trim()) ??
            0xFFFFFF;
        if (parts.length == 4 && parts[3].trim().startsWith('[')) {
          colorInt = int.tryParse(parts[2].trim()) ?? 0xFFFFFF;
          sourceTag = parts[3].trim();
        }
      }

      var text = element.innerText.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
      if (text.isEmpty) continue;
      if (text.length > maxTextLength) {
        text = '${text.substring(0, maxTextLength)}…';
      }

      parsed.add(
        DanmakuComment(
          timeSec: timeSec,
          mode: mode,
          color: colorInt & 0xFFFFFF,
          text: text,
          sourceTag: sourceTag ?? 'local',
          userHash: userHash,
        ),
      );
    }

    parsed.sort((a, b) => a.timeSec.compareTo(b.timeSec));
    return downsampleIfNeeded(parsed, maxComments);
  }

  static DanmakuMode? mapBilibiliMode(int modeCode) {
    return switch (modeCode) {
      1 || 2 || 3 || 6 => DanmakuMode.scroll,
      5 => DanmakuMode.top,
      4 => DanmakuMode.bottom,
      _ => null,
    };
  }

  static List<DanmakuComment> downsampleIfNeeded(
    List<DanmakuComment> sorted,
    int maxComments,
  ) {
    if (sorted.length <= maxComments || maxComments <= 0) return sorted;
    final step = sorted.length / maxComments;
    final result = <DanmakuComment>[];
    for (var i = 0; i < maxComments; i++) {
      result.add(sorted[(i * step).floor()]);
    }
    return result;
  }
}

class _XmlParseArgs {
  const _XmlParseArgs({
    required this.content,
    required this.maxBytes,
    required this.maxComments,
    required this.maxTextLength,
  });

  final String content;
  final int maxBytes;
  final int maxComments;
  final int maxTextLength;
}

List<DanmakuComment> _parseIsolateEntry(_XmlParseArgs args) {
  return BilibiliXmlParser.parse(
    args.content,
    maxBytes: args.maxBytes,
    maxComments: args.maxComments,
    maxTextLength: args.maxTextLength,
  );
}
