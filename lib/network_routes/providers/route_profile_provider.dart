import 'dart:convert';
import 'dart:developer';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import 'package:fladder/network_routes/models/server_route_profile.dart';
import 'package:fladder/network_routes/services/config_share_codec.dart';
import 'package:fladder/network_routes/services/route_selector.dart';
import 'package:fladder/network_routes/services/secure_token_store.dart';
import 'package:fladder/providers/shared_provider.dart';
import 'package:fladder/providers/user_provider.dart';

const String _routeProfilesPrefsKey = 'fladder_danmu_route_profiles_v1';

/// Currently active resolved Jellyfin base URL chosen by multi-route probing.
final activeRouteUrlProvider = StateProvider<String?>((ref) => null);

/// Currently active resolved Jellyfin route ID (for pairing danmu-api & UI badges).
final activeRouteIdProvider = StateProvider<String?>((ref) => null);

/// Latest per-route probe telemetry (latency ms / match status) for the settings UI.
final lastRouteProbeAttemptsProvider = StateProvider<List<RouteProbeAttempt>>(
  (ref) => const [],
);

class RouteProfilesNotifier extends Notifier<Map<String, ServerRouteProfile>> {
  @override
  Map<String, ServerRouteProfile> build() {
    return _loadFromPrefs();
  }

  Map<String, ServerRouteProfile> _loadFromPrefs() {
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      final raw = prefs.getString(_routeProfilesPrefsKey);
      if (raw == null || raw.isEmpty) return const {};
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return const {};
      final map = <String, ServerRouteProfile>{};
      for (final entry in decoded.entries) {
        if (entry.value is Map<String, dynamic>) {
          final profile = ServerRouteProfile.fromJson(
            entry.value as Map<String, dynamic>,
          );
          if (profile.serverId.isNotEmpty) {
            map[profile.serverId] = profile;
          }
        }
      }
      return map;
    } catch (e) {
      log('Failed to load route profiles: ${e.runtimeType}');
      return const {};
    }
  }

  Future<void> _persist(Map<String, ServerRouteProfile> next) async {
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      final encoded = jsonEncode({
        for (final entry in next.entries) entry.key: entry.value.toJson(),
      });
      await prefs.setString(_routeProfilesPrefsKey, encoded);
    } catch (e) {
      log('Failed to persist route profiles: ${e.runtimeType}');
    }
  }

  Future<void> saveProfile(ServerRouteProfile profile) async {
    if (profile.serverId.trim().isEmpty) return;
    final next = Map<String, ServerRouteProfile>.from(state);
    next[profile.serverId] = profile;
    state = next;
    await _persist(next);
  }

  Future<void> deleteProfile(String serverId) async {
    final next = Map<String, ServerRouteProfile>.from(state)..remove(serverId);
    state = next;
    await _persist(next);
    await ref.read(secureTokenStoreProvider).deleteDanmuToken(serverId);
  }

  Future<void> importShareBundle(
    ShareableConfigBundle bundle, {
    String? fallbackServerId,
  }) async {
    final effectiveServerId = bundle.serverId.isNotEmpty
        ? bundle.serverId
        : (fallbackServerId ?? '');
    if (effectiveServerId.isEmpty) {
      throw const ConfigShareFormatException(
        'Cannot import share code without a target serverId.',
      );
    }

    final existing = state[effectiveServerId];
    final merged = ServerRouteProfile(
      serverId: effectiveServerId,
      serverName: bundle.serverName.isNotEmpty
          ? bundle.serverName
          : (existing?.serverName ?? ''),
      jellyfinRoutes: bundle.jellyfinRoutes.isNotEmpty
          ? bundle.jellyfinRoutes
          : (existing?.jellyfinRoutes ?? const []),
      danmuApiRoutes: bundle.danmuApiRoutes.isNotEmpty
          ? bundle.danmuApiRoutes
          : (existing?.danmuApiRoutes ?? const []),
      activeJellyfinRouteId: existing?.activeJellyfinRouteId,
      autoSelectOnStartup: existing?.autoSelectOnStartup ?? true,
      keepHealthyRouteDuringPlayback:
          existing?.keepHealthyRouteDuringPlayback ?? true,
    );

    await saveProfile(merged);

    if (bundle.danmuApiToken != null &&
        bundle.danmuApiToken!.trim().isNotEmpty) {
      await ref
          .read(secureTokenStoreProvider)
          .writeDanmuToken(effectiveServerId, bundle.danmuApiToken!);
    }
  }
}

final routeProfilesProvider =
    NotifierProvider<RouteProfilesNotifier, Map<String, ServerRouteProfile>>(
      RouteProfilesNotifier.new,
    );

/// Effective [ServerRouteProfile] for the currently logged-in Jellyfin server,
/// synthesizing a default profile from legacy `localUrl`/`url` when unconfigured.
final activeServerRouteProfileProvider = Provider<ServerRouteProfile?>((ref) {
  final user = ref.watch(userProvider);
  if (user == null) return null;
  final serverId = user.credentials.serverId;
  if (serverId.isEmpty) return null;

  final profiles = ref.watch(routeProfilesProvider);
  final stored = profiles[serverId];
  if (stored != null && stored.jellyfinRoutes.isNotEmpty) {
    return stored;
  }

  final synthesized = ServerRouteProfile.fromLegacyCredentials(
    serverId: serverId,
    serverName: user.credentials.serverName,
    remoteUrl: user.credentials.url,
    localUrl: user.credentials.localUrl,
  );
  if (stored != null) {
    return synthesized.copyWith(
      danmuApiRoutes: stored.danmuApiRoutes,
      autoSelectOnStartup: stored.autoSelectOnStartup,
      keepHealthyRouteDuringPlayback: stored.keepHealthyRouteDuringPlayback,
    );
  }
  return synthesized;
});

/// Paired danmu-api route corresponding to the currently active Jellyfin route.
final activeDanmuApiRouteProvider = Provider<DanmuApiRoute?>((ref) {
  final profile = ref.watch(activeServerRouteProfileProvider);
  if (profile == null) return null;
  final activeJfId =
      ref.watch(activeRouteIdProvider) ?? profile.activeJellyfinRouteId;
  final activeJfRoute = profile.routeById(activeJfId);
  return profile.resolveDanmuRouteFor(activeJfRoute);
});
