import 'dart:async';
import 'dart:developer';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fladder/danmaku/providers/danmaku_controller_provider.dart';
import 'package:fladder/jellyfin/jellyfin_open_api.enums.swagger.dart';
import 'package:fladder/models/item_base_model.dart';
import 'package:fladder/models/playback/playback_model.dart';
import 'package:fladder/playback_core/playback_command_coordinator.dart';
import 'package:fladder/playback_core/playback_timeline.dart';
import 'package:fladder/providers/api_provider.dart';
import 'package:fladder/providers/jellyfin_websocket_provider.dart';
import 'package:fladder/providers/user_provider.dart';
import 'package:fladder/providers/video_player_provider.dart';
import 'package:fladder/syncplay/models/syncplay_messages.dart';
import 'package:fladder/syncplay/models/syncplay_state.dart';
import 'package:fladder/syncplay/parsers/syncplay_message_parser.dart';
import 'package:fladder/syncplay/services/syncplay_time_sync.dart';
import 'package:fladder/syncplay/services/syncplay_transport.dart';

/// Callbacks decoupling core SyncPlay state-machine logic from UI/player widgets
/// so it can be thoroughly exercised in pure Dart unit tests.
class SyncPlayPlayerAdapter {
  const SyncPlayPlayerAdapter({
    required this.playDirect,
    required this.pauseDirect,
    required this.seekDirect,
    required this.stopDirect,
    required this.loadMediaItemPaused,
    required this.clearDanmakuAndReanchor,
    required this.currentMediaItemId,
    required this.currentPosition,
    required this.isPlaying,
  });

  final Future<void> Function() playDirect;
  final Future<void> Function() pauseDirect;
  final Future<void> Function(Duration position) seekDirect;
  final Future<void> Function() stopDirect;
  final Future<bool> Function(String itemId, Duration startPosition)
  loadMediaItemPaused;
  final void Function() clearDanmakuAndReanchor;
  final String? Function() currentMediaItemId;
  final Duration Function() currentPosition;
  final bool Function() isPlaying;
}

/// Core Jellyfin 10.10.7 SyncPlay controller supporting:
/// - `GET /GetUtcTime` NTP clock sync + `POST /SyncPlay/Ping` latency report
/// - Raw `GroupUpdate` event dispatch (`GroupJoined`, `PlayQueue`, `StateUpdate`, etc.)
/// - Unified `PlaybackCommandCoordinator` local interception + `autoPlay: false` load-paused
/// - Full `Ready` / `Buffering` barrier reporting with `When`, `PositionTicks`, `IsPlaying`, `PlaylistItemId`
/// - `10.10.7`-compatible reconnect/foreground recovery (`GetUtcTime -> List -> Join`)
class SyncPlayController {
  SyncPlayController({
    required this.transport,
    required this.coordinator,
    required this.adapter,
    required this.onStateChanged,
    SyncPlayTimeSync? timeSync,
    DateTime Function()? utcClock,
  }) : timeSync = timeSync ?? SyncPlayTimeSync(localUtcClock: utcClock),
       _utcClock = utcClock ?? (() => DateTime.now().toUtc());

  final SyncPlayTransport transport;
  final PlaybackCommandCoordinator coordinator;
  final SyncPlayPlayerAdapter adapter;
  final void Function(SyncPlayState state) onStateChanged;
  final SyncPlayTimeSync timeSync;
  final DateTime Function() _utcClock;

  SyncPlayState _state = const SyncPlayState();
  Timer? _timeSyncTimer;
  Timer? _scheduledCommandTimer;
  bool _lastReportedBuffering = false;
  bool _disposed = false;
  DateTime? _playingAnchorServerUtc;
  Duration? _playingAnchorPosition;

  SyncPlayState get state => _state;

  void _emit(SyncPlayState next) {
    if (_disposed) return;
    _state = next;
    onStateChanged(next);
  }

