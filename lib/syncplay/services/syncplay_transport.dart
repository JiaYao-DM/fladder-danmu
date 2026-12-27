import 'package:fladder/jellyfin/jellyfin_open_api.swagger.dart';
import 'package:fladder/providers/api_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Mockable transport abstraction for Jellyfin `10.10.7` SyncPlay & TimeSync REST endpoints.
///
/// NOTE: Deliberately omits `GET /SyncPlay/{groupId}` because Jellyfin 10.10.7 does not
/// expose that route. Recovery uses `GET /GetUtcTime` + `GET /SyncPlay/List` + `POST /SyncPlay/Join`.
abstract class SyncPlayTransport {
  Future<UtcTimeResponse?> getUtcTime();
  Future<void> ping(int oneWayLatencyMs);
  Future<List<GroupInfoDto>> listGroups();
  Future<GroupInfoDto?> createGroup(String groupName);
  Future<bool> joinGroup(String groupId);
  Future<void> leaveGroup();
  Future<void> pause();
  Future<void> unpause();
  Future<void> stop();
  Future<void> seek(int positionTicks);
  Future<void> setNewQueue({
    required List<String> playingQueue,
    int playingItemPosition = 0,
    int startPositionTicks = 0,
  });
  Future<void> nextItem(String playlistItemId);
  Future<void> previousItem(String playlistItemId);
  Future<void> reportBuffering({
    required DateTime whenUtc,
    required int positionTicks,
    required bool isPlaying,
    required String playlistItemId,
  });
  Future<void> reportReady({
    required DateTime whenUtc,
    required int positionTicks,
    required bool isPlaying,
    required String playlistItemId,
  });
}

class JellyfinSyncPlayTransport implements SyncPlayTransport {
  JellyfinSyncPlayTransport(this._ref);

  final Ref _ref;

  JellyfinOpenApi get _api => _ref.read(jellyApiProvider).api;

  @override
  Future<UtcTimeResponse?> getUtcTime() async {
    final res = await _api.getUtcTimeGet();
    return res.isSuccessful ? res.body : null;
  }

  @override
  Future<void> ping(int oneWayLatencyMs) async {
    await _api.syncPlayPingPost(body: PingRequestDto(ping: oneWayLatencyMs));
  }

  @override
  Future<List<GroupInfoDto>> listGroups() async {
    final res = await _api.syncPlayListGet();
    return res.isSuccessful ? (res.body ?? const []) : const [];
  }

  @override
  Future<GroupInfoDto?> createGroup(String groupName) async {
    final res = await _api.syncPlayNewPost(
      body: NewGroupRequestDto(groupName: groupName),
    );
    return res.isSuccessful ? res.body : null;
  }

  @override
  Future<bool> joinGroup(String groupId) async {
    final res = await _api.syncPlayJoinPost(
      body: JoinGroupRequestDto(groupId: groupId),
    );
    return res.isSuccessful;
  }

  @override
  Future<void> leaveGroup() async {
    await _api.syncPlayLeavePost();
  }

  @override
  Future<void> pause() async {
    await _api.syncPlayPausePost();
  }

  @override
  Future<void> unpause() async {
    await _api.syncPlayUnpausePost();
  }

  @override
  Future<void> stop() async {
    await _api.syncPlayStopPost();
  }

  @override
  Future<void> seek(int positionTicks) async {
    await _api.syncPlaySeekPost(
      body: SeekRequestDto(positionTicks: positionTicks),
    );
  }

  @override
  Future<void> setNewQueue({
    required List<String> playingQueue,
    int playingItemPosition = 0,
    int startPositionTicks = 0,
  }) async {
    await _api.syncPlaySetNewQueuePost(
      body: PlayRequestDto(
        playingQueue: playingQueue,
        playingItemPosition: playingItemPosition,
        startPositionTicks: startPositionTicks,
      ),
    );
  }

  @override
  Future<void> nextItem(String playlistItemId) async {
    await _api.syncPlayNextItemPost(
      body: NextItemRequestDto(playlistItemId: playlistItemId),
    );
  }

  @override
  Future<void> previousItem(String playlistItemId) async {
    await _api.syncPlayPreviousItemPost(
      body: PreviousItemRequestDto(playlistItemId: playlistItemId),
    );
  }

  @override
  Future<void> reportBuffering({
    required DateTime whenUtc,
    required int positionTicks,
    required bool isPlaying,
    required String playlistItemId,
  }) async {
    await _api.syncPlayBufferingPost(
      body: BufferRequestDto(
        when: whenUtc,
        positionTicks: positionTicks,
        isPlaying: isPlaying,
        playlistItemId: playlistItemId,
      ),
    );
  }

  @override
  Future<void> reportReady({
    required DateTime whenUtc,
    required int positionTicks,
    required bool isPlaying,
    required String playlistItemId,
  }) async {
    await _api.syncPlayReadyPost(
      body: ReadyRequestDto(
        when: whenUtc,
        positionTicks: positionTicks,
        isPlaying: isPlaying,
        playlistItemId: playlistItemId,
      ),
    );
  }
}

final syncPlayTransportProvider = Provider<SyncPlayTransport>((ref) {
  return JellyfinSyncPlayTransport(ref);
});
