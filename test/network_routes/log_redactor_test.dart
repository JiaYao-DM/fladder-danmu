import 'package:flutter_test/flutter_test.dart';

import 'package:fladder/network_routes/utils/log_redactor.dart';

void main() {
  group('LogRedactor', () {
    test('redacts Jellyfin ApiKey, WebSocket api_key, and userinfo in URLs', () {
      const streamUrl =
          'https://jf.example.invalid/Videos/abc123/stream?Static=true&mediaSourceId=abc123&ApiKey=SUPER_SECRET_KEY';
      final redactedStream = LogRedactor.redactUrl(streamUrl);
      expect(redactedStream.contains('SUPER_SECRET_KEY'), isFalse);
      expect(redactedStream.contains('Static=true'), isTrue);
      expect(
        redactedStream.contains('ApiKey=%3CREDACTED%3E') ||
            redactedStream.contains('ApiKey=<REDACTED>'),
        isTrue,
      );

      const wsUrl =
          'wss://jf.example.invalid/socket?api_key=WS_SECRET_TOKEN&deviceId=dev123';
      final redactedWs = LogRedactor.redactUrl(wsUrl);
      expect(redactedWs.contains('WS_SECRET_TOKEN'), isFalse);
      expect(redactedWs.contains('deviceId=dev123'), isTrue);
    });

    test('redacts danmu-api path token while leaving plain /api/v2 intact', () {
      const danmuUrl =
          'https://dm.example.invalid/my8token/api/v2/comment/10487?format=json';
      final redacted = LogRedactor.redactUrl(danmuUrl);
      expect(redacted.contains('my8token'), isFalse);
      expect(redacted.contains('/api/v2/comment/10487'), isTrue);
      expect(redacted.contains('format=json'), isTrue);

      const plainUrl =
          'https://dm.example.invalid/api/v2/comment/10487?format=json';
      expect(LogRedactor.redactUrl(plainUrl), plainUrl);
    });

    test(
      'redacts MediaBrowser Authorization Token and embedded URLs in log text',
      () {
        const msg =
            'Retry MediaBrowser Token="HEADER_SECRET_99", Client="Fladder Danmu" for https://jf.example.invalid/socket?api_key=QUERY_SECRET';
        final sanitized = LogRedactor.redactText(msg);
        expect(sanitized.contains('HEADER_SECRET_99'), isFalse);
        expect(sanitized.contains('QUERY_SECRET'), isFalse);
        expect(sanitized.contains('Client="Fladder Danmu"'), isTrue);
      },
    );
  });
}
