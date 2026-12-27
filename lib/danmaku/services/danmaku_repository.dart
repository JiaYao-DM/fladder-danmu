import 'dart:async';
import 'dart:convert';
import 'dart:developer';

import 'package:http/http.dart' as http;

import 'package:fladder/danmaku/models/danmaku_comment.dart';
import 'package:fladder/danmaku/parsers/bilibili_xml_parser.dart';
import 'package:fladder/danmaku/parsers/danmu_api_parser.dart';
import 'package:fladder/network_routes/utils/log_redactor.dart';

class DanmakuCancellationToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = [];

  bool get isCancelled => _cancelled;

  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
    } else {
      _listeners.add(listener);
    }
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final listener in List<void Function()>.from(_listeners)) {
      listener();
    }
    _listeners.clear();
  }
}

class DanmakuLookupRequest {
  const DanmakuLookupRequest({
    required this.serverId,
    required this.itemId,
    required this.fileNameForMatch,
    required this.jellyfinBaseUrl,
    required this.jellyfinHeaders,
    this.danmuApiBaseUrl,
    this.danmuApiToken,
    this.manualOverride,
    this.localTimeout = const Duration(seconds: 4),
    this.danmuApiTimeout = const Duration(seconds: 15),
    this.useIsolateParsing = true,
  });

  final String serverId;
  final String itemId;
  final String fileNameForMatch;
  final String jellyfinBaseUrl;
  final Map<String, String> jellyfinHeaders;
  final String? danmuApiBaseUrl;
  final String? danmuApiToken;
  final DanmakuManualOverride? manualOverride;
  final Duration localTimeout;
  final Duration danmuApiTimeout;
  final bool useIsolateParsing;
}

typedef StaleOverrideCallback =
    Future<void> Function(DanmakuManualOverride staleOverride);

/// Dual-source asynchronous danmaku repository:
/// 1. In-memory TTL LRU cache
/// 2. Jellyfin local plugin XML (`GET {jellyfin}/api/danmu/{itemId}/raw`)
/// 3. Self-hosted `danmu-api` fallback (`POST /{token}/api/v2/match` + `GET /{token}/api/v2/comment/{epId}`)
///
/// Strictly non-blocking for video startup, cancellation-aware, and redacted in logs.
class DanmakuRepository {
  DanmakuRepository({
    http.Client Function()? clientFactory,
    this.cacheTtl = const Duration(minutes: 30),
    this.maxCacheEntries = 20,
    DateTime Function()? clock,
  }) : _clientFactory = clientFactory ?? http.Client.new,
       _clock = clock ?? DateTime.now;

  final http.Client Function() _clientFactory;
  final Duration cacheTtl;
  final int maxCacheEntries;
  final DateTime Function() _clock;

  final Map<String, _CacheEntry> _cache = {};

  void clearCache() => _cache.clear();

  /// Builds a clean `danmu-api` endpoint URI, cleanly inserting `/{token}` when configured.
  static Uri? buildDanmuApiUri(
    String baseUrl,
    List<String> apiSegments, {
    String? token,
    Map<String, String>? queryParameters,
  }) {
    final trimmed = baseUrl.trim();
    if (trimmed.isEmpty) return null;
    final base = Uri.tryParse(trimmed);
    if (base == null || !base.hasScheme || base.host.isEmpty) return null;

    final baseSegs = base.pathSegments.where((s) => s.isNotEmpty).toList();
    final cleanToken = token?.trim();
    final mergedSegs = <String>[
      ...baseSegs,
      if (cleanToken != null && cleanToken.isNotEmpty) cleanToken,
      ...apiSegments.where((s) => s.isNotEmpty),
    ];

    return Uri(
      scheme: base.scheme,
      userInfo: base.userInfo,
      host: base.host,
      port: base.hasPort ? base.port : null,
      pathSegments: mergedSegs,
      queryParameters: (queryParameters != null && queryParameters.isNotEmpty)
          ? queryParameters
          : null,
    );
  }

