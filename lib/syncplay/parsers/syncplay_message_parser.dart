import 'package:fladder/jellyfin/jellyfin_open_api.enums.swagger.dart';
import 'package:fladder/syncplay/models/syncplay_messages.dart';

/// Parses raw Jellyfin `10.10.7` WebSocket `SyncPlayGroupUpdate` and
/// `SyncPlayCommand` payloads without relying on Fladder's empty generated
/// `GroupUpdate` stub class.
class SyncPlayMessageParser {
  SyncPlayMessageParser._();

  /// Parses the `Data` object inside a `SyncPlayGroupUpdate` WebSocket envelope.
  ///
  /// Expected raw structure from Jellyfin 10.10.7:
  /// ```json
  /// {
  ///   "GroupId": "guid",
  ///   "Type": "GroupJoined | PlayQueue | StateUpdate | UserJoined | ...",
  ///   "Data": { ... } // or string / null depending on Type
  /// }
  /// ```
  static SyncPlayGroupUpdateEvent? parseGroupUpdate(
    Map<String, dynamic>? rawData,
  ) {
    if (rawData == null) return null;
    final groupId = _readString(rawData, 'GroupId') ?? '';
    final rawType = _readString(rawData, 'Type') ?? '';
    if (rawType.isEmpty) return null;

    final inner = rawData['Data'];

    switch (rawType.toLowerCase()) {
      case 'groupjoined':
        final map = inner is Map<String, dynamic>
            ? inner
            : const <String, dynamic>{};
        final joinedId = _readString(map, 'GroupId') ?? groupId;
        final participants = (map['Participants'] as List<dynamic>? ?? const [])
            .whereType<String>()
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList();
        return SyncPlayGroupJoinedEvent(
          groupId: joinedId,
          groupName: _readString(map, 'GroupName') ?? '',
          state: parseGroupState(_readString(map, 'State')),
          participants: participants,
          lastUpdatedAtUtc: _parseUtc(map['LastUpdatedAt']),
        );

      case 'playqueue':
        final map = inner is Map<String, dynamic>
            ? inner
            : const <String, dynamic>{};
        final rawPlaylist = map['Playlist'] as List<dynamic>? ?? const [];
        final items = <SyncPlayQueueEntry>[];
        for (final entry in rawPlaylist.whereType<Map<String, dynamic>>()) {
          final itemId = _readString(entry, 'ItemId') ?? '';
          final playlistItemId = _readString(entry, 'PlaylistItemId') ?? '';
          if (itemId.isNotEmpty) {
            items.add(
              SyncPlayQueueEntry(
                itemId: itemId,
                playlistItemId: playlistItemId,
              ),
            );
          }
        }
        return SyncPlayPlayQueueEvent(
          groupId: groupId,
          reason: _readString(map, 'Reason') ?? '',
          playlist: items,
          playingItemIndex: (map['PlayingItemIndex'] as num?)?.toInt() ?? -1,
          startPositionTicks: (map['StartPositionTicks'] as num?)?.toInt() ?? 0,
          isPlaying: map['IsPlaying'] as bool? ?? false,
          lastUpdateUtc: _parseUtc(map['LastUpdate']),
          shuffleMode: _readString(map, 'ShuffleMode'),
          repeatMode: _readString(map, 'RepeatMode'),
        );

      case 'stateupdate':
        final map = inner is Map<String, dynamic>
            ? inner
            : const <String, dynamic>{};
        return SyncPlayStateUpdateEvent(
          groupId: groupId,
          state: parseGroupState(_readString(map, 'State')),
          reason: _readString(map, 'Reason'),
        );

      case 'userjoined':
        return SyncPlayUserJoinedEvent(
          groupId: groupId,
          username: inner is String ? inner.trim() : '',
        );

      case 'userleft':
        return SyncPlayUserLeftEvent(
          groupId: groupId,
          username: inner is String ? inner.trim() : '',
        );

      case 'groupleft':
        return SyncPlayGroupLeftEvent(groupId: groupId);

      case 'notingroup':
        return SyncPlayNotInGroupEvent(groupId: groupId);

      case 'groupdoesnotexist':
        return SyncPlayGroupDoesNotExistEvent(groupId: groupId);

      case 'libraryaccessdenied':
        return SyncPlayLibraryAccessDeniedEvent(groupId: groupId);

      default:
        return SyncPlayUnknownGroupUpdateEvent(
          groupId: groupId,
          rawType: rawType,
        );
    }
  }

  /// Parses the `Data` object inside a `SyncPlayCommand` WebSocket envelope.
  static SyncPlayRemoteCommand? parseCommand(Map<String, dynamic>? rawData) {
    if (rawData == null) return null;
    final cmdStr = _readString(rawData, 'Command');
    final command = parseSendCommandType(cmdStr);
    if (command == SendCommandType.swaggerGeneratedUnknown) return null;

    final whenUtc = _parseUtc(rawData['When']) ?? DateTime.now().toUtc();
    return SyncPlayRemoteCommand(
      groupId: _readString(rawData, 'GroupId') ?? '',
      playlistItemId: _readString(rawData, 'PlaylistItemId') ?? '',
      whenUtc: whenUtc,
      positionTicks: (rawData['PositionTicks'] as num?)?.toInt(),
      command: command,
      emittedAtUtc: _parseUtc(rawData['EmittedAt']),
    );
  }

  static GroupStateType parseGroupState(String? raw) {
    return switch ((raw ?? '').trim().toLowerCase()) {
      'idle' => GroupStateType.idle,
      'waiting' => GroupStateType.waiting,
      'paused' => GroupStateType.paused,
      'playing' => GroupStateType.playing,
      _ => GroupStateType.idle,
    };
  }

  static SendCommandType parseSendCommandType(String? raw) {
    return switch ((raw ?? '').trim().toLowerCase()) {
      'unpause' => SendCommandType.unpause,
      'pause' => SendCommandType.pause,
      'stop' => SendCommandType.stop,
      'seek' => SendCommandType.seek,
      _ => SendCommandType.swaggerGeneratedUnknown,
    };
  }

  static String? _readString(Map<String, dynamic> map, String key) {
    final direct = map[key];
    if (direct is String) return direct.trim();
    final lower = key.toLowerCase();
    for (final entry in map.entries) {
      if (entry.key.toLowerCase() == lower && entry.value is String) {
        return (entry.value as String).trim();
      }
    }
    return null;
  }

  static DateTime? _parseUtc(dynamic raw) {
    if (raw is DateTime) return raw.toUtc();
    if (raw is String && raw.trim().isNotEmpty) {
      return DateTime.tryParse(raw.trim())?.toUtc();
    }
    return null;
  }
}
