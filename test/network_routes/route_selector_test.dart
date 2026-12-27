import 'package:flutter_test/flutter_test.dart';

import 'package:fladder/network_routes/models/server_route_profile.dart';
import 'package:fladder/network_routes/services/route_selector.dart';

void main() {
  const expectedServerId = '11111111-2222-3333-4444-555555555555';

  const profile = ServerRouteProfile(
    serverId: expectedServerId,
    serverName: 'HomeNAS',
    jellyfinRoutes: [
      ServerRouteEndpoint(
        id: 'lan',
        label: '家庭局域网',
        baseUrl: 'http://192.168.1.10:8096',
        kind: RouteKind.lan,
        priority: 0,
      ),
      ServerRouteEndpoint(
        id: 'ts',
        label: 'Tailscale',
        baseUrl: 'http://100.64.0.10:8096',
        kind: RouteKind.tailscale,
        priority: 1,
      ),
      ServerRouteEndpoint(
        id: 'lucky',
        label: '公网 Lucky',
        baseUrl: 'https://jf.example.invalid',
        kind: RouteKind.publicHttps,
        priority: 2,
      ),
    ],
    danmuApiRoutes: [
      DanmuApiRoute(
        id: 'dm_lan',
        label: 'LAN Danmu',
        baseUrl: 'http://192.168.1.10:9321',
        kind: RouteKind.lan,
        pairedJellyfinRouteId: 'lan',
        priority: 0,
      ),
      DanmuApiRoute(
        id: 'dm_ts',
        label: 'TS Danmu',
        baseUrl: 'http://100.64.0.10:9321',
        kind: RouteKind.tailscale,
        priority: 1,
      ),
      DanmuApiRoute(
        id: 'dm_lucky',
        label: 'Lucky Danmu',
        baseUrl: 'https://dm.example.invalid',
        kind: RouteKind.publicHttps,
        priority: 2,
      ),
    ],
  );

  group('RouteSelector', () {
    test(
      'selects highest-priority route whose ServerId matches (ignoring hyphen/case)',
      () async {
        final probedIds = <String>[];
        final selector = RouteSelector(
          hasLocalNetworkPermission: () async => true,
          probeRoute: (route, _) async {
            probedIds.add(route.id);
            if (route.id == 'lan') {
              return const RouteProbeResult(
                reachable: false,
                latencyMs: 800,
                error: 'timeout',
              );
            }
            return const RouteProbeResult(
              reachable: true,
              serverId: '11111111222233334444555555555555',
              latencyMs: 35,
            );
          },
        );

        final outcome = await selector.selectRoute(
          profile: profile,
          expectedServerId: expectedServerId,
        );

        expect(outcome.selected?.id, 'ts');
        expect(probedIds, ['lan', 'ts']);
        expect(outcome.attempts.last.serverIdMatched, isTrue);
      },
    );

    test(
      'rejects reachable candidate with mismatched ServerId on LAN and public routes',
      () async {
        final selector = RouteSelector(
          hasLocalNetworkPermission: () async => true,
          probeRoute: (route, _) async {
            if (route.id == 'lan') {
              // Someone else's Jellyfin on hotel Wi-Fi!
              return const RouteProbeResult(
                reachable: true,
                serverId: 'wrong-server-id',
                latencyMs: 12,
              );
            }
            if (route.id == 'ts') {
              return const RouteProbeResult(
                reachable: false,
                error: 'unreachable',
              );
            }
            return const RouteProbeResult(
              reachable: true,
              serverId: expectedServerId,
              latencyMs: 65,
            );
          },
        );

        final outcome = await selector.selectRoute(
          profile: profile,
          expectedServerId: expectedServerId,
        );

        expect(outcome.selected?.id, 'lucky');
        expect(outcome.attempts.first.error, 'server_id_mismatch');
        expect(outcome.attempts.first.success, isFalse);
      },
    );

    test(
      'skips LAN route cleanly when local network permission is denied',
      () async {
        final probedIds = <String>[];
        final selector = RouteSelector(
          hasLocalNetworkPermission: () async => false,
          probeRoute: (route, _) async {
            probedIds.add(route.id);
            return const RouteProbeResult(
              reachable: true,
              serverId: expectedServerId,
              latencyMs: 40,
            );
          },
        );

        final outcome = await selector.selectRoute(
          profile: profile,
          expectedServerId: expectedServerId,
        );

        expect(outcome.selected?.id, 'ts');
        expect(probedIds, ['ts']);
        expect(
          outcome.attempts.first.skippedReason,
          'local_network_permission_denied',
        );
      },
    );

    test(
      'preserves healthy active route during playback unless forced or broken',
      () async {
        final probedIds = <String>[];
        final selector = RouteSelector(
          hasLocalNetworkPermission: () async => true,
          probeRoute: (route, _) async {
            probedIds.add(route.id);
            return const RouteProbeResult(
              reachable: true,
              serverId: expectedServerId,
              latencyMs: 25,
            );
          },
        );

        final luckyRoute = profile.routeById('lucky');

        // Playback active & lucky still healthy -> stays on lucky without disrupting stream.
        final kept = await selector.selectRoute(
          profile: profile,
          expectedServerId: expectedServerId,
          currentActiveRoute: luckyRoute,
          isPlaybackActive: true,
          forceSwitch: false,
        );
        expect(kept.selected?.id, 'lucky');
        expect(kept.keptCurrentRoute, isTrue);
        expect(probedIds, ['lucky']);

        // Force switch -> probes by priority and picks LAN.
        probedIds.clear();
        final forced = await selector.selectRoute(
          profile: profile,
          expectedServerId: expectedServerId,
          currentActiveRoute: luckyRoute,
          isPlaybackActive: true,
          forceSwitch: true,
        );
        expect(forced.selected?.id, 'lan');
        expect(forced.keptCurrentRoute, isFalse);
        expect(probedIds, ['lan']);
      },
    );

    test(
      'resolves paired danmu-api route by explicit pair or matching RouteKind',
      () {
        expect(
          profile.resolveDanmuRouteFor(profile.routeById('lan'))?.id,
          'dm_lan',
        );
        expect(
          profile.resolveDanmuRouteFor(profile.routeById('ts'))?.id,
          'dm_ts',
        );
        expect(
          profile.resolveDanmuRouteFor(profile.routeById('lucky'))?.id,
          'dm_lucky',
        );
      },
    );
  });
}
