import 'dart:async';
import 'dart:convert';
import 'dart:developer';

import 'package:http/http.dart' as http;

import 'package:fladder/danmaku/models/danmaku_comment.dart';
import 'package:fladder/danmaku/parsers/bilibili_xml_parser.dart';
import 'package:fladder/danmaku/parsers/danmu_api_parser.dart';
import 'package:fladder/danmaku/services/danmaku_smart_matcher.dart';
import 'package:fladder/danmaku/services/danmu_endpoint_resolver.dart';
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
    this.mediaQuery,
    this.danmuApiBaseUrl,
    this.danmuApiToken,
    this.manualOverride,
    this.enableAutoDiscovery = true,
    this.localTimeout = const Duration(seconds: 4),
    this.danmuApiTimeout = const Duration(seconds: 15),
    this.useIsolateParsing = true,
  });

  final String serverId;
  final String itemId;
  final String fileNameForMatch;
  final String jellyfinBaseUrl;
  final Map<String, String> jellyfinHeaders;
  final DanmakuMediaQuery? mediaQuery;
  final String? danmuApiBaseUrl;
  final String? danmuApiToken;
  final DanmakuManualOverride? manualOverride;
  final bool enableAutoDiscovery;
  final Duration localTimeout;
  final Duration danmuApiTimeout;
  final bool useIsolateParsing;
}

typedef StaleOverrideCallback =
    Future<void> Function(DanmakuManualOverride staleOverride);

/// Dual-source asynchronous danmaku repository:
/// 1. In-memory TTL LRU cache
/// 2. Manual episode override (when user pinned a specific episodeId)
/// 3. Jellyfin local plugin XML (`GET {jellyfin}/api/danmu/{itemId}/raw`)
/// 4. Self-hosted `danmu-api` fallback (manual route -> auto-discovered
///    `{jellyfinOrigin}/danmu-api` -> `{jellyfinHost}:9321`) with multi-stage
///    smart matching (`POST /match` -> year-stripped retry -> `GET /search/episodes` ranking).
///
/// Strictly non-blocking for video startup, cancellation-aware, and redacted in logs.
class DanmakuRepository {
  DanmakuRepository({
    http.Client Function()? clientFactory,
    DanmuEndpointResolver? endpointResolver,
    this.cacheTtl = const Duration(minutes: 30),
    this.maxCacheEntries = 20,
    DateTime Function()? clock,
  }) : _clientFactory = clientFactory ?? http.Client.new,
       endpointResolver =
           endpointResolver ?? DanmuEndpointResolver(clock: clock),
       _clock = clock ?? DateTime.now;