  /// Builds `{jellyfinBaseUrl}/api/danmu/{itemId}/raw`.
  static Uri? buildLocalJellyfinDanmuUri(
    String jellyfinBaseUrl,
    String itemId,
  ) {
    final trimmed = jellyfinBaseUrl.trim();
    if (trimmed.isEmpty || itemId.trim().isEmpty) return null;
    final base = Uri.tryParse(trimmed);
    if (base == null || !base.hasScheme || base.host.isEmpty) return null;
    final baseSegs = base.pathSegments.where((s) => s.isNotEmpty).toList();
    return Uri(
      scheme: base.scheme,
      userInfo: base.userInfo,
      host: base.host,
      port: base.hasPort ? base.port : null,
      pathSegments: [...baseSegs, 'api', 'danmu', itemId.trim(), 'raw'],
    );
  }

  Future<DanmakuTrack> loadTrack(
    DanmakuLookupRequest request, {
    DanmakuCancellationToken? cancelToken,
    StaleOverrideCallback? onStaleOverride,
  }) async {
    final cacheKey = _cacheKeyFor(request);
    final cached = _readCache(cacheKey);
    if (cached != null) {
      return DanmakuTrack(
        itemId: cached.itemId,
        comments: cached.comments,
        source: DanmakuSourceType.cache,
        matchedTitle: cached.matchedTitle,
        matchedEpisodeId: cached.matchedEpisodeId,
        loadedAt: cached.loadedAt,
      );
    }

    if (cancelToken?.isCancelled == true) {
      return DanmakuTrack.empty(itemId: request.itemId);
    }

    final client = _clientFactory();
    cancelToken?.addListener(client.close);

    try {
      // If user explicitly pinned a manual danmu-api episode override, try that first.
      final override = request.manualOverride;
      if (override != null && override.episodeId > 0 && _hasDanmuApi(request)) {
        final overrideRes = await _fetchDanmuApiComments(
          client: client,
          request: request,
          episodeId: override.episodeId,
          matchedTitle: '${override.animeTitle} ${override.episodeTitle}'
              .trim(),
          cancelToken: cancelToken,
        );
        if (overrideRes.hasComments) {
          _writeCache(cacheKey, overrideRes);
          return overrideRes;
        }
        if (overrideRes.errorKind == DanmakuErrorKind.localNotFound &&
            onStaleOverride != null) {
          await onStaleOverride(override);
        } else if (overrideRes.errorKind != DanmakuErrorKind.localNotFound) {
          return overrideRes;
        }
      }

      if (cancelToken?.isCancelled == true) {
        return DanmakuTrack.empty(itemId: request.itemId);
      }

      // Source 1: Jellyfin local Danmu plugin XML.
      final localTrack = await _fetchLocalJellyfinXml(
        client: client,
        request: request,
        cancelToken: cancelToken,
      );
      if (localTrack.hasComments) {
        _writeCache(cacheKey, localTrack);
        return localTrack;
      }

      if (cancelToken?.isCancelled == true) {
        return DanmakuTrack.empty(itemId: request.itemId);
      }

      // Source 2: Self-hosted danmu-api fallback when local XML is missing or empty.
      if (_hasDanmuApi(request) && request.fileNameForMatch.trim().isNotEmpty) {
        final fallbackTrack = await _fetchFromDanmuApiMatch(
          client: client,
          request: request,
          cancelToken: cancelToken,
        );
        if (fallbackTrack.hasComments) {
          _writeCache(cacheKey, fallbackTrack);
          return fallbackTrack;
        }
        return fallbackTrack;
      }

      return localTrack;
    } finally {
      client.close();
    }
  }

