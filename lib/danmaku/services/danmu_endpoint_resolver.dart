enum DanmuEndpointOrigin { manual, autoSameOriginProxy, autoSameHostPort }

class DanmuEndpointCandidate {
  const DanmuEndpointCandidate({
    required this.baseUrl,
    this.token,
    required this.origin,
    this.timeout = const Duration(seconds: 12),
  });

  final String baseUrl;
  final String? token;
  final DanmuEndpointOrigin origin;
  final Duration timeout;

  bool get isAutoDiscovered => origin != DanmuEndpointOrigin.manual;

  String get displayLabel => switch (origin) {
    DanmuEndpointOrigin.manual => 'danmu-api',
    DanmuEndpointOrigin.autoSameOriginProxy => 'danmu-api · 自动发现',
    DanmuEndpointOrigin.autoSameHostPort => 'danmu-api · 局域网自动发现',
  };

  String get dedupeKey =>
      '${baseUrl.trim().toLowerCase().replaceAll(RegExp(r'/+$'), '')}|${(token ?? '').trim()}';
}

/// Zero-configuration `danmu-api` endpoint resolver with in-memory TTL caching.
///
/// Resolution priority:
/// 1. Explicitly configured manual `danmu-api` route (respects saved secure token).
/// 2. Cached auto-discovered working endpoint for the current Jellyfin origin.
/// 3. Same-origin reverse-proxy subpath `{jellyfinOrigin}/danmu-api` (tokenless on
///    client; Lucky/Nginx injects `/{TOKEN}` server-side — works over 5G & LAN).
/// 4. Same-host standard LAN/VPN port `http://{jellyfinHost}:9321` (when Jellyfin
///    is connected over HTTP and not already on port 9321).
class DanmuEndpointResolver {
  DanmuEndpointResolver({
    this.cacheTtl = const Duration(minutes: 30),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final Duration cacheTtl;
  final DateTime Function() _clock;
  final Map<String, _DiscoveredEndpointEntry> _cache = {};

  static const int defaultDanmuApiPort = 9321;
  static const String defaultReverseProxySubpath = 'danmu-api';

  /// Normalizes a Jellyfin URL into its `scheme://host[:port]` origin key.
  static String? originKeyFor(String jellyfinBaseUrl) {
    final uri = Uri.tryParse(jellyfinBaseUrl.trim());
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return null;
    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.toLowerCase();
    final includePort =
        uri.hasPort &&
        !((scheme == 'http' && uri.port == 80) ||
            (scheme == 'https' && uri.port == 443));
    return includePort ? '$scheme://$host:${uri.port}' : '$scheme://$host';
  }

  /// Derives `{jellyfinOrigin}/danmu-api`.
  static String? buildSameOriginProxyUrl(String jellyfinBaseUrl) {
    final origin = originKeyFor(jellyfinBaseUrl);
    if (origin == null) return null;
    return '$origin/$defaultReverseProxySubpath';
  }

  /// Derives `http://{jellyfinHost}:9321` when Jellyfin uses HTTP on a different port.
  static String? buildSameHostLanUrl(
    String jellyfinBaseUrl, {
    int port = defaultDanmuApiPort,
  }) {
    final uri = Uri.tryParse(jellyfinBaseUrl.trim());
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return null;
    if (uri.scheme.toLowerCase() != 'http') return null;
    if (uri.hasPort && uri.port == port) return null;
    final host = uri.host.contains(':') && !uri.host.startsWith('[')
        ? '[${uri.host}]'
        : uri.host;
    return 'http://$host:$port';
  }

  DanmuEndpointCandidate? getCachedFor(String jellyfinBaseUrl) {
    final key = originKeyFor(jellyfinBaseUrl);
    if (key == null) return null;
    final entry = _cache[key];
    if (entry == null) return null;
    if (_clock().difference(entry.discoveredAt) > cacheTtl) {
      _cache.remove(key);
      return null;
    }
    return entry.candidate;
  }

  void recordWorkingEndpoint(
    String jellyfinBaseUrl,
    DanmuEndpointCandidate candidate,
  ) {
    if (!candidate.isAutoDiscovered) return;
    final key = originKeyFor(jellyfinBaseUrl);
    if (key == null) return;
    _cache[key] = _DiscoveredEndpointEntry(
      candidate: candidate,
      discoveredAt: _clock(),
    );
  }

  void invalidateFor(String jellyfinBaseUrl) {
    final key = originKeyFor(jellyfinBaseUrl);
    if (key != null) {
      _cache.remove(key);
    }
  }

  void clear() => _cache.clear();

  /// Builds ordered, deduplicated candidates for a lookup against [jellyfinBaseUrl].
  List<DanmuEndpointCandidate> resolveCandidates({
    required String jellyfinBaseUrl,
    String? manualBaseUrl,
    String? manualToken,
    Duration manualTimeout = const Duration(seconds: 15),
    Duration autoTimeout = const Duration(seconds: 12),
    bool allowAutoDiscovery = true,
  }) {
    final results = <DanmuEndpointCandidate>[];
    final seen = <String>{};

    void addUnique(DanmuEndpointCandidate candidate) {
      final cleanUrl = candidate.baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
      if (cleanUrl.isEmpty) return;
      final normalized = DanmuEndpointCandidate(
        baseUrl: cleanUrl,
        token: candidate.token?.trim().isEmpty == true
            ? null
            : candidate.token?.trim(),
        origin: candidate.origin,
        timeout: candidate.timeout,
      );
      if (seen.add(normalized.dedupeKey)) {
        results.add(normalized);
      }
    }

    if (manualBaseUrl != null && manualBaseUrl.trim().isNotEmpty) {
      addUnique(
        DanmuEndpointCandidate(
          baseUrl: manualBaseUrl,
          token: manualToken,
          origin: DanmuEndpointOrigin.manual,
          timeout: manualTimeout,
        ),
      );
    }

    if (!allowAutoDiscovery) return results;

    final cached = getCachedFor(jellyfinBaseUrl);
    if (cached != null) {
      addUnique(cached);
    }

    final sameOriginProxy = buildSameOriginProxyUrl(jellyfinBaseUrl);
    if (sameOriginProxy != null) {
      addUnique(
        DanmuEndpointCandidate(
          baseUrl: sameOriginProxy,
          token: null,
          origin: DanmuEndpointOrigin.autoSameOriginProxy,
          timeout: autoTimeout,
        ),
      );
    }

    final sameHostLan = buildSameHostLanUrl(jellyfinBaseUrl);
    if (sameHostLan != null) {
      addUnique(
        DanmuEndpointCandidate(
          baseUrl: sameHostLan,
          token: manualToken,
          origin: DanmuEndpointOrigin.autoSameHostPort,
          timeout: autoTimeout,
        ),
      );
    }

    return results;
  }
}

class _DiscoveredEndpointEntry {
  const _DiscoveredEndpointEntry({
    required this.candidate,
    required this.discoveredAt,
  });

  final DanmuEndpointCandidate candidate;
  final DateTime discoveredAt;
}