  Future<void> refreshAvailableGroups() async {
    try {
      final groups = await transport.listGroups();
      _emit(_state.copyWith(availableGroups: groups));
    } catch (e) {
      log('SyncPlay listGroups failed: ${e.runtimeType}');
    }
  }

  Future<bool> createGroup(String groupName) async {
    final trimmed = groupName.trim().isEmpty ? '一起看房间' : groupName.trim();
    try {
      final info = await transport.createGroup(trimmed);
      if (info == null || (info.groupId?.isEmpty ?? true)) return false;
      _activateGroupSession(
        groupId: info.groupId!,
        groupName: info.groupName ?? trimmed,
        groupState: info.state ?? GroupStateType.idle,
        participants: info.participants ?? const [],
      );
      unawaited(performTimeSyncBurst());
      return true;
    } catch (e) {
      log('SyncPlay createGroup failed: ${e.runtimeType}');
      return false;
    }
  }

  Future<bool> joinGroup(String groupId) async {
    if (groupId.trim().isEmpty) return false;
    try {
      final ok = await transport.joinGroup(groupId.trim());
      if (!ok) return false;
      _activateGroupSession(
        groupId: groupId.trim(),
        groupName: _state.groupName ?? '',
        groupState: GroupStateType.waiting,
        participants: _state.participants,
      );
      unawaited(performTimeSyncBurst());
      return true;
    } catch (e) {
      log('SyncPlay joinGroup failed: ${e.runtimeType}');
      return false;
    }
  }

  Future<void> leaveGroup({bool notifyServer = true, String? notice}) async {
    _deactivateGroupSession(notice: notice);
    if (notifyServer) {
      try {
        await transport.leaveGroup();
      } catch (e) {
        log('SyncPlay leaveGroup failed: ${e.runtimeType}');
      }
    }
  }

  /// Pushes the currently playing local item (and optional queue) to the SyncPlay room.
  Future<void> setNewQueue({
    required List<String> itemIds,
    int playingItemPosition = 0,
    Duration startPosition = Duration.zero,
  }) async {
    if (!_state.inGroup || itemIds.isEmpty) return;
    await transport.setNewQueue(
      playingQueue: itemIds,
      playingItemPosition: playingItemPosition.clamp(0, itemIds.length - 1),
      startPositionTicks: SyncPlayTimeSync.durationToTicks(startPosition),
    );
  }

  /// Runs a 3-sample `GET /GetUtcTime` burst and reports estimated one-way latency
  /// via `POST /SyncPlay/Ping`.
  Future<void> performTimeSyncBurst({int samples = 3}) async {
    for (var i = 0; i < samples; i++) {
      if (_disposed) return;
      await syncTimeOnce();
    }
  }

  Future<bool> syncTimeOnce() async {
    try {
      final t0 = _utcClock();
      final res = await transport.getUtcTime();
      final t3 = _utcClock();
      final t1 = res?.requestReceptionTime;
      final t2 = res?.responseTransmissionTime;
      if (t1 == null || t2 == null) return false;

      timeSync.recordUtcTimeSample(
        requestSentUtc: t0,
        serverReceptionUtc: t1,
        serverTransmissionUtc: t2,
        responseReceivedUtc: t3,
      );

      _emit(
        _state.copyWith(
          serverTimeOffsetMs: timeSync.serverTimeOffsetMs,
          oneWayLatencyMs: timeSync.oneWayLatencyMs,
          lastRttMs: timeSync.lastRttMs,
          timeSyncReady: true,
        ),
      );

      if (_state.inGroup) {
        await transport.ping(timeSync.oneWayLatencyMs);
      }
      return true;
    } catch (e) {
      log('SyncPlay GetUtcTime/Ping failed: ${e.runtimeType}');
      return false;
    }
  }

