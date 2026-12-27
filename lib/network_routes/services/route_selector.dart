import 'package:fladder/network_routes/models/server_route_profile.dart';

class RouteProbeResult {
  const RouteProbeResult({
    required this.reachable,
    this.serverId,
    this.latencyMs,
    this.error,
  });

  final bool reachable;
  final String? serverId;
  final int? latencyMs;
  final String? error;
}

class RouteProbeAttempt {
  const RouteProbeAttempt({
    required this.route,
    required this.success,
    required this.serverIdMatched,
    this.latencyMs,
    this.skippedReason,
    this.error,
  });

  final ServerRouteEndpoint route;
  final bool success;
  final bool serverIdMatched;
  final int? latencyMs;
  final String? skippedReason;
  final String? error;
}

class RouteSelectionOutcome {
  const RouteSelectionOutcome({
    required this.selected,
    required this.attempts,
    this.keptCurrentRoute = false,
  });

  final ServerRouteEndpoint? selected;
  final List<RouteProbeAttempt> attempts;
  final bool keptCurrentRoute;
}

typedef RouteProbeFn =
    Future<RouteProbeResult> Function(
      ServerRouteEndpoint route,
      Duration timeout,
    );
typedef LocalNetworkPermissionFn = Future<bool> Function();

/// Priority-ordered multi-route selector with mandatory Jellyfin `ServerId`
/// verification on every candidate and steady-state playback preservation.
class RouteSelector {
  const RouteSelector({
    required this.probeRoute,
    required this.hasLocalNetworkPermission,
  });

  final RouteProbeFn probeRoute;
  final LocalNetworkPermissionFn hasLocalNetworkPermission;

  static String normalizeServerId(String id) =>
      id.trim().replaceAll('-', '').toLowerCase();

  static bool matchesServerId(String expectedServerId, String? actualServerId) {
    final expected = normalizeServerId(expectedServerId);
    if (expected.isEmpty) return true;
    if (actualServerId == null || actualServerId.trim().isEmpty) return false;
    return normalizeServerId(actualServerId) == expected;
  }

  /// Selects the highest-priority healthy route for [profile].
  ///
  /// When [isPlaybackActive] is `true`, [profile.keepHealthyRouteDuringPlayback]
  /// is enabled, and [forceSwitch] is `false`, the selector verifies
  /// [currentActiveRoute] first and keeps it if still healthy to avoid
  /// interrupting active playback or triggering transcode restarts.
  Future<RouteSelectionOutcome> selectRoute({
    required ServerRouteProfile profile,
    required String expectedServerId,
    ServerRouteEndpoint? currentActiveRoute,
    bool isPlaybackActive = false,
    bool forceSwitch = false,
  }) async {
    final candidates = profile.orderedEnabledJellyfinRoutes;
    final attempts = <RouteProbeAttempt>[];
    if (candidates.isEmpty) {
      return const RouteSelectionOutcome(selected: null, attempts: []);
    }

    bool? cachedLocalPermission;
    Future<bool> checkLocalPerm() async {
      return cachedLocalPermission ??= await hasLocalNetworkPermission();
    }

    Future<RouteProbeAttempt> evaluate(ServerRouteEndpoint route) async {
      if (route.requiresLocalNetworkPermission && !await checkLocalPerm()) {
        return RouteProbeAttempt(
          route: route,
          success: false,
          serverIdMatched: false,
          skippedReason: 'local_network_permission_denied',
        );
      }

      try {
        final result = await probeRoute(route, route.timeout);
        if (!result.reachable) {
          return RouteProbeAttempt(
            route: route,
            success: false,
            serverIdMatched: false,
            latencyMs: result.latencyMs,
            error: result.error ?? 'unreachable',
          );
        }
        final matched = matchesServerId(expectedServerId, result.serverId);
        return RouteProbeAttempt(
          route: route,
          success: matched,
          serverIdMatched: matched,
          latencyMs: result.latencyMs,
          error: matched ? null : 'server_id_mismatch',
        );
      } catch (e) {
        return RouteProbeAttempt(
          route: route,
          success: false,
          serverIdMatched: false,
          error: e.runtimeType.toString(),
        );
      }
    }

    // Steady-state playback protection: keep current healthy route during playback.
    if (isPlaybackActive &&
        profile.keepHealthyRouteDuringPlayback &&
        !forceSwitch &&
        currentActiveRoute != null &&
        currentActiveRoute.enabled) {
      final currentAttempt = await evaluate(currentActiveRoute);
      attempts.add(currentAttempt);
      if (currentAttempt.success) {
        return RouteSelectionOutcome(
          selected: currentActiveRoute,
          attempts: attempts,
          keptCurrentRoute: true,
        );
      }
    }

    for (final route in candidates) {
      if (attempts.any(
        (a) => a.route.id == route.id && a.route.baseUrl == route.baseUrl,
      )) {
        continue;
      }
      final attempt = await evaluate(route);
      attempts.add(attempt);
      if (attempt.success) {
        return RouteSelectionOutcome(selected: route, attempts: attempts);
      }
    }

    return RouteSelectionOutcome(selected: null, attempts: attempts);
  }
}
