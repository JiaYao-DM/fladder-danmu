import 'package:flutter_test/flutter_test.dart';

import 'package:fladder/jellyfin/jellyfin_open_api.enums.swagger.dart';
import 'package:fladder/syncplay/models/syncplay_messages.dart';
import 'package:fladder/syncplay/parsers/syncplay_message_parser.dart';

void main() {
  group('SyncPlayMessageParser', () {
    test(
      'parses raw GroupJoined payload without losing fields to empty generated GroupUpdate stub',
      () {
        final raw = <String, dynamic>{
          'GroupId': 'grp-001',
          'Type': 'GroupJoined',
          'Data': {
            'GroupId': 'grp-001',
            'GroupName': '周末一起看',
            'State': 'Waiting',
            'Participants': ['Alice', 'Bob'],
            'LastUpdatedAt': '2026-12-27T12:00:00.000Z',
          },
        };

        final event = SyncPlayMessageParser.parseGroupUpdate(raw);
        expect(event, isA<SyncPlayGroupJoinedEvent>());
        final joined = event! as SyncPlayGroupJoinedEvent;
        expect(joined.groupId, 'grp-001');
        expect(joined.groupName, '周末一起看');
        expect(joined.state, GroupStateType.waiting);
        expect(joined.participants, ['Alice', 'Bob']);
      },
    );

    test(
      'parses PlayQueue distinguishing ItemId vs PlaylistItemId including duplicate media items',
      () {
        final raw = <String, dynamic>{
          'GroupId': 'grp-001',
          'Type': 'PlayQueue',
          'Data': {
            'Reason': 'NewPlaylist',
            'LastUpdate': '2026-12-27T12:01:00.000Z',
            'Playlist': [
              {'ItemId': 'media-A', 'PlaylistItemId': 'pl-1'},
              {'ItemId': 'media-A', 'PlaylistItemId': 'pl-2'},
            ],
            'PlayingItemIndex': 1,
            'StartPositionTicks': 600_000_000,
            'IsPlaying': true,
          },
        };

        final event = SyncPlayMessageParser.parseGroupUpdate(raw);
        expect(event, isA<SyncPlayPlayQueueEvent>());
        final pq = event! as SyncPlayPlayQueueEvent;
        expect(pq.playlist, hasLength(2));
        expect(pq.playlist[0].itemId, 'media-A');
        expect(pq.playlist[0].playlistItemId, 'pl-1');
        expect(pq.currentItem?.playlistItemId, 'pl-2');
        expect(pq.startPositionTicks, 600_000_000);
        expect(pq.isPlaying, isTrue);
      },
    );

    test(
      'parses StateUpdate, UserJoined, UserLeft, and error/leave lifecycle types',
      () {
        expect(
          SyncPlayMessageParser.parseGroupUpdate({
            'GroupId': 'g',
            'Type': 'StateUpdate',
            'Data': {'State': 'Playing', 'Reason': 'Ready'},
          }),
          isA<SyncPlayStateUpdateEvent>().having(
            (e) => e.state,
            'state',
            GroupStateType.playing,
          ),
        );
        expect(
          SyncPlayMessageParser.parseGroupUpdate({
            'GroupId': 'g',
            'Type': 'UserJoined',
            'Data': 'Bob',
          }),
          isA<SyncPlayUserJoinedEvent>().having(
            (e) => e.username,
            'username',
            'Bob',
          ),
        );
        expect(
          SyncPlayMessageParser.parseGroupUpdate({
            'GroupId': 'g',
            'Type': 'UserLeft',
            'Data': 'Bob',
          }),
          isA<SyncPlayUserLeftEvent>().having(
            (e) => e.username,
            'username',
            'Bob',
          ),
        );
        expect(
          SyncPlayMessageParser.parseGroupUpdate({
            'GroupId': 'g',
            'Type': 'GroupLeft',
          }),
          isA<SyncPlayGroupLeftEvent>(),
        );
        expect(
          SyncPlayMessageParser.parseGroupUpdate({
            'GroupId': 'g',
            'Type': 'NotInGroup',
          }),
          isA<SyncPlayNotInGroupEvent>(),
        );
        expect(
          SyncPlayMessageParser.parseGroupUpdate({
            'GroupId': 'g',
            'Type': 'GroupDoesNotExist',
          }),
          isA<SyncPlayGroupDoesNotExistEvent>(),
        );
        expect(
          SyncPlayMessageParser.parseGroupUpdate({
            'GroupId': 'g',
            'Type': 'LibraryAccessDenied',
          }),
          isA<SyncPlayLibraryAccessDeniedEvent>(),
        );
      },
    );

    test('parses SyncPlayCommand with When, PositionTicks, and EmittedAt', () {
      final cmd = SyncPlayMessageParser.parseCommand({
        'GroupId': 'grp-001',
        'PlaylistItemId': 'pl-2',
        'When': '2026-12-27T12:05:00.000Z',
        'PositionTicks': 300_000_000,
        'Command': 'Unpause',
        'EmittedAt': '2026-12-27T12:04:59.500Z',
      });
      expect(cmd, isNotNull);
      expect(cmd!.command, SendCommandType.unpause);
      expect(cmd.playlistItemId, 'pl-2');
      expect(cmd.positionTicks, 300_000_000);
      expect(cmd.emittedAtUtc, DateTime.utc(2026, 12, 27, 12, 4, 59, 500));
    });
  });
}