  /// Handles raw `SyncPlayGroupUpdate` events dispatched from `SyncPlayMessageParser`.
  Future<void> handleGroupUpdate(SyncPlayGroupUpdateEvent event) async {
    if (_disposed) return;
    switch (event) {
      case SyncPlayGroupJoinedEvent():
        _activateGroupSession(
          groupId: event.groupId,
          groupName: event.groupName,
          groupState: event.state,
          participants: event.participants,
        );
        unawaited(performTimeSyncBurst());

      case SyncPlayPlayQueueEvent():
        if (!_state.inGroup) {
          _activateGroupSession(
            groupId: event.groupId,
            groupName: _state.groupName ?? '',
            groupState: event.isPlaying
                ? GroupStateType.playing
                : GroupStateType.paused,
            participants: _state.participants,
          );
        }
        final prevPlaylistItemId = _state.currentPlaylistItemId;
        _emit(
          _state.copyWith(
            playlist: event.playlist,
            playingItemIndex: event.playingItemIndex,
            groupState: event.isPlaying
                ? GroupStateType.playing
                : GroupStateType.paused,
            isRecovering: false,
            clearStatusNotice: true,
          ),
        );

        final nextItem = event.currentItem;
        if (nextItem != null) {
          final startPos = SyncPlayTimeSync.ticksToDuration(
            event.startPositionTicks,
          );
          final needLoad =
              nextItem.playlistItemId != prevPlaylistItemId ||
              adapter.currentMediaItemId() != nextItem.itemId;
          if (needLoad) {
            await _loadQueueItemAndReportBarrier(
              nextItem,
              startPos,
              event.isPlaying,
            );
          } else {
            await _reportReadyForItem(
              nextItem.playlistItemId,
              startPos,
              event.isPlaying,
            );
          }
        }

      case SyncPlayStateUpdateEvent():
        _emit(_state.copyWith(groupState: event.state, isRecovering: false));
        if (event.state == GroupStateType.waiting ||
            event.state == GroupStateType.paused) {
          _playingAnchorServerUtc = null;
          _playingAnchorPosition = null;
        }

      case SyncPlayUserJoinedEvent():
        if (event.username.isNotEmpty &&
            !_state.participants.contains(event.username)) {
          _emit(
            _state.copyWith(
              participants: [..._state.participants, event.username],
            ),
          );
        }

      case SyncPlayUserLeftEvent():
        if (event.username.isNotEmpty) {
          _emit(
            _state.copyWith(
              participants: _state.participants
                  .where((p) => p != event.username)
                  .toList(),
            ),
          );
        }

      case SyncPlayGroupLeftEvent():
        _deactivateGroupSession(notice: '已离开一起看房间');

      case SyncPlayNotInGroupEvent():
        _deactivateGroupSession(notice: '当前未在 SyncPlay 房间中');

      case SyncPlayGroupDoesNotExistEvent():
        _deactivateGroupSession(notice: '一起看房间已解散');

      case SyncPlayLibraryAccessDeniedEvent():
        _deactivateGroupSession(notice: '当前账号无权访问房间内媒体');

      case SyncPlayUnknownGroupUpdateEvent():
        break;
    }
  }

