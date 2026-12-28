import 'package:flutter_test/flutter_test.dart';

import 'package:fladder/danmaku/services/danmu_endpoint_resolver.dart';

void main() {
  group('DanmuEndpointResolver', () {
    test(
      'auto-discovers same-origin /danmu-api on HTTPS and omits :9321 LAN port',
      () {
        final resolver = DanmuEndpointResolver();
        final candidates = resolver.resolveCandidates(
          jellyfinBaseUrl: 'https://jf.example.invalid/jellyfin',
        );

        expect(candidates, hasLength(1));
        expect(
          candidates.first.baseUrl,
          'https://jf.example.invalid/danmu-api',
        );
        expect(candidates.first.token, isNull);
        expect(
          candidates.first.origin,
          DanmuEndpointOrigin.autoSameOriginProxy,
        );
      },
    );

    test(
      'auto-discovers /danmu-api then :9321 on HTTP LAN/Tailscale Jellyfin URLs',
      () {
        final resolver = DanmuEndpointResolver();
        final candidates = resolver.resolveCandidates(
          jellyfinBaseUrl: 'http://192.168.1.10:8096',
          manualToken: 'tok123',
        );

        expect(candidates, hasLength(2));
        expect(candidates[0].baseUrl, 'http://192.168.1.10:8096/danmu-api');
        expect(candidates[0].token, isNull);
        expect(candidates[0].origin, DanmuEndpointOrigin.autoSameOriginProxy);

        expect(candidates[1].baseUrl, 'http://192.168.1.10:9321');
        expect(candidates[1].token, 'tok123');
        expect(candidates[1].origin, DanmuEndpointOrigin.autoSameHostPort);
      },
    );

    test(
      'keeps manual route first, caches auto-discovered endpoint, and respects TTL',
      () {
        var now = DateTime.utc(2026, 12, 28, 12, 0, 0);
        final resolver = DanmuEndpointResolver(
          cacheTtl: const Duration(minutes: 30),
          clock: () => now,
        );

        const discovered = DanmuEndpointCandidate(
          baseUrl: 'http://192.168.1.10:9321',
          origin: DanmuEndpointOrigin.autoSameHostPort,
        );
        resolver.recordWorkingEndpoint('http://192.168.1.10:8096', discovered);

        final cachedOrder = resolver.resolveCandidates(
          jellyfinBaseUrl: 'http://192.168.1.10:8096',
        );
        expect(cachedOrder.first.baseUrl, 'http://192.168.1.10:9321');

        final withManual = resolver.resolveCandidates(
          jellyfinBaseUrl: 'http://192.168.1.10:8096',
          manualBaseUrl: 'https://custom.example.invalid/',
          manualToken: 'secret',
        );
        expect(withManual.first.baseUrl, 'https://custom.example.invalid');
        expect(withManual.first.origin, DanmuEndpointOrigin.manual);
        expect(withManual.first.token, 'secret');

        // Advance past TTL -> cached auto endpoint expires.
        now = now.add(const Duration(minutes: 31));
        expect(resolver.getCachedFor('http://192.168.1.10:8096'), isNull);
      },
    );
  });
}
