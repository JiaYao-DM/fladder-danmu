import 'package:flutter_test/flutter_test.dart';

import 'package:fladder/danmaku/models/danmaku_comment.dart';
import 'package:fladder/danmaku/services/danmaku_smart_matcher.dart';

void main() {
  group('DanmakuSmartMatcher', () {
    test(
      'builds movie match candidates WITH year first and WITHOUT year second for re-releases',
      () {
        const query = DanmakuMediaQuery(
          title: '哈利·波特与魔法石',
          originalTitle: "Harry Potter and the Philosopher's Stone",
          yearAired: 2001,
          isMovie: true,
        );

        final fileNames = DanmakuSmartMatcher.buildMatchFileNameCandidates(
          query,
        );
        expect(fileNames, [
          '哈利·波特与魔法石 (2001).mkv',
          '哈利·波特与魔法石.mkv',
          '哈利波特与魔法石.mkv',
          "Harry Potter and the Philosopher's Stone.mkv",
        ]);
      },
    );

    test(
      'ranks Harry Potter feature film above 20th-anniversary special despite re-release year 2020',
      () {
        const query = DanmakuMediaQuery(
          title: '哈利·波特与魔法石',
          originalTitle: "Harry Potter and the Sorcerer's Stone",
          yearAired: 2001,
          isMovie: true,
        );

        const candidates = <DanmakuMatchCandidate>[
          DanmakuMatchCandidate(
            episodeId: 10690,
            animeId: 257168,
            animeTitle: '哈利·波特20周年：回到霍格沃茨(2022)【电影】from 360',
            episodeTitle: '【youku】 哈利·波特20周年：回到霍格沃茨(2022)',
            sourcePlatform: 'youku',
          ),
          DanmakuMatchCandidate(
            episodeId: 10678,
            animeId: 249414,
            animeTitle: '哈利·波特与魔法石(2020)【电影】from 360',
            episodeTitle: '【youku】 哈利·波特与魔法石(2020)',
            sourcePlatform: 'youku',
          ),
          DanmakuMatchCandidate(
            episodeId: 10677,
            animeId: 249414,
            animeTitle: '哈利·波特与魔法石(2020)【电影】from 360',
            episodeTitle: '【bilibili1】 哈利·波特与魔法石(2020)',
            sourcePlatform: 'bilibili1',
          ),
        ];

        final ranked = DanmakuSmartMatcher.rankCandidates(candidates, query);
        expect(ranked, isNotEmpty);
        expect(
          ranked.first.candidate.episodeId,
          10677,
        ); // Bilibili feature film
        expect(ranked[1].candidate.episodeId, 10678); // Youku feature film
        expect(
          ranked.any((r) => r.candidate.episodeId == 10690),
          isFalse,
        ); // Special excluded
      },
    );

    test(
      'selects overseas aiyifan/renren sources when domestic platforms are absent',
      () {
        const query = DanmakuMediaQuery(
          title: '哈利·波特',
          originalTitle: 'Harry Potter',
          seriesName: '哈利·波特',
          season: 1,
          episode: 3,
          yearAired: 2026,
          isMovie: false,
        );

        const candidates = <DanmakuMatchCandidate>[
          DanmakuMatchCandidate(
            episodeId: 9001,
            animeId: 500,
            animeTitle: '哈利波特 第一季(2026) from aiyifan',
            episodeTitle: '【aiyifan】 第01集',
            sourcePlatform: 'aiyifan',
          ),
          DanmakuMatchCandidate(
            episodeId: 9003,
            animeId: 500,
            animeTitle: '哈利波特 第一季(2026) from aiyifan',
            episodeTitle: '【aiyifan】 第03集',
            sourcePlatform: 'aiyifan',
          ),
          DanmakuMatchCandidate(
            episodeId: 9103,
            animeId: 501,
            animeTitle: '哈利波特 第一季(2026) from renren',
            episodeTitle: '【renren】 EP03',
            sourcePlatform: 'renren',
          ),
        ];

        final ranked = DanmakuSmartMatcher.rankCandidates(candidates, query);
        expect(ranked, hasLength(2));
        expect(ranked.first.candidate.episodeId, 9003); // aiyifan ep 3
        expect(ranked[1].candidate.episodeId, 9103); // renren ep 3
        expect(ranked.any((r) => r.candidate.episodeId == 9001), isFalse);
      },
    );

    test('rejects unrelated candidates and wrong episode numbers cleanly', () {
      const query = DanmakuMediaQuery(
        title: '第5集',
        seriesName: '三体',
        season: 1,
        episode: 5,
        isMovie: false,
      );

      const candidates = <DanmakuMatchCandidate>[
        DanmakuMatchCandidate(
          episodeId: 1,
          animeId: 10,
          animeTitle: '三体(2023) from 360',
          episodeTitle: '【qq】 第1集',
          sourcePlatform: 'qq',
        ),
        DanmakuMatchCandidate(
          episodeId: 2,
          animeId: 20,
          animeTitle: '完全无关的剧(2023) from 360',
          episodeTitle: '【qq】 第5集',
          sourcePlatform: 'qq',
        ),
      ];

      final ranked = DanmakuSmartMatcher.rankCandidates(candidates, query);
      expect(ranked, isEmpty);
    });
  });
}
