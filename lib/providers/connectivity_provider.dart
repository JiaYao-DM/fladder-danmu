import 'dart:async';
import 'dart:convert';
import 'dart:developer';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:http/http.dart' as http;
import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'package:fladder/jellyfin/jellyfin_open_api.swagger.dart';
import 'package:fladder/models/media_playback_model.dart';
import 'package:fladder/network_routes/models/server_route_profile.dart';
import 'package:fladder/network_routes/providers/route_profile_provider.dart';
import 'package:fladder/network_routes/services/playback_stream_recovery.dart';
import 'package:fladder/network_routes/services/route_selector.dart';
import 'package:fladder/network_routes/utils/log_redactor.dart';
import 'package:fladder/providers/api_provider.dart';
import 'package:fladder/providers/user_provider.dart';
import 'package:fladder/providers/video_player_provider.dart';
import 'package:fladder/services/local_network_permission.dart';

part 'connectivity_provider.g.dart';

enum ConnectionState {
  offline,
  mobile,
  wifi,
  ethernet,
  vpn;

  bool get homeInternet => switch (this) {
        ConnectionState.offline => false,
        ConnectionState.mobile => false,
        ConnectionState.wifi => true,
        ConnectionState.ethernet => true,
        ConnectionState.vpn => true,
      };
}

final offlineStateProvider = Provider<bool>((ref) {
  final isLoggedIn = ref.watch(userProvider.select((value) => value != null));
  return ref.watch(connectivityStatusProvider.select((value) => value == ConnectionState.offline)) && isLoggedIn;
});

final localConnectionAvailableProvider = StateProvider<bool>((ref) => false);

@Riverpod(keepAlive: true)
class ConnectivityStatus extends _$ConnectivityStatus {
  Timer? _debounceTimer;
  int _probeId = 0;
  Completer<void>? _probeCompleter;
  DateTime? _lastProbe;

  @override
  ConnectionState build() {
    ref.listen(
      userProvider.select((value) => value?.credentials.localUrl),
      (previous, next) {
        if (previous != next) {
          checkConnectivity(immediate: true);
        }
      },
    );

    ref.listen(
      activeServerRouteProfileProvider,
      (previous, next) {
        if (previous?.serverId != next?.serverId ||
            previous?.jellyfinRoutes.length != next?.jellyfinRoutes.length) {
          checkConnectivity(immediate: true);
        }
      },
    );

    final subscription = Connectivity().onConnectivityChanged.listen((results) {
      _handleHardwareChange(results);
    });

    ref.onDispose(() {
      _debounceTimer?.cancel();
      subscription.cancel();
      _probeId++;
      _resolveProbe();
    });

    checkConnectivity(immediate: true);

    return ConnectionState.mobile;
  }

  Future<void> checkConnectivity({
    bool immediate = false,
    bool forceSwitch = false,
    bool recoverPlaybackOnSwitch = false,
  }) async {
    final results = await Connectivity().checkConnectivity().catchError((_) => [ConnectivityResult.ethernet]);
    _handleHardwareChange(
      results,
      immediate: immediate,
      forceSwitch: forceSwitch,
      recoverPlaybackOnSwitch: recoverPlaybackOnSwitch,
    );
  }

  /// Triggered when an active stream fails or the user explicitly switches routes.
  Future<void> failoverAndRecoverPlayback() async {
    await checkConnectivity(
      immediate: true,
      forceSwitch: true,
      recoverPlaybackOnSwitch: true,
    );
    await waitForProbe();
  }

  Future<void> checkConnectivityThrottled() async {
    final lastProbe = _lastProbe;
    if (lastProbe != null && DateTime.now().difference(lastProbe) < const Duration(seconds: 30)) return;
    return checkConnectivity(immediate: true);
  }

  Future<void> waitForProbe() async => _probeCompleter?.future;