  /// Handles `SyncPlayCommand` (`Unpause` / `Pause` / `Seek` / `Stop`).
  Future<void> handleRemoteCommand(SyncPlayRemoteCommand cmd) async {
    if (_disposed || !_state.inGroup) return;

    // Drop stale out-of-order commands based on EmittedAt.
    if (cmd.emittedAtUtc != null &&
        _state.lastRemoteEmittedAtUtc != null &&
        cmd.emittedAtUtc!.isBefore(_state.lastRemoteEmittedAtUtc!)) {
      return;
    }
    if (cmd.emittedAtUtc != null) {
      _emit(_state.copyWith(lastRemoteEmittedAtUtc: cmd.emittedAtUtc));
    }

    _scheduledCommandTimer?.cancel();
    _scheduledCommandTimer = null;

    final schedule = timeSync.computeCommandExecution(
      cmd,
      localNowUtc: _utcClock(),
    );
    final capturedEpoch = coordinator.sessionEpoch;

    Future<void> executeScheduled() async {
      if (_disposed || !_state.inGroup) return;
      await coordinator.submit(
        PlaybackCommandRequest(
          kind: _commandKindFor(schedule.command),
          source: PlaybackCommandSource.remote,
          expectedEpoch: capturedEpoch,
          position: schedule.targetPosition,
        ),
        () async {
          switch (schedule.command) {
            case SendCommandType.unpause:
              await adapter.seekDirect(schedule.targetPosition);
              adapter.clearDanmakuAndReanchor();
              await adapter.playDirect();
              _playingAnchorServerUtc = timeSync.estimatedServerNowUtc();
              _playingAnchorPosition = schedule.targetPosition;
              _emit(
                _state.copyWith(
                  groupState: GroupStateType.playing,
                  isRecovering: false,
                ),
              );

            case SendCommandType.pause:
              await adapter.pauseDirect();
              await adapter.seekDirect(schedule.targetPosition);
              adapter.clearDanmakuAndReanchor();
              _playingAnchorServerUtc = null;
              _playingAnchorPosition = null;
              _emit(
                _state.copyWith(
                  groupState: GroupStateType.paused,
                  isRecovering: false,
                ),
              );

            case SendCommandType.seek:
              await adapter.seekDirect(schedule.targetPosition);
              adapter.clearDanmakuAndReanchor();
              if (_state.groupState == GroupStateType.playing) {
                _playingAnchorServerUtc = timeSync.estimatedServerNowUtc();
                _playingAnchorPosition = schedule.targetPosition;
              }

            case SendCommandType.stop:
              _playingAnchorServerUtc = null;
              _playingAnchorPosition = null;
              await adapter.stopDirect();
              _emit(_state.copyWith(groupState: GroupStateType.idle));

            case SendCommandType.swaggerGeneratedUnknown:
              break;
          }
        },
      );
    }

    if (schedule.executeAfter > Duration.zero) {
      _scheduledCommandTimer = Timer(schedule.executeAfter, () {
        unawaited(executeScheduled());
      });
    } else {
      await executeScheduled();
    }
  }

  /// Processes local timeline snapshots for buffering-barrier reporting and
  /// first-edition hard drift correction (> 1000ms).
  Future<void> handleTimelineSnapshot(PlaybackTimelineSnapshot snapshot) async {
    if (_disposed || !_state.inGroup) return;
    final playlistItemId = _state.currentPlaylistItemId;
    if (playlistItemId == null || playlistItemId.isEmpty) return;

    if (snapshot.buffering != _lastReportedBuffering) {
      _lastReportedBuffering = snapshot.buffering;
      final serverWhen = timeSync.estimatedServerNowUtc();
      final posTicks = SyncPlayTimeSync.durationToTicks(snapshot.rawPosition);
      try {
        if (snapshot.buffering) {
          await transport.reportBuffering(
            whenUtc: serverWhen,
            positionTicks: posTicks,
            isPlaying: snapshot.playing,
            playlistItemId: playlistItemId,
          );
        } else {
          await transport.reportReady(
            whenUtc: serverWhen,
            positionTicks: posTicks,
            isPlaying: snapshot.playing,
            playlistItemId: playlistItemId,
          );
        }
      } catch (e) {
        log('SyncPlay buffer/ready report failed: ${e.runtimeType}');
      }
    }

    // Hard drift check while playing smoothly (not buffering).
    if (_state.groupState == GroupStateType.playing &&
        snapshot.playing &&
        !snapshot.buffering &&
        _playingAnchorServerUtc != null &&
        _playingAnchorPosition != null) {
      final elapsedMs = timeSync
          .estimatedServerNowUtc()
          .difference(_playingAnchorServerUtc!)
          .inMilliseconds;
      if (elapsedMs >= 0) {
        final expected =
            _playingAnchorPosition! + Duration(milliseconds: elapsedMs);
        final decision = SyncPlayTimeSync.evaluateDrift(
          actualPosition: snapshot.rawPosition,
          expectedPosition: expected,
          isPlaying: true,
        );
        if (decision.action == DriftCorrectionAction.hardSeek &&
            decision.targetPosition != null) {
          final capturedEpoch = coordinator.sessionEpoch;
          await coordinator.submit(
            PlaybackCommandRequest(
              kind: PlaybackCommandKind.seek,
              source: PlaybackCommandSource.remote,
              expectedEpoch: capturedEpoch,
              position: decision.targetPosition,
            ),
            () async {
              await adapter.seekDirect(decision.targetPosition!);
              adapter.clearDanmakuAndReanchor();
              _playingAnchorServerUtc = timeSync.estimatedServerNowUtc();
              _playingAnchorPosition = decision.targetPosition;
            },
          );
        }
      }
    }
  }