  /// Manual episode search (`GET /{token}/api/v2/search/episodes?anime=...`) for the drawer UI.
  Future<List<DanmakuMatchCandidate>> searchEpisodes({
    required String danmuApiBaseUrl,
    String? danmuApiToken,
    required String animeKeyword,
    Duration timeout = const Duration(seconds: 15),
    DanmakuCancellationToken? cancelToken,
  }) async {
    final trimmedQuery = animeKeyword.trim();
    if (trimmedQuery.isEmpty) return const [];
    final uri = buildDanmuApiUri(
      danmuApiBaseUrl,
      const ['api', 'v2', 'search', 'episodes'],
      token: danmuApiToken,
      queryParameters: {'anime': trimmedQuery},
    );
    if (uri == null) return const [];

    final client = _clientFactory();
    cancelToken?.addListener(client.close);
    try {
      final response = await client.get(uri).timeout(timeout);
      if (cancelToken?.isCancelled == true) return const [];
      if (response.statusCode == 200) {
        return DanmuApiParser.parseSearchEpisodesResponse(
          utf8.decode(response.bodyBytes),
        );
      }
      log(
        'danmu-api search failed (${response.statusCode}) at ${LogRedactor.redactUrl(uri.toString())}',
      );
      return const [];
    } catch (e) {
      log('danmu-api search error: ${LogRedactor.redactText(e.toString())}');
      return const [];
    } finally {
      client.close();
    }
  }

  Future<DanmakuTrack> _fetchLocalJellyfinXml({
    required http.Client client,
    required DanmakuLookupRequest request,
    DanmakuCancellationToken? cancelToken,
  }) async {
    final uri = buildLocalJellyfinDanmuUri(
      request.jellyfinBaseUrl,
      request.itemId,
    );
    if (uri == null) {
      return DanmakuTrack.empty(
        itemId: request.itemId,
        errorKind: DanmakuErrorKind.localNotFound,
        errorMessage: '无效的 Jellyfin 地址',
      );
    }

    try {
      final response = await client
          .get(uri, headers: request.jellyfinHeaders)
          .timeout(request.localTimeout);
      if (cancelToken?.isCancelled == true) {
        return DanmakuTrack.empty(itemId: request.itemId);
      }

      if (response.statusCode == 404) {
        return DanmakuTrack.empty(
          itemId: request.itemId,
          errorKind: DanmakuErrorKind.localNotFound,
          errorMessage: '本地无 XML 弹幕',
        );
      }
      if (response.statusCode == 401 || response.statusCode == 403) {
        return DanmakuTrack.empty(
          itemId: request.itemId,
          errorKind: DanmakuErrorKind.unauthorized,
          errorMessage: 'Jellyfin 弹幕接口鉴权失败 (${response.statusCode})',
        );
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return DanmakuTrack.empty(
          itemId: request.itemId,
          errorKind: DanmakuErrorKind.serverError,
          errorMessage: 'Jellyfin 弹幕接口异常 (${response.statusCode})',
        );
      }

      final body = utf8.decode(response.bodyBytes, allowMalformed: true);
      if (body.trim().isEmpty) {
        return DanmakuTrack.empty(
          itemId: request.itemId,
          errorKind: DanmakuErrorKind.emptyPayload,
          errorMessage: '本地 XML 为空',
        );
      }

      final comments = request.useIsolateParsing
          ? await BilibiliXmlParser.parseInIsolate(body)
          : BilibiliXmlParser.parse(body);

      if (comments.isEmpty) {
        return DanmakuTrack.empty(
          itemId: request.itemId,
          errorKind: DanmakuErrorKind.emptyPayload,
          errorMessage: '本地 XML 不含有效弹幕',
        );
      }

      return DanmakuTrack(
        itemId: request.itemId,
        comments: comments,
        source: DanmakuSourceType.localXml,
        matchedTitle: '本地弹幕',
      );
    } on TimeoutException {
      return DanmakuTrack.empty(
        itemId: request.itemId,
        errorKind: DanmakuErrorKind.timeout,
        errorMessage: '本地 XML 请求超时',
      );
    } on DanmakuParseException catch (e) {
      return DanmakuTrack.empty(
        itemId: request.itemId,
        errorKind: DanmakuErrorKind.parseError,
        errorMessage: e.message,
      );
    } catch (e) {
      if (cancelToken?.isCancelled == true) {
        return DanmakuTrack.empty(itemId: request.itemId);
      }
      log('Local danmaku fetch error: ${LogRedactor.redactText(e.toString())}');
      return DanmakuTrack.empty(
        itemId: request.itemId,
        errorKind: DanmakuErrorKind.networkError,
        errorMessage: '本地弹幕请求失败',
      );
    }
  }

