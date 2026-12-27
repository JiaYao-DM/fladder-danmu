import 'package:fladder/jellyfin/jellyfin_open_api.enums.swagger.dart';

class SyncPlayQueueEntry {
  const SyncPlayQueueEntry({
    required this.itemId,
    required this.playlistItemId,
  });

  /// Jellyfin media item ID (may appear multiple times in the same room queue).
  final String itemId;

  /// Unique room queue entry ID required by Ready/Buffering/NextItem/PreviousItem.
  final String playlistItemId;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is SyncPlayQueueEntry &&
            other.itemId == itemId &&
            other.playlistItemId == playlistItemId);
  }

  @override
  int get hashCode => Object.hash(itemId, playlistItemId);
}

class SyncPlayRemoteCommand {
  const SyncPlayRemoteCommand({
    required this.groupId,
    required this.playlistItemId,
    required this.whenUtc,
    required this.command,
    this.positionTicks,
    this.emittedAtUtc,
  });

  final String groupId;
  final String playlistItemId;
  final DateTime whenUtc;
  final int? positionTicks;
  final SendCommandType command;
  final DateTime? emittedAtUtc;
}

sealed class SyncPlayGroupUpdateEvent {
  const SyncPlayGroupUpdateEvent({required this.groupId});

  final String groupId;
}

class SyncPlayGroupJoinedEvent extends SyncPlayGroupUpdateEvent {
  const SyncPlayGroupJoinedEvent({
    required super.groupId,
    required this.groupName,
    required this.state,
    required this.participants,
    this.lastUpdatedAtUtc,
  });

  final String groupName;
  final GroupStateType state;
  final List<String> participants;
  final DateTime? lastUpdatedAtUtc;
}

class SyncPlayPlayQueueEvent extends SyncPlayGroupUpdateEvent {
  const SyncPlayPlayQueueEvent({
    required super.groupId,
    required this.reason,
    required this.playlist,
    required this.playingItemIndex,
    required this.startPositionTicks,
    required this.isPlaying,
    this.lastUpdateUtc,
    this.shuffleMode,
    this.repeatMode,
  });

  final String reason;
  final List<SyncPlayQueueEntry> playlist;
  final int playingItemIndex;
  final int startPositionTicks;
  final bool isPlaying;
  final DateTime? lastUpdateUtc;
  final String? shuffleMode;
  final String? repeatMode;

  SyncPlayQueueEntry? get currentItem {
    if (playingItemIndex < 0 || playingItemIndex >= playlist.length) {
      return null;
    }
    return playlist[playingItemIndex];
  }
}

class SyncPlayStateUpdateEvent extends SyncPlayGroupUpdateEvent {
  const SyncPlayStateUpdateEvent({
    required super.groupId,
    required this.state,
    this.reason,
  });

  final GroupStateType state;
  final String? reason;
}

class SyncPlayUserJoinedEvent extends SyncPlayGroupUpdateEvent {
  const SyncPlayUserJoinedEvent({
    required super.groupId,
    required this.username,
  });

  final String username;
}

class SyncPlayUserLeftEvent extends SyncPlayGroupUpdateEvent {
  const SyncPlayUserLeftEvent({required super.groupId, required this.username});

  final String username;
}

class SyncPlayGroupLeftEvent extends SyncPlayGroupUpdateEvent {
  const SyncPlayGroupLeftEvent({required super.groupId});
}

class SyncPlayNotInGroupEvent extends SyncPlayGroupUpdateEvent {
  const SyncPlayNotInGroupEvent({required super.groupId});
}

class SyncPlayGroupDoesNotExistEvent extends SyncPlayGroupUpdateEvent {
  const SyncPlayGroupDoesNotExistEvent({required super.groupId});
}

class SyncPlayLibraryAccessDeniedEvent extends SyncPlayGroupUpdateEvent {
  const SyncPlayLibraryAccessDeniedEvent({required super.groupId});
}

class SyncPlayUnknownGroupUpdateEvent extends SyncPlayGroupUpdateEvent {
  const SyncPlayUnknownGroupUpdateEvent({
    required super.groupId,
    required this.rawType,
  });

  final String rawType;
}
