import 'package:collection/collection.dart';

enum RouteKind {
  lan,
  tailscale,
  publicHttps,
  custom;

  int get defaultTimeoutMs => switch (this) {
    RouteKind.lan => 800,
    RouteKind.tailscale => 1500,
    RouteKind.publicHttps => 3000,
    RouteKind.custom => 2000,
  };

  String get defaultLabel => switch (this) {
    RouteKind.lan => '家庭局域网',
    RouteKind.tailscale => 'Tailscale',
    RouteKind.publicHttps => '公网 HTTPS',
    RouteKind.custom => '自定义线路',
  };

  static RouteKind fromJsonValue(String? raw) {
    return RouteKind.values.firstWhereOrNull((v) => v.name == raw) ??
        RouteKind.custom;
  }
}

class ServerRouteEndpoint {
  const ServerRouteEndpoint({
    required this.id,
    required this.label,
    required this.baseUrl,
    this.kind = RouteKind.custom,
    this.priority = 0,
    int? timeoutMs,
    this.enabled = true,
  }) : timeoutMs =
           timeoutMs ??
           (kind == RouteKind.lan
               ? 800
               : (kind == RouteKind.tailscale ? 1500 : 3000));

  final String id;
  final String label;
  final String baseUrl;
  final RouteKind kind;
  final int priority;
  final int timeoutMs;
  final bool enabled;

  bool get requiresLocalNetworkPermission => kind == RouteKind.lan;

  Duration get timeout => Duration(milliseconds: timeoutMs.clamp(250, 15000));

  ServerRouteEndpoint copyWith({
    String? id,
    String? label,
    String? baseUrl,
    RouteKind? kind,
    int? priority,
    int? timeoutMs,
    bool? enabled,
  }) {
    return ServerRouteEndpoint(
      id: id ?? this.id,
      label: label ?? this.label,
      baseUrl: baseUrl ?? this.baseUrl,
      kind: kind ?? this.kind,
      priority: priority ?? this.priority,
      timeoutMs: timeoutMs ?? this.timeoutMs,
      enabled: enabled ?? this.enabled,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'label': label,
    'baseUrl': baseUrl,
    'kind': kind.name,
    'priority': priority,
    'timeoutMs': timeoutMs,
    'enabled': enabled,
  };

  factory ServerRouteEndpoint.fromJson(Map<String, dynamic> json) {
    final kind = RouteKind.fromJsonValue(json['kind'] as String?);
    return ServerRouteEndpoint(
      id: (json['id'] as String?)?.trim().isNotEmpty == true
          ? (json['id'] as String).trim()
          : kind.name,
      label: (json['label'] as String?)?.trim().isNotEmpty == true
          ? (json['label'] as String).trim()
          : kind.defaultLabel,
      baseUrl: (json['baseUrl'] as String? ?? '').trim(),
      kind: kind,
      priority: (json['priority'] as num?)?.toInt() ?? 0,
      timeoutMs: (json['timeoutMs'] as num?)?.toInt() ?? kind.defaultTimeoutMs,
      enabled: json['enabled'] as bool? ?? true,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is ServerRouteEndpoint &&
            other.id == id &&
            other.label == label &&
            other.baseUrl == baseUrl &&
            other.kind == kind &&
            other.priority == priority &&
            other.timeoutMs == timeoutMs &&
            other.enabled == enabled);
  }

  @override
  int get hashCode =>
      Object.hash(id, label, baseUrl, kind, priority, timeoutMs, enabled);
}

/// Paired danmu-api endpoint. Tokens are NEVER serialized inside this model;
/// they live exclusively in [SecureTokenStore].
class DanmuApiRoute {
  const DanmuApiRoute({
    required this.id,
    required this.label,
    required this.baseUrl,
    this.kind = RouteKind.custom,
    this.pairedJellyfinRouteId,
    this.priority = 0,
    this.timeoutMs = 15000,
    this.enabled = true,
  });

  final String id;
  final String label;
  final String baseUrl;
  final RouteKind kind;
  final String? pairedJellyfinRouteId;
  final int priority;
  final int timeoutMs;
  final bool enabled;

