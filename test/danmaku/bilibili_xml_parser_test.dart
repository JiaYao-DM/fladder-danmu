import 'package:flutter_test/flutter_test.dart';

import 'package:fladder/danmaku/models/danmaku_comment.dart';
import 'package:fladder/danmaku/parsers/bilibili_xml_parser.dart';
import 'package:fladder/danmaku/parsers/danmu_api_parser.dart';

void main() {
  group('BilibiliXmlParser', () {
    test(
      'parses scroll/top/bottom comments, colors, entities, control chars, and skips malformed nodes',
      () {
        const sampleXml = '''<?xml version="1.0" encoding="utf-8"?>
<i>
  <chatid>12345</chatid>
  <d p="12.50,5,25,16711680,1700000000,0,userA,1001,10">Top Red &amp; &lt;Test&gt;</d>
  <d p="3.20,1,25,16777215,1700000001,0,userB,1002,10">First\x07Scroll</d>
  <d p="8.00,4,25,65280,1700000002,0,userC,1003,10">Bottom Green</d>
  <d p="bad,1,25,16777215">Should Skip Bad Time</d>
  <d p="9.00,7,25,16777215">Skip Special Mode 7</d>
  <d p="9.50,1,25,16777215">   </d>
</i>''';

        final list = BilibiliXmlParser.parse(sampleXml);
        expect(list, hasLength(3));
        expect(list[0].timeSec, closeTo(3.2, 0.001));
        expect(list[0].mode, DanmakuMode.scroll);
        expect(list[0].color, 0xFFFFFF);
        expect(list[0].text, 'FirstScroll');
        expect(list[0].userHash, 'userB');

        expect(list[1].timeSec, closeTo(8.0, 0.001));
        expect(list[1].mode, DanmakuMode.bottom);
        expect(list[1].color, 0x00FF00);
        expect(list[1].isColorful, isTrue);

        expect(list[2].timeSec, closeTo(12.5, 0.001));
        expect(list[2].mode, DanmakuMode.top);
        expect(list[2].color, 0xFF0000);
        expect(list[2].text, 'Top Red & <Test>');
      },
    );

    test(
      'enforces maxBytes, maxTextLength, and even downsampling over maxComments',
      () {
        expect(
          () => BilibiliXmlParser.parse(
            '<i><d p="1.0,1,25,16777215">hello</d></i>',
            maxBytes: 10,
          ),
          throwsA(isA<DanmakuParseException>()),
        );

        final longText = 'A' * 50;
        final truncated = BilibiliXmlParser.parse(
          '<i><d p="1.0,1,25,16777215">$longText</d></i>',
          maxTextLength: 20,
        );
        expect(truncated.single.text.length, 21); // 20 chars + ellipsis

        final buffer = StringBuffer('<i>');
        for (var i = 0; i < 100; i++) {
          buffer.write('<d p="${i.toDouble()},1,25,16777215">c$i</d>');
        }
        buffer.write('</i>');
        final sampled = BilibiliXmlParser.parse(
          buffer.toString(),
          maxComments: 25,
        );
        expect(sampled, hasLength(25));
        expect(sampled.first.timeSec, 0.0);
        expect(sampled.last.timeSec, greaterThanOrEqualTo(90.0));
      },
    );
  });

  group('DanmuApiParser', () {
    test(
      'parses live danmu-api match, search/episodes, and comment JSON formats',
      () {
        const matchBody = '''
      {
        "errorCode": 0,
        "success": true,
        "errorMessage": "",
        "isMatched": true,
        "matches": [
          {
            "episodeId": 10487,
            "animeId": 226037,
            "animeTitle": "庆余年第二季(2024)【电视剧】from 360",
            "episodeTitle": "【qq】 第1集",
            "shift": 0
          }
        ]
      }''';
        final matches = DanmuApiParser.parseMatchResponse(matchBody);
        expect(matches, hasLength(1));
        expect(matches.first.episodeId, 10487);
        expect(matches.first.sourcePlatform, 'qq');

        const searchBody = '''
      {
        "success": true,
        "animes": [
          {
            "animeId": 226037,
            "animeTitle": "庆余年第二季(2024)",
            "episodes": [
              {"episodeId": 10487, "episodeTitle": "【qq】 第1集"},
              {"episodeId": 10488, "episodeTitle": "【qq】 第2集"}
            ]
          }
        ]
      }''';
        final search = DanmuApiParser.parseSearchEpisodesResponse(searchBody);
        expect(search.map((e) => e.episodeId).toList(), [10487, 10488]);

        const commentBody = '''
      {
        "count": 2,
        "comments": [
          {"cid": 2, "p": "15.50,5,16776960,[qq]", "m": "前方高能"},
          {"cid": 1, "p": "0.00,1,16777215,[qq]", "m": "五竹"}
        ]
      }''';
        final comments = DanmuApiParser.parseComments(commentBody);
        expect(comments, hasLength(2));
        expect(comments[0].text, '五竹');
        expect(comments[0].timeSec, 0.0);
        expect(comments[0].sourceTag, '[qq]');
        expect(comments[1].text, '前方高能');
        expect(comments[1].mode, DanmakuMode.top);
        expect(comments[1].color, 0xFFFF00);
      },
    );
  });
}
