import 'package:flutter_test/flutter_test.dart';

import 'package:fladder/jellyfin/jellyfin_open_api.swagger.dart';
import 'package:fladder/playback_core/playback_command_coordinator.dart';
import 'package:fladder/playback_core/playback_timeline.dart';
import 'package:fladder/syncplay/models/syncplay_messages.dart';
import 'package:fladder/syncplay/models/syncplay_state.dart';
import 'package:fladder/syncplay/providers/syncplay_provider.dart';
import 'package:fladder/syncplay/services/syncplay_transport.dart';

class _FakeSyncPlayTransport implements SyncPlayTransport {
  final List<String> calls = [];
  List<GroupInfoDto> groupsToReturn = const [];
  DateTime serverUtcNow = DateTime.utc(2026, 12, 27, 12, 0, 0);
  int? lastPingMs;
  String? lastReadyPlaylistItemId;
  String? lastBufferingPlaylistItemId;
  int? lastSeekTicks;

  @override
  Future<UtcTimeResponse?> getUtcTime() async {
    calls.add('getUtcTime');
    return UtcTimeResponse(
      requestReceptionTime: serverUtcNow,
      responseTransmissionTime: serverUtcNow,
    );
  }

  @override
  Future<void> ping(int oneWayLatencyMs) async {
    calls.add('ping:$oneWayLatencyMs');
    lastPingMs = oneWayLatencyMs;
  }

  @override
  Future<List<GroupInfoDto>> listGroups() async {
    calls.add('listGroups');
    return groupsToReturn;
  }

  @override
  Future<GroupInfoDto?> createGroup(String groupName) async {
    calls.add('createGroup:$groupName');
    return GroupInfoDto(
      groupId: 'grp-1',
      groupName: groupName,
      state: GroupStateType.idle,
      participants: const ['Alice'],
    );
  }

  @override
  Future<bool> joinGroup(String groupId) async {
    calls.add('joinGroup:$groupId');
    return true;
  }

  @override
  Future<void> leaveGroup() async => calls.add('leaveGroup');

  @override
  Future<void> pause() async => calls.add('pause');

  @override
  Future<void> unpause() async => calls.add('unpause');

  @override
  Future<void> stop() async => calls.add('stop');

  @override
  Future<void> seek(int positionTicks) async {
    calls.add('seek:$positionTicks');
    lastSeekTicks = positionTicks;
  }

  @override
  Future<void> setNewQueue({
    required List<String> playingQueue,
    int playingItemPosition = 0,
    int startPositionTicks = 0,
  }) async {
    calls.add('setNewQueue:${playingQueue.join(",")}');
  }

  @override
  Future<void> nextItem(String playlistItemId) async =>
      calls.add('nextItem:$playlistItemId');

  @override
  Future<void> previousItem(String playlistItemId) async =>
      calls.add('previousItem:$playlistItemId');

  @override
  Future<void> reportBuffering({
    required DateTime whenUtc,
    required int positionTicks,
    required bool isPlaying,
    required String playlistItemId,
  }) async {
    calls.add('buffering:$playlistItemId:$positionTicks:$isPlaying');
    lastBufferingPlaylistItemId = playlistItemId;
  }

  @override
  Future<void> reportReady({
    required DateTime whenUtc,
    required int positionTicks,
    required bool isPlaying,
    required String playlistItemId,
  }) async {
    calls.add('ready:$playlistItemId:$positionTicks:$isPlaying');
    lastReadyPlaylistItemId = playlistItemId;
  }
}