  DanmuApiRoute copyWith({
    String? id,
    String? label,
    String? baseUrl,
    RouteKind? kind,
    String? pairedJellyfinRouteId,
    bool clearPairedRoute = false,
    int? priority,
    int? timeoutMs,
    bool? enabled,
  }) {
    return DanmuApiRoute(
      id: id ?? this.id,
      label: label ?? this.label,
      baseUrl: baseUrl ?? this.baseUrl,
      kind: kind ?? this.kind,
      pairedJellyfinRouteId: clearPairedRoute
          ? null
          : (pairedJellyfinRouteId ?? this.pairedJellyfinRouteId),
      priority: priority ?? this.priority,
      timeoutMs: timeoutMs ?? this.timeoutMs,
      enabled: enabled ?? this.enabled,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'label': label,
    'baseUrl': baseUrl,
    'kind': kind.name,
    if (pairedJellyfinRouteId != null && pairedJellyfinRouteId!.isNotEmpty)
      'pairedJellyfinRouteId': pairedJellyfinRouteId,
    'priority': priority,
    'timeoutMs': timeoutMs,
    'enabled': enabled,
  };

  factory DanmuApiRoute.fromJson(Map<String, dynamic> json) {
    final kind = RouteKind.fromJsonValue(json['kind'] as String?);
    return DanmuApiRoute(
      id: (json['id'] as String?)?.trim().isNotEmpty == true
          ? (json['id'] as String).trim()
          : 'danmu_${kind.name}',
      label: (json['label'] as String?)?.trim().isNotEmpty == true
          ? (json['label'] as String).trim()
          : kind.defaultLabel,
      baseUrl: (json['baseUrl'] as String? ?? '').trim(),
      kind: kind,
      pairedJellyfinRouteId: (json['pairedJellyfinRouteId'] as String?)?.trim(),
      priority: (json['priority'] as num?)?.toInt() ?? 0,
      timeoutMs: (json['timeoutMs'] as num?)?.toInt() ?? 15000,
      enabled: json['enabled'] as bool? ?? true,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is DanmuApiRoute &&
            other.id == id &&
            other.label == label &&
            other.baseUrl == baseUrl &&
            other.kind == kind &&
            other.pairedJellyfinRouteId == pairedJellyfinRouteId &&
            other.priority == priority &&
            other.timeoutMs == timeoutMs &&
            other.enabled == enabled);
  }

  @override
  int get hashCode => Object.hash(
    id,
    label,
    baseUrl,
    kind,
    pairedJellyfinRouteId,
    priority,
    timeoutMs,
    enabled,
  );
}

class ServerRouteProfile {
  const ServerRouteProfile({
    required this.serverId,
    this.serverName = '',
    this.jellyfinRoutes = const [],
    this.danmuApiRoutes = const [],
    this.activeJellyfinRouteId,
    this.autoSelectOnStartup = true,
    this.keepHealthyRouteDuringPlayback = true,
  });

  final String serverId;
  final String serverName;
  final List<ServerRouteEndpoint> jellyfinRoutes;
  final List<DanmuApiRoute> danmuApiRoutes;
  final String? activeJellyfinRouteId;
  final bool autoSelectOnStartup;
  final bool keepHealthyRouteDuringPlayback;

  List<ServerRouteEndpoint> get orderedEnabledJellyfinRoutes {
    final enabled = jellyfinRoutes
        .where((r) => r.enabled && r.baseUrl.trim().isNotEmpty)
        .toList();
    enabled.sort((a, b) => a.priority.compareTo(b.priority));
    return enabled;
  }

  List<DanmuApiRoute> get orderedEnabledDanmuRoutes {
    final enabled = danmuApiRoutes
        .where((r) => r.enabled && r.baseUrl.trim().isNotEmpty)
        .toList();
    enabled.sort((a, b) => a.priority.compareTo(b.priority));
    return enabled;
  }

  ServerRouteEndpoint? routeById(String? id) {
    if (id == null || id.isEmpty) return null;
    return jellyfinRoutes.firstWhereOrNull((r) => r.id == id);
  }

  /// Resolves the best matching danmu-api route for the currently active Jellyfin route.
  ///
  /// Matching order:
  /// 1. Explicit [DanmuApiRoute.pairedJellyfinRouteId] match.
  /// 2. Same [RouteKind] match (e.g. LAN -> LAN, Tailscale -> Tailscale, Public HTTPS -> Public HTTPS).
  /// 3. Highest-priority enabled danmu-api route.
  DanmuApiRoute? resolveDanmuRouteFor(
    ServerRouteEndpoint? activeJellyfinRoute,
  ) {
    final enabled = orderedEnabledDanmuRoutes;
    if (enabled.isEmpty) return null;
    if (activeJellyfinRoute != null) {
      final explicit = enabled.firstWhereOrNull(
        (d) => d.pairedJellyfinRouteId == activeJellyfinRoute.id,
      );
      if (explicit != null) return explicit;
      final sameKind = enabled.firstWhereOrNull(
        (d) => d.kind == activeJellyfinRoute.kind,
      );
      if (sameKind != null) return sameKind;
    }
    return enabled.first;
  }

