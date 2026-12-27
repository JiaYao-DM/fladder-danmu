import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:fladder/danmaku/models/danmaku_settings.dart';
import 'package:fladder/network_routes/models/server_route_profile.dart';
import 'package:fladder/network_routes/services/config_share_codec.dart';
import 'package:fladder/network_routes/services/secure_token_store.dart';

void main() {
  const sampleBundle = ShareableConfigBundle(
    serverId: 'server-abc-123',
    serverName: 'Family Jellyfin',
    jellyfinRoutes: [
      ServerRouteEndpoint(
        id: 'lan',
        label: '家庭局域网',
        baseUrl: 'http://192.168.1.10:8096',
        kind: RouteKind.lan,
        priority: 0,
      ),
      ServerRouteEndpoint(
        id: 'lucky',
        label: '公网 Lucky',
        baseUrl: 'https://jf.example.invalid',
        kind: RouteKind.publicHttps,
        priority: 1,
      ),
    ],
    danmuApiRoutes: [
      DanmuApiRoute(
        id: 'dm_lucky',
        label: 'Lucky Danmu',
        baseUrl: 'https://dm.example.invalid',
        kind: RouteKind.publicHttps,
        priority: 0,
      ),
    ],
    danmakuPreferences: {
      'opacity': 0.8,
      'fontSize': 20,
      'password': 'should-be-stripped',
      'jellyfinToken': 'must-never-export',
    },
    danmuApiToken: 'secret-danmu-8899',
  );

  group('ConfigShareCodec', () {
    test(
      'plaintext share code ALWAYS strips danmuApiToken and forbidden credential keys',
      () async {
        final code = ConfigShareCodec.encodePlain(sampleBundle);
        expect(code.startsWith(ConfigShareCodec.plainPrefix), isTrue);
        expect(ConfigShareCodec.isEncryptedCode(code), isFalse);

        // Verify raw payload contains no secrets whatsoever.
        final rawJson = utf8.decode(
          base64Url.decode(
            base64Url.normalize(
              code.substring(ConfigShareCodec.plainPrefix.length),
            ),
          ),
        );
        expect(rawJson.contains('secret-danmu-8899'), isFalse);
        expect(rawJson.contains('should-be-stripped'), isFalse);
        expect(rawJson.contains('must-never-export'), isFalse);

        final decoded = await ConfigShareCodec.decode(code);
        expect(decoded.serverId, 'server-abc-123');
        expect(decoded.jellyfinRoutes, hasLength(2));
        expect(decoded.danmuApiRoutes, hasLength(1));
        expect(decoded.danmuApiToken, isNull);
        expect(decoded.danmakuPreferences, {'opacity': 0.8, 'fontSize': 20});
      },
    );

    test(
      'encrypted share code uses AES-256-GCM + PBKDF2 and preserves danmuApiToken',
      () async {
        final code = await ConfigShareCodec.encodeEncrypted(
          sampleBundle,
          passphrase: 'correct-horse-99',
          pbkdf2Iterations: 12000,
        );
        expect(code.startsWith(ConfigShareCodec.encryptedPrefix), isTrue);
        expect(ConfigShareCodec.isEncryptedCode(code), isTrue);
        expect(code.contains('secret-danmu-8899'), isFalse);

        final decoded = await ConfigShareCodec.decode(
          code,
          passphrase: 'correct-horse-99',
        );
        expect(decoded.serverId, 'server-abc-123');
        expect(decoded.danmuApiToken, 'secret-danmu-8899');
        expect(
          decoded.jellyfinRoutes.first.baseUrl,
          'http://192.168.1.10:8096',
        );
        expect(decoded.danmakuPreferences, {'opacity': 0.8, 'fontSize': 20});
      },
    );

    test(
      'rejects wrong passphrase, tampered payload, and weak passphrase',
      () async {
        await expectLater(
          () =>
              ConfigShareCodec.encodeEncrypted(sampleBundle, passphrase: '123'),
          throwsA(isA<ConfigShareFormatException>()),
        );

        final code = await ConfigShareCodec.encodeEncrypted(
          sampleBundle,
          passphrase: 'strong-pass-123',
          pbkdf2Iterations: 12000,
        );

        await expectLater(
          () => ConfigShareCodec.decode(code, passphrase: 'wrong-pass-123'),
          throwsA(isA<ConfigShareFormatException>()),
        );

        // Tamper one character in the encoded envelope.
        final rawEnv =
            jsonDecode(
                  utf8.decode(
                    base64Url.decode(
                      base64Url.normalize(
                        code.substring(ConfigShareCodec.encryptedPrefix.length),
                      ),
                    ),
                  ),
                )
                as Map<String, dynamic>;
        final ctBytes = base64Url.decode(
          base64Url.normalize(rawEnv['ct'] as String),
        );
        ctBytes[0] ^= 0xFF;
        rawEnv['ct'] = base64UrlEncode(ctBytes);
        final tampered =
            '${ConfigShareCodec.encryptedPrefix}${base64UrlEncode(utf8.encode(jsonEncode(rawEnv)))}';

        await expectLater(
          () =>
              ConfigShareCodec.decode(tampered, passphrase: 'strong-pass-123'),
          throwsA(isA<ConfigShareFormatException>()),
        );
      },
    );

    test(
      'InMemorySecureTokenStore isolates read/write/delete per serverId',
      () async {
        final store = InMemorySecureTokenStore();
        expect(await store.readDanmuToken('s1'), isNull);
        await store.writeDanmuToken('s1', 'tok-1234');
        expect(await store.readDanmuToken('s1'), 'tok-1234');
        expect(await store.readDanmuToken('s2'), isNull);
        await store.deleteDanmuToken('s1');
        expect(await store.readDanmuToken('s1'), isNull);
      },
    );

    test(
      'DanmakuSettings shareable preferences round-trip preserves local filters and offsets',
      () async {
        const exportedSettings = DanmakuSettings(
          enabled: true,
          fontSize: 22.0,
          opacity: 0.72,
          displayArea: 0.5,
          bottomSubtitleAvoidanceRatio: 0.18,
          scrollDurationSec: 9.5,
          strokeWidth: 2.0,
          preventOverlap: false,
          hideTop: true,
          maxPerSecond: 12,
          blockedKeywords: ['private-filter'],
          itemOffsetsMs: {'item-secret': 2500},
        );

        final bundle = ShareableConfigBundle(
          serverId: 'server-abc-123',
          danmakuPreferences: exportedSettings.toShareablePreferences(),
        );
        final code = ConfigShareCodec.encodePlain(bundle);
        final decoded = await ConfigShareCodec.decode(code);

        expect(
          decoded.danmakuPreferences.containsKey('blockedKeywords'),
          isFalse,
        );
        expect(
          decoded.danmakuPreferences.containsKey('itemOffsetsMs'),
          isFalse,
        );

        const recipientLocal = DanmakuSettings(
          fontSize: 16.0,
          blockedKeywords: ['keep-my-filter'],
          itemOffsetsMs: {'local-ep': -1000},
        );
        final merged = recipientLocal.applyShareablePreferences(
          decoded.danmakuPreferences,
        );
        expect(merged.fontSize, 22.0);
        expect(merged.opacity, 0.72);
        expect(merged.displayArea, 0.5);
        expect(merged.bottomSubtitleAvoidanceRatio, 0.18);
        expect(merged.scrollDurationSec, 9.5);
        expect(merged.strokeWidth, 2.0);
        expect(merged.preventOverlap, isFalse);
        expect(merged.hideTop, isTrue);
        expect(merged.maxPerSecond, 12);
        expect(merged.blockedKeywords, ['keep-my-filter']);
        expect(merged.itemOffsetsMs, {'local-ep': -1000});
      },
    );
  });
}