  /// Jellyfin `10.10.7`-compatible reconnect / foreground recovery flow:
  /// `WS reconnect / resume -> GET /GetUtcTime -> GET /SyncPlay/List -> POST /SyncPlay/Join`
  /// -> wait for `GroupJoined` / `PlayQueue` / `SendCommand`.
  Future<void> recoverSessionAfterReconnect() async {
    if (_disposed || !_state.inGroup) return;
    final groupId = _state.groupId;
    if (groupId == null || groupId.isEmpty) return;

    _emit(_state.copyWith(isRecovering: true));
    try {
      await performTimeSyncBurst(samples: 2);
      final groups = await transport.listGroups();
      _emit(_state.copyWith(availableGroups: groups));

      final exists = groups.any((g) => g.groupId == groupId);
      if (!exists) {
        _deactivateGroupSession(notice: '重连后发现一起看房间已不存在');
        return;
      }

      final rejoined = await transport.joinGroup(groupId);
      if (!rejoined) {
        _deactivateGroupSession(notice: '重连恢复 SyncPlay 房间失败，请重新加入');
      }
    } catch (e) {
      log('SyncPlay recovery failed: ${e.runtimeType}');
      _emit(
        _state.copyWith(
          isRecovering: false,
          statusNotice: 'SyncPlay 重连对齐失败，可点击重试',
        ),
      );
    }
  }

  Future<void> _loadQueueItemAndReportBarrier(
    SyncPlayQueueEntry queueItem,
    Duration startPosition,
    bool isPlaying,
  ) async {
    final posTicks = SyncPlayTimeSync.durationToTicks(startPosition);
    try {
      await transport.reportBuffering(
        whenUtc: timeSync.estimatedServerNowUtc(),
        positionTicks: posTicks,
        isPlaying: isPlaying,
        playlistItemId: queueItem.playlistItemId,
      );
      _lastReportedBuffering = true;
    } catch (_) {}

    final loaded = await adapter.loadMediaItemPaused(
      queueItem.itemId,
      startPosition,
    );
    if (loaded) {
      await _reportReadyForItem(
        queueItem.playlistItemId,
        startPosition,
        isPlaying,
      );
    }
  }

  Future<void> _reportReadyForItem(
    String playlistItemId,
    Duration position,
    bool isPlaying,
  ) async {
    if (playlistItemId.isEmpty) return;
    try {
      await transport.reportReady(
        whenUtc: timeSync.estimatedServerNowUtc(),
        positionTicks: SyncPlayTimeSync.durationToTicks(position),
        isPlaying: isPlaying,
        playlistItemId: playlistItemId,
      );
      _lastReportedBuffering = false;
    } catch (e) {
      log('SyncPlay reportReady failed: ${e.runtimeType}');
    }
  }

