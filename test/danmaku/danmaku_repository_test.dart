import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fladder/danmaku/models/danmaku_comment.dart';
import 'package:fladder/danmaku/services/danmaku_repository.dart';

void main() {
  const sampleXml =
      '<?xml version="1.0"?><i><d p="5.0,1,25,16777215,0,0,u1,1,10">本地弹幕</d></i>';
  const matchJson =
      '{"errorCode":0,"success":true,"isMatched":true,"matches":[{"episodeId":10487,"animeId":226037,"animeTitle":"庆余年","episodeTitle":"【qq】 第1集","shift":0}]}';
  const commentJson =
      '{"count":1,"comments":[{"cid":1,"p":"3.50,1,16777215,[qq]","m":"聚合源弹幕"}]}';

  DanmakuLookupRequest makeRequest({
    String itemId = 'item-1',
    DanmakuManualOverride? override,
    Duration localTimeout = const Duration(seconds: 4),
  }) {
    return DanmakuLookupRequest(
      serverId: 'srv-1',
      itemId: itemId,
      fileNameForMatch: '庆余年 S01E01.mkv',
      jellyfinBaseUrl: 'http://192.168.1.10:8096',
      jellyfinHeaders: const {'authorization': 'MediaBrowser Token="t"'},
      danmuApiBaseUrl: 'https://danmu.example.invalid',
      danmuApiToken: 'tok88888',
      manualOverride: override,
      localTimeout: localTimeout,
      useIsolateParsing: false,
    );
  }

  group('DanmakuRepository', () {
    test(
      'short-circuits danmu-api on local Jellyfin XML hit and serves subsequent calls from cache',
      () async {
        final visitedPaths = <String>[];
        final repo = DanmakuRepository(
          clientFactory: () => MockClient((req) async {
            visitedPaths.add('${req.method} ${req.url.path}');
            if (req.url.path == '/api/danmu/item-1/raw') {
              return http.Response.bytes(utf8.encode(sampleXml), 200);
            }
            return http.Response('unexpected', 500);
          }),
        );

        final first = await repo.loadTrack(makeRequest());
        expect(first.source, DanmakuSourceType.localXml);
        expect(first.comments.single.text, '本地弹幕');
        expect(visitedPaths, ['GET /api/danmu/item-1/raw']);

        final second = await repo.loadTrack(makeRequest());
        expect(second.source, DanmakuSourceType.cache);
        expect(second.comments.single.text, '本地弹幕');
        expect(visitedPaths, ['GET /api/danmu/item-1/raw']);
      },
    );

    test(
      'falls back to danmu-api POST /match and GET /comment with token on local 404',
      () async {
        final visited = <String>[];
        String? postedFileName;

        final repo = DanmakuRepository(
          clientFactory: () => MockClient((req) async {
            visited.add('${req.method} ${req.url.path}');
            if (req.url.path == '/api/danmu/item-2/raw') {
              return http.Response('not found', 404);
            }
            if (req.method == 'POST' &&
                req.url.path == '/tok88888/api/v2/match') {
              final body = jsonDecode(req.body) as Map<String, dynamic>;
              postedFileName = body['fileName'] as String?;
              return http.Response.bytes(utf8.encode(matchJson), 200);
            }
            if (req.method == 'GET' &&
                req.url.path == '/tok88888/api/v2/comment/10487') {
              return http.Response.bytes(utf8.encode(commentJson), 200);
            }
            return http.Response('unexpected', 404);
          }),
        );

        final track = await repo.loadTrack(makeRequest(itemId: 'item-2'));
        expect(track.source, DanmakuSourceType.danmuApi);
        expect(track.matchedEpisodeId, 10487);
        expect(track.comments.single.text, '聚合源弹幕');
        expect(postedFileName, '庆余年 S01E01.mkv');
        expect(visited, [
          'GET /api/danmu/item-2/raw',
          'POST /tok88888/api/v2/match',
          'GET /tok88888/api/v2/comment/10487',
        ]);
      },
    );

    test('classifies HTTP 429 rate-limit clearly without throwing', () async {
      final repo = DanmakuRepository(
        clientFactory: () => MockClient((req) async {
          if (req.url.path.endsWith('/raw')) return http.Response('', 404);
          return http.Response('Too Many Requests', 429);
        }),
      );

      final track = await repo.loadTrack(makeRequest(itemId: 'item-429'));
      expect(track.hasComments, isFalse);
      expect(track.errorKind, DanmakuErrorKind.rateLimited);
    });

    test(
      'invalidates stale manual override on 404 and automatically falls back to match',
      () async {
        DanmakuManualOverride? invalidated;
        final repo = DanmakuRepository(
          clientFactory: () => MockClient((req) async {
            if (req.url.path == '/tok88888/api/v2/comment/99999') {
              return http.Response('expired mapping', 404);
            }
            if (req.url.path == '/api/danmu/item-3/raw') {
              return http.Response('', 404);
            }
            if (req.url.path == '/tok88888/api/v2/match') {
              return http.Response.bytes(utf8.encode(matchJson), 200);
            }
            if (req.url.path == '/tok88888/api/v2/comment/10487') {
              return http.Response.bytes(utf8.encode(commentJson), 200);
            }
            return http.Response('not found', 404);
          }),
        );

        const staleOverride = DanmakuManualOverride(
          serverId: 'srv-1',
          itemId: 'item-3',
          episodeId: 99999,
          animeId: 1,
          animeTitle: 'Old',
          episodeTitle: 'EP1',
          updatedAtIso: '2026-12-27T00:00:00Z',
        );

        final track = await repo.loadTrack(
          makeRequest(itemId: 'item-3', override: staleOverride),
          onStaleOverride: (o) async => invalidated = o,
        );

        expect(invalidated?.episodeId, 99999);
        expect(track.source, DanmakuSourceType.danmuApi);
        expect(track.matchedEpisodeId, 10487);
      },
    );

    test(
      'respects cancellation token and never writes cancelled request to cache',
      () async {
        final gate = Completer<void>();
        final token = DanmakuCancellationToken();
        final repo = DanmakuRepository(
          clientFactory: () => MockClient((req) async {
            await gate.future;
            return http.Response.bytes(utf8.encode(sampleXml), 200);
          }),
        );

        final future = repo.loadTrack(
          makeRequest(itemId: 'item-cancel'),
          cancelToken: token,
        );
        token.cancel();
        gate.complete();

        final track = await future;
        expect(track.hasComments, isFalse);
      },
    );
  });
}