  void _handleHardwareChange(
    List<ConnectivityResult> results, {
    bool immediate = false,
    bool forceSwitch = false,
    bool recoverPlaybackOnSwitch = false,
  }) {
    final hardwareState = _parseHardwareState(results);

    if (hardwareState == ConnectionState.offline) {
      _debounceTimer?.cancel();
      _probeId++;
      _resolveProbe();
      _updateState(ConnectionState.offline, isLocal: false);
      return;
    }

    _queueProbe(
      hardwareState,
      immediate: immediate,
      forceSwitch: forceSwitch,
      recoverPlaybackOnSwitch: recoverPlaybackOnSwitch,
    );
  }

  void _queueProbe(
    ConnectionState candidateState, {
    bool immediate = false,
    bool forceSwitch = false,
    bool recoverPlaybackOnSwitch = false,
  }) {
    _debounceTimer?.cancel();
    final id = ++_probeId;
    _probeCompleter ??= Completer<void>();

    if (immediate) {
      unawaited(
        _probeReachability(
          id,
          candidateState,
          forceSwitch: forceSwitch,
          recoverPlaybackOnSwitch: recoverPlaybackOnSwitch,
        ),
      );
    } else {
      _debounceTimer = Timer(
        const Duration(milliseconds: 500),
        () => unawaited(
          _probeReachability(
            id,
            candidateState,
            forceSwitch: forceSwitch,
            recoverPlaybackOnSwitch: recoverPlaybackOnSwitch,
          ),
        ),
      );
    }
  }

  Future<void> _probeReachability(
    int id,
    ConnectionState candidateState, {
    bool forceSwitch = false,
    bool recoverPlaybackOnSwitch = false,
  }) async {
    _lastProbe = DateTime.now();
    try {
      final user = ref.read(userProvider);
      if (user == null) {
        ref.read(activeRouteUrlProvider.notifier).state = null;
        ref.read(activeRouteIdProvider.notifier).state = null;
        return;
      }

      final profile = ref.read(activeServerRouteProfileProvider);
      final expectedServerId = user.credentials.serverId;
      final previousUrl = ref.read(serverUrlProvider);

      final playbackUi = ref.read(mediaPlaybackProvider);
      final hasActiveOnlinePlayback = ref.read(playBackModel) != null &&
          playbackUi.state != VideoPlayerState.disposed &&
          (playbackUi.playing || playbackUi.buffering);

      if (profile != null && profile.orderedEnabledJellyfinRoutes.isNotEmpty) {
        final currentRouteId = ref.read(activeRouteIdProvider) ?? profile.activeJellyfinRouteId;
        final currentRoute = profile.routeById(currentRouteId);

        final selector = RouteSelector(
          hasLocalNetworkPermission: () async {
            final permission = await checkLocalNetworkPermission();
            return permission == LocalNetworkPermissionStatus.granted;
          },
          probeRoute: (route, timeout) => _probeRouteEndpoint(route, timeout),
        );

        final outcome = await selector.selectRoute(
          profile: profile,
          expectedServerId: expectedServerId,
          currentActiveRoute: currentRoute,
          isPlaybackActive: hasActiveOnlinePlayback,
          forceSwitch: forceSwitch,
        );

        if (_probeId != id) return;

        ref.read(lastRouteProbeAttemptsProvider.notifier).state = outcome.attempts;

        final selected = outcome.selected;
        if (selected != null) {
          final normalizedSelectedUrl = normalizeUrl(selected.baseUrl);
          ref.read(activeRouteUrlProvider.notifier).state = normalizedSelectedUrl;
          ref.read(activeRouteIdProvider.notifier).state = selected.id;
          _updateState(candidateState, isLocal: selected.kind == RouteKind.lan);

          final routeChanged = previousUrl != null &&
              previousUrl.isNotEmpty &&
              normalizeUrl(previousUrl) != normalizedSelectedUrl;
          if (hasActiveOnlinePlayback && (recoverPlaybackOnSwitch || routeChanged)) {
            unawaited(ref.read(playbackStreamRecoveryProvider).recoverActiveStream(force: recoverPlaybackOnSwitch));
          }
          return;
        }

        if (_probeId == id) {
          _updateState(ConnectionState.offline, isLocal: false);
        }
        return;
      }

      final localUrl = user.credentials.localUrl;
      if (localUrl != null && localUrl.isNotEmpty) {
        final permission = await checkLocalNetworkPermission();
        if (permission == LocalNetworkPermissionStatus.granted) {
          final localConnection = await fetchSystemInfoDynamic(normalizeUrl(localUrl));

          if (_probeId != id) return;

          if (localConnection != null && RouteSelector.matchesServerId(expectedServerId, localConnection.id)) {
            ref.read(activeRouteUrlProvider.notifier).state = normalizeUrl(localUrl);
            _updateState(candidateState, isLocal: true);
            return;
          }
        }
      }

      if (_probeId != id) return;

      final remoteUrl = user.credentials.url;
      if (remoteUrl.isNotEmpty) {
        final checkServer = await fetchSystemInfoDynamic(normalizeUrl(remoteUrl));

        if (_probeId != id) return;

        if (checkServer != null && RouteSelector.matchesServerId(expectedServerId, checkServer.id)) {
          ref.read(activeRouteUrlProvider.notifier).state = normalizeUrl(remoteUrl);
          _updateState(candidateState, isLocal: false);
          return;
        }
      }

      if (_probeId == id) {
        _updateState(ConnectionState.offline, isLocal: false);
      }
    } finally {
      if (_probeId == id) {
        _resolveProbe();
      }
    }
  }