  void _activateGroupSession({
    required String groupId,
    required String groupName,
    required GroupStateType groupState,
    required List<String> participants,
  }) {
    coordinator.setSuppressAutoPlayOnLoad(true);
    coordinator.setLocalInterceptor(_interceptLocalCommand);

    _timeSyncTimer ??= Timer.periodic(const Duration(seconds: 15), (_) {
      unawaited(syncTimeOnce());
    });

    _emit(
      _state.copyWith(
        inGroup: true,
        groupId: groupId,
        groupName: groupName.isNotEmpty ? groupName : _state.groupName,
        groupState: groupState,
        participants: participants,
        isRecovering: false,
        clearStatusNotice: true,
      ),
    );
  }

  void _deactivateGroupSession({String? notice}) {
    _scheduledCommandTimer?.cancel();
    _scheduledCommandTimer = null;
    _timeSyncTimer?.cancel();
    _timeSyncTimer = null;
    _playingAnchorServerUtc = null;
    _playingAnchorPosition = null;
    _lastReportedBuffering = false;

    coordinator.setLocalInterceptor(null);
    coordinator.setSuppressAutoPlayOnLoad(false);

    _emit(
      SyncPlayState(
        availableGroups: _state.availableGroups,
        statusNotice: notice,
      ),
    );
  }

  Future<bool> _interceptLocalCommand(PlaybackCommandRequest request) async {
    if (!_state.inGroup) return false;
    switch (request.kind) {
      case PlaybackCommandKind.play:
        await transport.unpause();
        return true;
      case PlaybackCommandKind.pause:
        await transport.pause();
        return true;
      case PlaybackCommandKind.playOrPause:
        if (_state.groupState == GroupStateType.playing ||
            adapter.isPlaying()) {
          await transport.pause();
        } else {
          await transport.unpause();
        }
        return true;
      case PlaybackCommandKind.seek:
        final pos = request.position ?? Duration.zero;
        await transport.seek(SyncPlayTimeSync.durationToTicks(pos));
        return true;
      case PlaybackCommandKind.nextItem:
        final plId = _state.currentPlaylistItemId;
        if (plId != null && plId.isNotEmpty) {
          await transport.nextItem(plId);
          return true;
        }
        return false;
      case PlaybackCommandKind.previousItem:
        final plId = _state.currentPlaylistItemId;
        if (plId != null && plId.isNotEmpty) {
          await transport.previousItem(plId);
          return true;
        }
        return false;
      case PlaybackCommandKind.setSpeed:
      case PlaybackCommandKind.loadItem:
        return false;
    }
  }

  PlaybackCommandKind _commandKindFor(SendCommandType type) {
    return switch (type) {
      SendCommandType.unpause => PlaybackCommandKind.play,
      SendCommandType.pause => PlaybackCommandKind.pause,
      SendCommandType.seek => PlaybackCommandKind.seek,
      SendCommandType.stop => PlaybackCommandKind.pause,
      SendCommandType.swaggerGeneratedUnknown => PlaybackCommandKind.pause,
    };
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _scheduledCommandTimer?.cancel();
    _timeSyncTimer?.cancel();
    coordinator.setLocalInterceptor(null);
    coordinator.setSuppressAutoPlayOnLoad(false);
  }
}

class SyncPlayNotifier extends Notifier<SyncPlayState> {
  SyncPlayController? _controller;
  StreamSubscription<PlaybackTimelineSnapshot>? _timelineSub;

