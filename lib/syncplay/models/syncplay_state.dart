import 'package:fladder/jellyfin/jellyfin_open_api.swagger.dart';
import 'package:fladder/syncplay/models/syncplay_messages.dart';

class SyncPlayState {
  const SyncPlayState({
    this.inGroup = false,
    this.groupId,
    this.groupName,
    this.groupState = GroupStateType.idle,
    this.participants = const [],
    this.playlist = const [],
    this.playingItemIndex = -1,
    this.serverTimeOffsetMs = 0,
    this.oneWayLatencyMs = 0,
    this.lastRttMs = 0,
    this.timeSyncReady = false,
    this.isRecovering = false,
    this.availableGroups = const [],
    this.statusNotice,
    this.lastRemoteEmittedAtUtc,
  });

  final bool inGroup;
  final String? groupId;
  final String? groupName;
  final GroupStateType groupState;
  final List<String> participants;
  final List<SyncPlayQueueEntry> playlist;
  final int playingItemIndex;
  final int serverTimeOffsetMs;
  final int oneWayLatencyMs;
  final int lastRttMs;
  final bool timeSyncReady;
  final bool isRecovering;
  final List<GroupInfoDto> availableGroups;
  final String? statusNotice;
  final DateTime? lastRemoteEmittedAtUtc;

  SyncPlayQueueEntry? get currentQueueItem {
    if (playingItemIndex < 0 || playingItemIndex >= playlist.length) {
      return null;
    }
    return playlist[playingItemIndex];
  }

  String? get currentPlaylistItemId => currentQueueItem?.playlistItemId;

  String? get currentMediaItemId => currentQueueItem?.itemId;

  String get capsuleSummary {
    if (!inGroup) return '一起看';
    if (isRecovering) return '一起看 · 重连对齐中...';
    final count = participants.isEmpty ? 1 : participants.length;
    final stateText = switch (groupState) {
      GroupStateType.playing => '同步中',
      GroupStateType.paused => '已暂停',
      GroupStateType.waiting => '等待缓冲',
      GroupStateType.idle || GroupStateType.swaggerGeneratedUnknown => '空闲',
    };
    final latencyText = timeSyncReady ? ' (${oneWayLatencyMs}ms)' : '';
    return '一起看 · $count人 · $stateText$latencyText';
  }

  SyncPlayState copyWith({
    bool? inGroup,
    String? groupId,
    bool clearGroupId = false,
    String? groupName,
    bool clearGroupName = false,
    GroupStateType? groupState,
    List<String>? participants,
    List<SyncPlayQueueEntry>? playlist,
    int? playingItemIndex,
    int? serverTimeOffsetMs,
    int? oneWayLatencyMs,
    int? lastRttMs,
    bool? timeSyncReady,
    bool? isRecovering,
    List<GroupInfoDto>? availableGroups,
    String? statusNotice,
    bool clearStatusNotice = false,
    DateTime? lastRemoteEmittedAtUtc,
    bool clearLastEmitted = false,
  }) {
    return SyncPlayState(
      inGroup: inGroup ?? this.inGroup,
      groupId: clearGroupId ? null : (groupId ?? this.groupId),
      groupName: clearGroupName ? null : (groupName ?? this.groupName),
      groupState: groupState ?? this.groupState,
      participants: participants ?? this.participants,
      playlist: playlist ?? this.playlist,
      playingItemIndex: playingItemIndex ?? this.playingItemIndex,
      serverTimeOffsetMs: serverTimeOffsetMs ?? this.serverTimeOffsetMs,
      oneWayLatencyMs: oneWayLatencyMs ?? this.oneWayLatencyMs,
      lastRttMs: lastRttMs ?? this.lastRttMs,
      timeSyncReady: timeSyncReady ?? this.timeSyncReady,
      isRecovering: isRecovering ?? this.isRecovering,
      availableGroups: availableGroups ?? this.availableGroups,
      statusNotice: clearStatusNotice
          ? null
          : (statusNotice ?? this.statusNotice),
      lastRemoteEmittedAtUtc: clearLastEmitted
          ? null
          : (lastRemoteEmittedAtUtc ?? this.lastRemoteEmittedAtUtc),
    );
  }
}