  Future<RouteProbeResult> _probeRouteEndpoint(ServerRouteEndpoint route, Duration timeout) async {
    final normalized = normalizeUrl(route.baseUrl);
    if (normalized.isEmpty) {
      return const RouteProbeResult(reachable: false, error: 'empty_url');
    }
    final sw = Stopwatch()..start();
    final info = await fetchSystemInfoDynamic(normalized, timeout: timeout);
    sw.stop();
    if (info == null) {
      return RouteProbeResult(
        reachable: false,
        latencyMs: sw.elapsedMilliseconds,
        error: 'unreachable',
      );
    }
    return RouteProbeResult(
      reachable: true,
      serverId: info.id,
      latencyMs: sw.elapsedMilliseconds,
    );
  }

  void _updateState(ConnectionState newState, {required bool isLocal}) {
    ref.read(localConnectionAvailableProvider.notifier).state = isLocal;
    state = newState;
  }

  void _resolveProbe() {
    if (!(_probeCompleter?.isCompleted ?? true)) {
      _probeCompleter?.complete();
    }
    _probeCompleter = null;
  }

  ConnectionState _parseHardwareState(List<ConnectivityResult> results) {
    if (results.contains(ConnectivityResult.vpn)) return ConnectionState.vpn;
    if (results.contains(ConnectivityResult.ethernet)) return ConnectionState.ethernet;
    if (results.contains(ConnectivityResult.wifi)) return ConnectionState.wifi;
    if (results.contains(ConnectivityResult.mobile)) return ConnectionState.mobile;
    return ConnectionState.offline;
  }
}

Future<PublicSystemInfo?> fetchSystemInfoDynamic(
  String baseUrl, {
  Duration timeout = const Duration(seconds: 2),
}) async {
  if (baseUrl.isEmpty) return null;
  try {
    final uri = buildServerUriFromBase(baseUrl, pathSegments: const ['System', 'Info', 'Public']);
    if (uri == null) return null;

    final response = await http.get(uri).timeout(timeout);

    if (response.statusCode >= 200 && response.statusCode < 300) {
      return PublicSystemInfo.fromJson(jsonDecode(response.body));
    }
    return null;
  } catch (e) {
    log(LogRedactor.redactText(e.toString()));
    return null;
  }
}