  @override
  SyncPlayState build() {
    final transport = ref.watch(syncPlayTransportProvider);
    final coordinator = ref.watch(playbackCommandCoordinatorProvider);
    final timeline = ref.watch(playbackTimelineProvider);

    final adapter = SyncPlayPlayerAdapter(
      playDirect: () => ref.read(videoPlayerProvider).executePlayDirect(),
      pauseDirect: () => ref.read(videoPlayerProvider).executePauseDirect(),
      seekDirect: (pos) => ref.read(videoPlayerProvider).executeSeekDirect(pos),
      stopDirect: () => ref.read(videoPlayerProvider).stop(),
      loadMediaItemPaused: _loadRemoteItemPaused,
      clearDanmakuAndReanchor: () =>
          ref.read(danmakuSessionProvider.notifier).clearAndReanchor(),
      currentMediaItemId: () => ref.read(playBackModel)?.item.id,
      currentPosition: () => ref.read(playbackTimelineProvider).currentPosition,
      isPlaying: () =>
          ref.read(playbackTimelineProvider).currentSnapshot.playing,
    );

    final controller = SyncPlayController(
      transport: transport,
      coordinator: coordinator,
      adapter: adapter,
      onStateChanged: (next) => state = next,
    );
    _controller = controller;

    _timelineSub?.cancel();
    _timelineSub = timeline.snapshots.listen((snap) {
      unawaited(controller.handleTimelineSnapshot(snap));
    });

    ref.listen<AsyncValue<SyncPlayWebSocketEvent>>(
      syncPlayWebSocketEventsProvider,
      (_, next) {
        final event = next.asData?.value;
        if (event == null) return;
        switch (event) {
          case JellyfinSyncPlayGroupUpdate(:final rawData):
            final parsed = SyncPlayMessageParser.parseGroupUpdate(rawData);
            if (parsed != null) {
              unawaited(controller.handleGroupUpdate(parsed));
            }
          case JellyfinSyncPlayCommand(:final rawData):
            final parsed = SyncPlayMessageParser.parseCommand(rawData);
            if (parsed != null) {
              unawaited(controller.handleRemoteCommand(parsed));
            }
        }
      },
    );

    ref.listen<AsyncValue<JellyfinWebSocketEvent>>(jellyfinWebSocketProvider, (
      _,
      next,
    ) {
      final event = next.asData?.value;
      if (event is JellyfinWebSocketReconnected) {
        unawaited(controller.recoverSessionAfterReconnect());
      }
    });

    ref.onDispose(() {
      _timelineSub?.cancel();
      controller.dispose();
      _controller = null;
    });

    return const SyncPlayState();
  }

  Future<bool> _loadRemoteItemPaused(
    String itemId,
    Duration startPosition,
  ) async {
    try {
      final api = ref.read(jellyApiProvider);
      final userId = ref.read(userProvider)?.id;
      if (userId == null || userId.isEmpty) return false;

      final resp = await api.api.itemsItemIdGet(userId: userId, itemId: itemId);
      final dto = resp.body;
      if (!resp.isSuccessful || dto == null) return false;

      final item = ItemBaseModel.fromBaseDto(dto, ref);
      final model = await ref
          .read(playbackModelHelper)
          .createPlaybackModel(null, item, startPosition: startPosition);
      if (model == null) return false;
      return await ref
          .read(videoPlayerProvider.notifier)
          .loadPlaybackItem(model, startPosition, autoPlay: false);
    } catch (e) {
      log('SyncPlay loadRemoteItemPaused failed: ${e.runtimeType}');
      return false;
    }
  }

  Future<void> refreshGroups() =>
      _controller?.refreshAvailableGroups() ?? Future.value();

  Future<bool> createGroup(String name) =>
      _controller?.createGroup(name) ?? Future.value(false);

  Future<bool> joinGroup(String groupId) =>
      _controller?.joinGroup(groupId) ?? Future.value(false);

  Future<void> leaveGroup() => _controller?.leaveGroup() ?? Future.value();

  Future<void> recoverAfterResume() =>
      _controller?.recoverSessionAfterReconnect() ?? Future.value();

  Future<void> syncCurrentPlaybackToRoom() async {
    final model = ref.read(playBackModel);
    if (model == null || !state.inGroup) return;
    final queueIds = <String>[
      model.item.id,
      for (final q in model.queue)
        if (q.id != model.item.id) q.id,
    ];
    final currentPos = ref.read(playbackTimelineProvider).currentPosition;
    await _controller?.setNewQueue(
      itemIds: queueIds,
      playingItemPosition: 0,
      startPosition: currentPos,
    );
  }
}

final syncPlayProvider = NotifierProvider<SyncPlayNotifier, SyncPlayState>(
  SyncPlayNotifier.new,
);