  Future<DanmakuTrack> _fetchFromDanmuApiMatch({
    required http.Client client,
    required DanmakuLookupRequest request,
    DanmakuCancellationToken? cancelToken,
  }) async {
    final matchUri = buildDanmuApiUri(request.danmuApiBaseUrl!, const [
      'api',
      'v2',
      'match',
    ], token: request.danmuApiToken);
    if (matchUri == null) {
      return DanmakuTrack.empty(
        itemId: request.itemId,
        errorKind: DanmakuErrorKind.networkError,
        errorMessage: 'danmu-api 地址无效',
      );
    }

    try {
      final response = await client
          .post(
            matchUri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'fileName': request.fileNameForMatch.trim()}),
          )
          .timeout(request.danmuApiTimeout);

      if (cancelToken?.isCancelled == true) {
        return DanmakuTrack.empty(itemId: request.itemId);
      }

      final statusError = _classifyHttpError(
        response.statusCode,
        'danmu-api match',
      );
      if (statusError != null) {
        return DanmakuTrack.empty(
          itemId: request.itemId,
          errorKind: statusError.$1,
          errorMessage: statusError.$2,
        );
      }

      final matches = DanmuApiParser.parseMatchResponse(
        utf8.decode(response.bodyBytes, allowMalformed: true),
      );
      if (matches.isEmpty) {
        return DanmakuTrack.empty(
          itemId: request.itemId,
          errorKind: DanmakuErrorKind.localNotFound,
          errorMessage: 'danmu-api 未自动匹配到剧集，可手动换源',
        );
      }