void main() {
  group('SyncPlayController state machine', () {
    late _FakeSyncPlayTransport transport;
    late PlaybackCommandCoordinator coordinator;
    late List<String> playerActions;
    late SyncPlayState latestState;
    late SyncPlayController controller;
    var nowUtc = DateTime.utc(2026, 12, 27, 12, 0, 0);
    String? currentMediaId;
    var currentPos = Duration.zero;
    var playing = false;

    setUp(() {
      transport = _FakeSyncPlayTransport()..serverUtcNow = nowUtc;
      coordinator = PlaybackCommandCoordinator();
      playerActions = [];
      latestState = const SyncPlayState();
      currentMediaId = null;
      currentPos = Duration.zero;
      playing = false;

      controller = SyncPlayController(
        transport: transport,
        coordinator: coordinator,
        utcClock: () => nowUtc,
        onStateChanged: (s) => latestState = s,
        adapter: SyncPlayPlayerAdapter(
          playDirect: () async {
            playing = true;
            playerActions.add('play');
          },
          pauseDirect: () async {
            playing = false;
            playerActions.add('pause');
          },
          seekDirect: (pos) async {
            currentPos = pos;
            playerActions.add('seek:${pos.inMilliseconds}');
          },
          stopDirect: () async {
            playing = false;
            playerActions.add('stop');
          },
          loadMediaItemPaused: (itemId, startPos) async {
            currentMediaId = itemId;
            currentPos = startPos;
            playing = false;
            playerActions.add('loadPaused:$itemId:${startPos.inMilliseconds}');
            return true;
          },
          clearDanmakuAndReanchor: () => playerActions.add('danmakuClear'),
          currentMediaItemId: () => currentMediaId,
          currentPosition: () => currentPos,
          isPlaying: () => playing,
        ),
      );
    });

    tearDown(() => controller.dispose());

    test(
      'intercepts local commands without echo loop and enables load-paused mode when in group',
      () async {
        final created = await controller.createGroup('测试房间');
        expect(created, isTrue);
        expect(latestState.inGroup, isTrue);
        expect(coordinator.suppressAutoPlayOnLoad, isTrue);

        // Local seek via UI/media-keys is intercepted -> sent to SyncPlay REST, NOT applied locally directly.
        final res = await coordinator.submit(
          const PlaybackCommandRequest(
            kind: PlaybackCommandKind.seek,
            source: PlaybackCommandSource.local,
            position: Duration(seconds: 30),
          ),
          () async => playerActions.add('SHOULD_NOT_RUN'),
        );
        expect(res.intercepted, isTrue);
        expect(transport.lastSeekTicks, 300_000_000);
        expect(playerActions, isEmpty);

        // Local pause & nextItem route through SyncPlay REST using PlaylistItemId.
        await controller.handleGroupUpdate(
          const SyncPlayPlayQueueEvent(
            groupId: 'grp-1',
            reason: 'NewPlaylist',
            playlist: [
              SyncPlayQueueEntry(itemId: 'item-A', playlistItemId: 'pl-99'),
            ],
            playingItemIndex: 0,
            startPositionTicks: 50_000_000,
            isPlaying: false,
          ),
        );

        expect(playerActions, ['loadPaused:item-A:5000']);
        expect(transport.lastBufferingPlaylistItemId, 'pl-99');
        expect(transport.lastReadyPlaylistItemId, 'pl-99');

        await coordinator.submit(
          const PlaybackCommandRequest(
            kind: PlaybackCommandKind.nextItem,
            source: PlaybackCommandSource.local,
          ),
          () async => playerActions.add('SHOULD_NOT_RUN'),
        );
        expect(transport.calls, contains('nextItem:pl-99'));
      },
    );

    test(
      'applies remote Unpause/Pause, drops out-of-order commands, and clears danmaku on jump',
      () async {
        await controller.createGroup('测试房间');

        final t1 = nowUtc;
        await controller.handleRemoteCommand(
          SyncPlayRemoteCommand(
            groupId: 'grp-1',
            playlistItemId: 'pl-1',
            whenUtc: t1,
            positionTicks: 120_000_000,
            command: SendCommandType.unpause,
            emittedAtUtc: t1,
          ),
        );
        expect(playerActions, ['seek:12000', 'danmakuClear', 'play']);
        expect(latestState.groupState, GroupStateType.playing);

        // Out-of-order older command MUST be dropped.
        playerActions.clear();
        await controller.handleRemoteCommand(
          SyncPlayRemoteCommand(
            groupId: 'grp-1',
            playlistItemId: 'pl-1',
            whenUtc: t1.subtract(const Duration(seconds: 2)),
            positionTicks: 10_000_000,
            command: SendCommandType.pause,
            emittedAtUtc: t1.subtract(const Duration(seconds: 2)),
          ),
        );
        expect(playerActions, isEmpty);
        expect(latestState.groupState, GroupStateType.playing);

        // Newer Pause command at current server time stops at exact PositionTicks and clears danmaku.
        nowUtc = t1.add(const Duration(seconds: 1));
        await controller.handleRemoteCommand(
          SyncPlayRemoteCommand(
            groupId: 'grp-1',
            playlistItemId: 'pl-1',
            whenUtc: nowUtc,
            positionTicks: 130_000_000,
            command: SendCommandType.pause,
            emittedAtUtc: nowUtc,
          ),
        );
        expect(playerActions, ['pause', 'seek:13000', 'danmakuClear']);
        expect(latestState.groupState, GroupStateType.paused);
      },
    );

    test(
      'reports buffering barrier transitions with full PlaylistItemId payload',
      () async {
        await controller.createGroup('测试房间');
        await controller.handleGroupUpdate(
          const SyncPlayPlayQueueEvent(
            groupId: 'grp-1',
            reason: 'NewPlaylist',
            playlist: [
              SyncPlayQueueEntry(itemId: 'item-A', playlistItemId: 'pl-77'),
            ],
            playingItemIndex: 0,
            startPositionTicks: 0,
            isPlaying: true,
          ),
        );
        transport.calls.clear();

        await controller.handleTimelineSnapshot(
          const PlaybackTimelineSnapshot(
            rawPosition: Duration(seconds: 15),
            playing: true,
            buffering: true,
          ),
        );
        expect(transport.calls, contains('buffering:pl-77:150000000:true'));

        await controller.handleTimelineSnapshot(
          const PlaybackTimelineSnapshot(
            rawPosition: Duration(seconds: 15),
            playing: true,
            buffering: false,
          ),
        );
        expect(transport.calls, contains('ready:pl-77:150000000:true'));
      },
    );

    test(
      'recovers using Jellyfin 10.10.7 GetUtcTime -> List -> Join flow and leaves cleanly if group gone',
      () async {
        await controller.createGroup('测试房间');
        transport.calls.clear();

        // Case 1: Group still present in List -> re-syncs time and rejoins.
        transport.groupsToReturn = const [
          GroupInfoDto(groupId: 'grp-1', groupName: '测试房间'),
        ];
        await controller.recoverSessionAfterReconnect();
        expect(
          transport.calls,
          containsAllInOrder(['getUtcTime', 'listGroups', 'joinGroup:grp-1']),
        );
        expect(latestState.inGroup, isTrue);

        // Case 2: Group disappeared -> leaves cleanly and releases coordinator interceptor.
        transport.calls.clear();
        transport.groupsToReturn = const [];
        await controller.recoverSessionAfterReconnect();
        expect(latestState.inGroup, isFalse);
        expect(coordinator.hasLocalInterceptor, isFalse);
        expect(coordinator.suppressAutoPlayOnLoad, isFalse);
      },
    );
  });
}