  final http.Client Function() _clientFactory;
  final DanmuEndpointResolver endpointResolver;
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
        sourceLabel: cached.sourceLabel,
        loadedAt: cached.loadedAt,
      );
    }

    if (cancelToken?.isCancelled == true) {
      return DanmakuTrack.empty(itemId: request.itemId);
    }

    final candidates = endpointResolver.resolveCandidates(
      jellyfinBaseUrl: request.jellyfinBaseUrl,
      manualBaseUrl: request.danmuApiBaseUrl,
      manualToken: request.danmuApiToken,
      manualTimeout: request.danmuApiTimeout,
      autoTimeout: Duration(
        milliseconds: request.danmuApiTimeout.inMilliseconds.clamp(4000, 12000),
      ),
      allowAutoDiscovery: request.enableAutoDiscovery,
    );

    final client = _clientFactory();
    cancelToken?.addListener(client.close);

    try {
      // 1. If user explicitly pinned a manual danmu-api episode override, try that first.
      final override = request.manualOverride;
      if (override != null && override.episodeId > 0 && candidates.isNotEmpty) {
        final overrideRes = await _fetchOverrideAcrossEndpoints(
          client: client,
          request: request,
          candidates: candidates,
          override: override,
          cancelToken: cancelToken,
        );
        if (overrideRes.hasComments) {
          _writeCache(cacheKey, overrideRes);
          return overrideRes;
        }
        if (overrideRes.errorKind == DanmakuErrorKind.localNotFound &&
            onStaleOverride != null) {
          await onStaleOverride(override);
        } else if (overrideRes.errorKind == DanmakuErrorKind.rateLimited) {
          return overrideRes;
        }
      }

      if (cancelToken?.isCancelled == true) {
        return DanmakuTrack.empty(itemId: request.itemId);
      }

      // 2. Source 1: Jellyfin local Danmu plugin XML.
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

      // 3. Source 2: Self-hosted danmu-api fallback (manual or zero-config auto-discovered).
      if (candidates.isNotEmpty &&
          (request.fileNameForMatch.trim().isNotEmpty ||
              request.mediaQuery != null)) {
        final fallbackTrack = await _fetchFromDanmuApiSmart(
          client: client,
          request: request,
          candidates: candidates,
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

  /// Manual episode search (`GET /{token}/api/v2/search/episodes?anime=...`) for a single URL.
  Future<List<DanmakuMatchCandidate>> searchEpisodes({
    required String danmuApiBaseUrl,
    String? danmuApiToken,
    required String animeKeyword,
    Duration timeout = const Duration(seconds: 15),
    DanmakuCancellationToken? cancelToken,
  }) async {
    return searchEpisodesAcrossCandidates(
      candidates: [
        DanmuEndpointCandidate(
          baseUrl: danmuApiBaseUrl,
          token: danmuApiToken,
          origin: DanmuEndpointOrigin.manual,
          timeout: timeout,
        ),
      ],
      jellyfinBaseUrl: '',
      animeKeyword: animeKeyword,
      cancelToken: cancelToken,
    );
  }

  /// Searches episodes across ordered endpoints (manual + zero-config auto-discovered).
  Future<List<DanmakuMatchCandidate>> searchEpisodesAcrossCandidates({
    required List<DanmuEndpointCandidate> candidates,
    required String jellyfinBaseUrl,
    required String animeKeyword,
    DanmakuCancellationToken? cancelToken,
  }) async {
    final trimmedQuery = animeKeyword.trim();
    if (trimmedQuery.isEmpty || candidates.isEmpty) return const [];

    final client = _clientFactory();
    cancelToken?.addListener(client.close);
    try {
      for (final endpoint in candidates) {
        if (cancelToken?.isCancelled == true) return const [];
        final probe = await _searchEpisodesOnEndpoint(
          client: client,
          endpoint: endpoint,
          keyword: trimmedQuery,
          cancelToken: cancelToken,
        );
        if (probe.endpointReachable) {
          if (jellyfinBaseUrl.isNotEmpty) {
            endpointResolver.recordWorkingEndpoint(jellyfinBaseUrl, endpoint);
          }
          return probe.candidates;
        }
      }
      return const [];
    } finally {
      client.close();
    }
  }

  Future<DanmakuTrack> _fetchOverrideAcrossEndpoints({
    required http.Client client,
    required DanmakuLookupRequest request,
    required List<DanmuEndpointCandidate> candidates,
    required DanmakuManualOverride override,
    DanmakuCancellationToken? cancelToken,
  }) async {
    DanmakuTrack? lastFailure;
    for (final endpoint in candidates) {
      if (cancelToken?.isCancelled == true) {
        return DanmakuTrack.empty(itemId: request.itemId);
      }
      final res = await _fetchDanmuApiComments(
        client: client,
        request: request,
        endpoint: endpoint,
        episodeId: override.episodeId,
        matchedTitle: '${override.animeTitle} ${override.episodeTitle}'.trim(),
        platformHint: override.sourcePlatform,
        cancelToken: cancelToken,
      );
      if (res.hasComments) {
        endpointResolver.recordWorkingEndpoint(
          request.jellyfinBaseUrl,
          endpoint,
        );
        return res;
      }
      if (res.errorKind == DanmakuErrorKind.localNotFound ||
          res.errorKind == DanmakuErrorKind.rateLimited) {
        // Explicit 404 on a reachable manual endpoint or 429: stop probing.
        if (endpoint.origin == DanmuEndpointOrigin.manual ||
            res.errorKind == DanmakuErrorKind.rateLimited) {
          return res;
        }
      }
      lastFailure = res;
    }
    return lastFailure ?? DanmakuTrack.empty(itemId: request.itemId);
  }

  Future<DanmakuTrack> _fetchFromDanmuApiSmart({
    required http.Client client,
    required DanmakuLookupRequest request,
    required List<DanmuEndpointCandidate> candidates,
    DanmakuCancellationToken? cancelToken,
  }) async {
    DanmakuTrack? authFailure;
    DanmakuTrack? lastFailure;

    for (final endpoint in candidates) {
      if (cancelToken?.isCancelled == true) {
        return DanmakuTrack.empty(itemId: request.itemId);
      }

      final outcome = await _runMultiStageMatchOnEndpoint(
        client: client,
        request: request,
        endpoint: endpoint,
        cancelToken: cancelToken,
      );

      if (outcome.track.hasComments) {
        endpointResolver.recordWorkingEndpoint(
          request.jellyfinBaseUrl,
          endpoint,
        );
        return outcome.track;
      }

      if (outcome.endpointConfirmedAlive) {
        endpointResolver.recordWorkingEndpoint(
          request.jellyfinBaseUrl,
          endpoint,
        );
        // Server is confirmed alive (either rate-limited or genuinely no match);
        // do not waste time falling through to secondary endpoints.
        return outcome.track;
      }

      if (outcome.track.errorKind == DanmakuErrorKind.unauthorized) {
        authFailure ??= outcome.track;
      } else {
        lastFailure = outcome.track;
      }
    }

    if (authFailure != null) {
      return DanmakuTrack.empty(
        itemId: request.itemId,
        errorKind: DanmakuErrorKind.unauthorized,
        errorMessage:
            '检测到 danmu-api 需要 Token（请在多线路设置填 Token，或在 Lucky 配置 /danmu-api 免填）',
      );
    }

    return lastFailure ??
        DanmakuTrack.empty(
          itemId: request.itemId,
          errorKind: DanmakuErrorKind.localNotFound,
          errorMessage: '未找到可用弹幕源，可在弹幕抽屉手动搜索或配置 danmu-api',
        );
  }

  Future<_EndpointMatchOutcome> _runMultiStageMatchOnEndpoint({
    required http.Client client,
    required DanmakuLookupRequest request,
    required DanmuEndpointCandidate endpoint,
    DanmakuCancellationToken? cancelToken,
  }) async {
    final fileNameAttempts = _buildFileNameAttempts(request);
    var confirmedAlive = false;

    // Stage A: POST /api/v2/match (exact with year/episode -> relaxed without year/dots)
    for (final fileName in fileNameAttempts) {
      if (cancelToken?.isCancelled == true) {
        return _EndpointMatchOutcome(
          track: DanmakuTrack.empty(itemId: request.itemId),
          endpointConfirmedAlive: confirmedAlive,
        );
      }

      final matchProbe = await _postMatchOnEndpoint(
        client: client,
        endpoint: endpoint,
        fileName: fileName,
        cancelToken: cancelToken,
      );

      if (!matchProbe.endpointReachable) {
        if (!confirmedAlive) {
          return _EndpointMatchOutcome(
            track: DanmakuTrack.empty(
              itemId: request.itemId,
              errorKind: matchProbe.errorKind,
              errorMessage: matchProbe.errorMessage,
            ),
            endpointConfirmedAlive: false,
          );
        }
        break;
      }

      confirmedAlive = true;

      if (matchProbe.errorKind == DanmakuErrorKind.rateLimited) {
        return _EndpointMatchOutcome(
          track: DanmakuTrack.empty(
            itemId: request.itemId,
            errorKind: DanmakuErrorKind.rateLimited,
            errorMessage: matchProbe.errorMessage,
          ),
          endpointConfirmedAlive: true,
        );
      }

      if (matchProbe.candidates.isNotEmpty) {
        final commentTrack = await _fetchFirstNonEmptyComment(
          client: client,
          request: request,
          endpoint: endpoint,
          candidates: matchProbe.candidates,
          cancelToken: cancelToken,
        );
        if (commentTrack != null) {
          return _EndpointMatchOutcome(
            track: commentTrack,
            endpointConfirmedAlive: true,
          );
        }
      }
    }

    // Stage B: Smart GET /api/v2/search/episodes ranking fallback when /match missed.
    final query = request.mediaQuery;
    if (confirmedAlive && query != null) {
      final keywords = DanmakuSmartMatcher.buildSearchKeywords(query);
      for (final keyword in keywords) {
        if (cancelToken?.isCancelled == true) {
          return _EndpointMatchOutcome(
            track: DanmakuTrack.empty(itemId: request.itemId),
            endpointConfirmedAlive: true,
          );
        }

        final searchProbe = await _searchEpisodesOnEndpoint(
          client: client,
          endpoint: endpoint,
          keyword: keyword,
          cancelToken: cancelToken,
        );
        if (searchProbe.errorKind == DanmakuErrorKind.rateLimited) {
          return _EndpointMatchOutcome(
            track: DanmakuTrack.empty(
              itemId: request.itemId,
              errorKind: DanmakuErrorKind.rateLimited,
              errorMessage: searchProbe.errorMessage,
            ),
            endpointConfirmedAlive: true,
          );
        }
        if (searchProbe.candidates.isEmpty) continue;

        final ranked = DanmakuSmartMatcher.rankCandidates(
          searchProbe.candidates,
          query,
        );
        if (ranked.isEmpty) continue;

        final commentTrack = await _fetchFirstNonEmptyComment(
          client: client,
          request: request,
          endpoint: endpoint,
          candidates: ranked.map((r) => r.candidate).toList(),
          cancelToken: cancelToken,
        );
        if (commentTrack != null) {
          return _EndpointMatchOutcome(
            track: commentTrack,
            endpointConfirmedAlive: true,
          );
        }
      }
    }

    return _EndpointMatchOutcome(
      track: DanmakuTrack.empty(
        itemId: request.itemId,
        errorKind: DanmakuErrorKind.localNotFound,
        errorMessage: 'danmu-api 未自动匹配到剧集，可手动换源',
        sourceLabel: endpoint.displayLabel,
      ),
      endpointConfirmedAlive: confirmedAlive,
    );
  }

  List<String> _buildFileNameAttempts(DanmakuLookupRequest request) {
    final result = <String>[];
    final seen = <String>{};

    void add(String raw) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return;
      if (seen.add(trimmed.toLowerCase())) {
        result.add(trimmed);
      }
    }

    add(request.fileNameForMatch);
    if (request.mediaQuery != null) {
      for (final f in DanmakuSmartMatcher.buildMatchFileNameCandidates(
        request.mediaQuery!,
      )) {
        add(f);
      }
    }
    return result;
  }

  Future<DanmakuTrack?> _fetchFirstNonEmptyComment({
    required http.Client client,
    required DanmakuLookupRequest request,
    required DanmuEndpointCandidate endpoint,
    required List<DanmakuMatchCandidate> candidates,
    DanmakuCancellationToken? cancelToken,
  }) async {
    final triedEpisodeIds = <int>{};
    var attempts = 0;

    for (final candidate in candidates) {
      if (attempts >= 2) break;
      if (!triedEpisodeIds.add(candidate.episodeId)) continue;
      if (cancelToken?.isCancelled == true) return null;
      attempts++;

      final track = await _fetchDanmuApiComments(
        client: client,
        request: request,
        endpoint: endpoint,
        episodeId: candidate.episodeId,
        matchedTitle: '${candidate.animeTitle} ${candidate.episodeTitle}'
            .trim(),
        platformHint: candidate.sourcePlatform,
        cancelToken: cancelToken,
      );
      if (track.hasComments) return track;
      if (track.errorKind == DanmakuErrorKind.rateLimited) return track;
    }
    return null;
  }

  Future<_DanmuProbeResult> _postMatchOnEndpoint({
    required http.Client client,
    required DanmuEndpointCandidate endpoint,
    required String fileName,
    DanmakuCancellationToken? cancelToken,
  }) async {
    final matchUri = buildDanmuApiUri(endpoint.baseUrl, const [
      'api',
      'v2',
      'match',
    ], token: endpoint.token);
    if (matchUri == null) {
      return const _DanmuProbeResult(
        endpointReachable: false,
        errorKind: DanmakuErrorKind.networkError,
        errorMessage: 'danmu-api 地址无效',
      );
    }

    try {
      final response = await client
          .post(
            matchUri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'fileName': fileName}),
          )
          .timeout(endpoint.timeout);

      if (cancelToken?.isCancelled == true) {
        return const _DanmuProbeResult(endpointReachable: false);
      }

      if (response.statusCode == 429) {
        return const _DanmuProbeResult(
          endpointReachable: true,
          errorKind: DanmakuErrorKind.rateLimited,
          errorMessage: 'danmu-api 触发限流 (429)，请稍后再试或关闭 NAS 端限流',
        );
      }

      final statusError = _classifyHttpError(
        response.statusCode,
        'danmu-api match',
      );
      if (statusError != null) {
        return _DanmuProbeResult(
          endpointReachable: false,
          errorKind: statusError.$1,
          errorMessage: statusError.$2,
        );
      }

      final matches = DanmuApiParser.parseMatchResponse(
        utf8.decode(response.bodyBytes, allowMalformed: true),
      );
      return _DanmuProbeResult(endpointReachable: true, candidates: matches);
    } on TimeoutException {
      return const _DanmuProbeResult(
        endpointReachable: false,
        errorKind: DanmakuErrorKind.timeout,
        errorMessage: 'danmu-api 匹配超时',
      );
    } on DanmakuParseException catch (e) {
      // Non-JSON response (e.g., reverse proxy HTML 404 page) -> treat as not danmu-api.
      return _DanmuProbeResult(
        endpointReachable: false,
        errorKind: DanmakuErrorKind.parseError,
        errorMessage: e.message,
      );
    } catch (e) {
      if (cancelToken?.isCancelled == true) {
        return const _DanmuProbeResult(endpointReachable: false);
      }
      log(
        'danmu-api match error at ${LogRedactor.redactUrl(matchUri.toString())}: ${LogRedactor.redactText(e.toString())}',
      );
      return const _DanmuProbeResult(
        endpointReachable: false,
        errorKind: DanmakuErrorKind.networkError,
        errorMessage: 'danmu-api 连接失败',
      );
    }
  }

  Future<_DanmuProbeResult> _searchEpisodesOnEndpoint({
    required http.Client client,
    required DanmuEndpointCandidate endpoint,
    required String keyword,
    DanmakuCancellationToken? cancelToken,
  }) async {
    final uri = buildDanmuApiUri(
      endpoint.baseUrl,
      const ['api', 'v2', 'search', 'episodes'],
      token: endpoint.token,
      queryParameters: {'anime': keyword},
    );
    if (uri == null) {
      return const _DanmuProbeResult(endpointReachable: false);
    }

    try {
      final response = await client.get(uri).timeout(endpoint.timeout);
      if (cancelToken?.isCancelled == true) {
        return const _DanmuProbeResult(endpointReachable: false);
      }

      if (response.statusCode == 429) {
        return const _DanmuProbeResult(
          endpointReachable: true,
          errorKind: DanmakuErrorKind.rateLimited,
          errorMessage: 'danmu-api 搜索触发限流 (429)',
        );
      }

      if (response.statusCode != 200) {
        log(
          'danmu-api search failed (${response.statusCode}) at ${LogRedactor.redactUrl(uri.toString())}',
        );
        return _DanmuProbeResult(
          endpointReachable: false,
          errorKind: response.statusCode == 401 || response.statusCode == 403
              ? DanmakuErrorKind.unauthorized
              : DanmakuErrorKind.serverError,
        );
      }

      final parsed = DanmuApiParser.parseSearchEpisodesResponse(
        utf8.decode(response.bodyBytes, allowMalformed: true),
      );
      return _DanmuProbeResult(endpointReachable: true, candidates: parsed);
    } on TimeoutException {
      return const _DanmuProbeResult(
        endpointReachable: false,
        errorKind: DanmakuErrorKind.timeout,
      );
    } on DanmakuParseException {
      return const _DanmuProbeResult(
        endpointReachable: false,
        errorKind: DanmakuErrorKind.parseError,
      );
    } catch (e) {
      log('danmu-api search error: ${LogRedactor.redactText(e.toString())}');
      return const _DanmuProbeResult(
        endpointReachable: false,
        errorKind: DanmakuErrorKind.networkError,
      );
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
        sourceLabel: '本地 XML',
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

  Future<DanmakuTrack> _fetchDanmuApiComments({
    required http.Client client,
    required DanmakuLookupRequest request,
    required DanmuEndpointCandidate endpoint,
    required int episodeId,
    required String matchedTitle,
    String? platformHint,
    DanmakuCancellationToken? cancelToken,
  }) async {
    final commentUri = buildDanmuApiUri(
      endpoint.baseUrl,
      ['api', 'v2', 'comment', episodeId.toString()],
      token: endpoint.token,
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
      final response = await client.get(commentUri).timeout(endpoint.timeout);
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
          sourceLabel: endpoint.displayLabel,
        );
      }

      final label = (platformHint != null && platformHint.trim().isNotEmpty)
          ? '${endpoint.displayLabel} · ${platformHint.trim()}'
          : endpoint.displayLabel;

      return DanmakuTrack(
        itemId: request.itemId,
        comments: comments,
        source: DanmakuSourceType.danmuApi,
        matchedTitle: matchedTitle,
        matchedEpisodeId: episodeId,
        sourceLabel: label,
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

class _DanmuProbeResult {
  const _DanmuProbeResult({
    required this.endpointReachable,
    this.candidates = const [],
    this.errorKind = DanmakuErrorKind.none,
    this.errorMessage,
  });

  final bool endpointReachable;
  final List<DanmakuMatchCandidate> candidates;
  final DanmakuErrorKind errorKind;
  final String? errorMessage;
}

class _EndpointMatchOutcome {
  const _EndpointMatchOutcome({
    required this.track,
    required this.endpointConfirmedAlive,
  });

  final DanmakuTrack track;
  final bool endpointConfirmedAlive;
}

class _CacheEntry {
  const _CacheEntry({required this.track, required this.cachedAt});

  final DanmakuTrack track;
  final DateTime cachedAt;
}