      final top = matches.first;
      return await _fetchDanmuApiComments(
        client: client,
        request: request,
        episodeId: top.episodeId,
        matchedTitle: '${top.animeTitle} ${top.episodeTitle}'.trim(),
        cancelToken: cancelToken,
      );
    } on TimeoutException {
      return DanmakuTrack.empty(
        itemId: request.itemId,
        errorKind: DanmakuErrorKind.timeout,
        errorMessage: 'danmu-api 匹配超时',
      );
    } on DanmakuParseException catch (e) {
      return DanmakuTrack.empty(
        itemId: request.itemId,
        errorKind: DanmakuErrorKind.parseError,
        errorMessage: e.message,
      );
    } catch (e) {
      if (cancelToken?.isCancelled == true) {
        return DanmakuTrack.empty(itemId: request.itemId);
      }
      log(
        'danmu-api match error at ${LogRedactor.redactUrl(matchUri.toString())}: ${LogRedactor.redactText(e.toString())}',
      );
      return DanmakuTrack.empty(
        itemId: request.itemId,
        errorKind: DanmakuErrorKind.networkError,
        errorMessage: 'danmu-api 连接失败',
      );
    }
  }

  Future<DanmakuTrack> _fetchDanmuApiComments({
    required http.Client client,
    required DanmakuLookupRequest request,
    required int episodeId,
    required String matchedTitle,
    DanmakuCancellationToken? cancelToken,
  }) async {
    final commentUri = buildDanmuApiUri(
      request.danmuApiBaseUrl!,
      ['api', 'v2', 'comment', episodeId.toString()],
      token: request.danmuApiToken,
      queryParameters: const {'format': 'json'},
    );
    if (commentUri == null) {
      return DanmakuTrack.empty(
        itemId: request.itemId,
        errorKind: DanmakuErrorKind.networkError,
        errorMessage: 'danmu-api 弹幕地址无效',
      );
    }

    try {
      final response = await client
          .get(commentUri)
          .timeout(request.danmuApiTimeout);
      if (cancelToken?.isCancelled == true) {
        return DanmakuTrack.empty(itemId: request.itemId);
      }

      final statusError = _classifyHttpError(
        response.statusCode,
        'danmu-api comment',
      );
      if (statusError != null) {
        return DanmakuTrack.empty(
          itemId: request.itemId,
          errorKind: statusError.$1,
          errorMessage: statusError.$2,
        );
      }

      final body = utf8.decode(response.bodyBytes, allowMalformed: true);
      final comments = request.useIsolateParsing
          ? await DanmuApiParser.parseCommentsInIsolate(body)
          : DanmuApiParser.parseComments(body);

      if (comments.isEmpty) {
        return DanmakuTrack.empty(
          itemId: request.itemId,
          errorKind: DanmakuErrorKind.emptyPayload,
          errorMessage: '该来源暂无弹幕',
        );
      }

      return DanmakuTrack(
        itemId: request.itemId,
        comments: comments,
        source: DanmakuSourceType.danmuApi,
        matchedTitle: matchedTitle,
        matchedEpisodeId: episodeId,
      );
    } on TimeoutException {
      return DanmakuTrack.empty(
        itemId: request.itemId,
        errorKind: DanmakuErrorKind.timeout,
        errorMessage: 'danmu-api 拉取弹幕超时',
      );
    } on DanmakuParseException catch (e) {
      return DanmakuTrack.empty(
        itemId: request.itemId,
        errorKind: DanmakuErrorKind.parseError,
        errorMessage: e.message,
      );
    } catch (e) {
      if (cancelToken?.isCancelled == true) {
        return DanmakuTrack.empty(itemId: request.itemId);
      }
      log(
        'danmu-api comment error at ${LogRedactor.redactUrl(commentUri.toString())}: ${LogRedactor.redactText(e.toString())}',
      );
      return DanmakuTrack.empty(
        itemId: request.itemId,
        errorKind: DanmakuErrorKind.networkError,
        errorMessage: 'danmu-api 弹幕拉取失败',
      );
    }
  }

  (DanmakuErrorKind, String)? _classifyHttpError(int statusCode, String label) {
    if (statusCode >= 200 && statusCode < 300) return null;
    if (statusCode == 404) {
      return (DanmakuErrorKind.localNotFound, '$label 404 未找到资源');
    }
    if (statusCode == 401 || statusCode == 403) {
      return (DanmakuErrorKind.unauthorized, '$label Token 鉴权失败 ($statusCode)');
    }
    if (statusCode == 429) {
      return (DanmakuErrorKind.rateLimited, '$label 触发限流 (429)，请稍后再试');
    }
    return (DanmakuErrorKind.serverError, '$label 服务端异常 ($statusCode)');
  }

  bool _hasDanmuApi(DanmakuLookupRequest request) =>
      request.danmuApiBaseUrl != null &&
      request.danmuApiBaseUrl!.trim().isNotEmpty;

  String _cacheKeyFor(DanmakuLookupRequest request) {
    final overrideId = request.manualOverride?.episodeId ?? 0;
    return '${request.serverId}::${request.itemId}::ep=$overrideId';
  }

  DanmakuTrack? _readCache(String key) {
    final entry = _cache[key];
    if (entry == null) return null;
    if (_clock().difference(entry.cachedAt) > cacheTtl) {
      _cache.remove(key);
      return null;
    }
    // Refresh LRU position.
    _cache.remove(key);
    _cache[key] = entry;
    return entry.track;
  }

  void _writeCache(String key, DanmakuTrack track) {
    _cache.remove(key);
    _cache[key] = _CacheEntry(track: track, cachedAt: _clock());
    while (_cache.length > maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
  }
}

class _CacheEntry {
  const _CacheEntry({required this.track, required this.cachedAt});

  final DanmakuTrack track;
  final DateTime cachedAt;
}