  ServerRouteProfile copyWith({
    String? serverId,
    String? serverName,
    List<ServerRouteEndpoint>? jellyfinRoutes,
    List<DanmuApiRoute>? danmuApiRoutes,
    String? activeJellyfinRouteId,
    bool clearActiveRoute = false,
    bool? autoSelectOnStartup,
    bool? keepHealthyRouteDuringPlayback,
  }) {
    return ServerRouteProfile(
      serverId: serverId ?? this.serverId,
      serverName: serverName ?? this.serverName,
      jellyfinRoutes: jellyfinRoutes ?? this.jellyfinRoutes,
      danmuApiRoutes: danmuApiRoutes ?? this.danmuApiRoutes,
      activeJellyfinRouteId: clearActiveRoute
          ? null
          : (activeJellyfinRouteId ?? this.activeJellyfinRouteId),
      autoSelectOnStartup: autoSelectOnStartup ?? this.autoSelectOnStartup,
      keepHealthyRouteDuringPlayback:
          keepHealthyRouteDuringPlayback ?? this.keepHealthyRouteDuringPlayback,
    );
  }

  Map<String, dynamic> toJson() => {
    'serverId': serverId,
    'serverName': serverName,
    'jellyfinRoutes': jellyfinRoutes.map((r) => r.toJson()).toList(),
    'danmuApiRoutes': danmuApiRoutes.map((r) => r.toJson()).toList(),
    if (activeJellyfinRouteId != null)
      'activeJellyfinRouteId': activeJellyfinRouteId,
    'autoSelectOnStartup': autoSelectOnStartup,
    'keepHealthyRouteDuringPlayback': keepHealthyRouteDuringPlayback,
  };

  factory ServerRouteProfile.fromJson(Map<String, dynamic> json) {
    final rawJf = (json['jellyfinRoutes'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(ServerRouteEndpoint.fromJson)
        .toList();
    final rawDm = (json['danmuApiRoutes'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(DanmuApiRoute.fromJson)
        .toList();
    return ServerRouteProfile(
      serverId: (json['serverId'] as String? ?? '').trim(),
      serverName: (json['serverName'] as String? ?? '').trim(),
      jellyfinRoutes: rawJf,
      danmuApiRoutes: rawDm,
      activeJellyfinRouteId: (json['activeJellyfinRouteId'] as String?)?.trim(),
      autoSelectOnStartup: json['autoSelectOnStartup'] as bool? ?? true,
      keepHealthyRouteDuringPlayback:
          json['keepHealthyRouteDuringPlayback'] as bool? ?? true,
    );
  }

  /// Creates a sensible initial profile from Fladder's legacy `localUrl` & `url`.
  factory ServerRouteProfile.fromLegacyCredentials({
    required String serverId,
    required String serverName,
    required String remoteUrl,
    String? localUrl,
  }) {
    final routes = <ServerRouteEndpoint>[];
    if (localUrl != null && localUrl.trim().isNotEmpty) {
      routes.add(
        ServerRouteEndpoint(
          id: 'lan_default',
          label: RouteKind.lan.defaultLabel,
          baseUrl: localUrl.trim(),
          kind: RouteKind.lan,
          priority: 0,
        ),
      );
    }
    if (remoteUrl.trim().isNotEmpty) {
      final trimmed = remoteUrl.trim();
      final isHttps = trimmed.toLowerCase().startsWith('https://');
      routes.add(
        ServerRouteEndpoint(
          id: isHttps ? 'public_default' : 'remote_default',
          label: isHttps
              ? RouteKind.publicHttps.defaultLabel
              : RouteKind.custom.defaultLabel,
          baseUrl: trimmed,
          kind: isHttps ? RouteKind.publicHttps : RouteKind.custom,
          priority: routes.length,
        ),
      );
    }
    return ServerRouteProfile(
      serverId: serverId,
      serverName: serverName,
      jellyfinRoutes: routes,
    );
  }
}
