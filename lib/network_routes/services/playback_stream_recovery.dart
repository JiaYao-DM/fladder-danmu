import 'dart:async';
import 'dart:developer';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fladder/models/media_playback_model.dart';
import 'package:fladder/models/playback/offline_playback_model.dart';
import 'package:fladder/models/playback/playback_model.dart';
import 'package:fladder/playback_core/playback_command_coordinator.dart';
import 'package:fladder/playback_core/playback_timeline.dart';
import 'package:fladder/providers/video_player_provider.dart';

/// Rebuilds the active video stream URL & external subtitle URLs after a
/// Jellyfin route failover/switch and resumes at the exact playback position.
class PlaybackStreamRecoveryService {
  PlaybackStreamRecoveryService(this.ref);

  final Ref ref;
  bool _recovering = false;
  DateTime _lastRecoveryAt = DateTime.fromMillisecondsSinceEpoch(0);

  static const Duration _cooldown = Duration(seconds: 3);

  bool get isRecovering => _recovering;

  /// Reloads active online playback against the currently active `serverUrlProvider`.
  Future<bool> recoverActiveStream({bool force = false}) async {
    if (_recovering) return false;
    final now = DateTime.now();
    if (!force && now.difference(_lastRecoveryAt) < _cooldown) {
      return false;
    }

    final currentModel = ref.read(playBackModel);
    final playbackUiState = ref.read(mediaPlaybackProvider);
    if (currentModel == null ||
        currentModel is OfflinePlaybackModel ||
        playbackUiState.state == VideoPlayerState.disposed) {
      return false;
    }

    _recovering = true;
    _lastRecoveryAt = now;
    try {
      final timeline = ref.read(playbackTimelineProvider);
      final snapshot = timeline.currentSnapshot;
      final resumePosition = timeline.currentPosition > Duration.zero
          ? timeline.currentPosition
          : playbackUiState.position;
      final wasPlaying = snapshot.playing || playbackUiState.playing;

      final coordinator = ref.read(playbackCommandCoordinatorProvider);
      var recovered = false;

      await coordinator.submit(
        PlaybackCommandRequest(
          kind: PlaybackCommandKind.loadItem,
          source: PlaybackCommandSource.recovery,
          position: resumePosition,
          autoPlay: wasPlaying,
        ),
        () async {
          final rebuilt = await ref
              .read(playbackModelHelper)
              .createPlaybackModel(
                null,
                currentModel.item,
                oldModel: currentModel,
                startPosition: resumePosition,
                libraryQueue: currentModel.queue,
                queueSource: currentModel.queueSource,
              );
          if (rebuilt == null || rebuilt.media == null) {
            log(
              'PlaybackStreamRecoveryService: failed to rebuild PlaybackModel on new route',
            );
            return;
          }
          recovered = await ref
              .read(videoPlayerProvider.notifier)
              .loadPlaybackItem(rebuilt, resumePosition, autoPlay: wasPlaying);
        },
      );

      return recovered;
    } catch (e) {
      log('PlaybackStreamRecoveryService error: ${e.runtimeType}');
      return false;
    } finally {
      _recovering = false;
    }
  }
}

final playbackStreamRecoveryProvider = Provider<PlaybackStreamRecoveryService>((
  ref,
) {
  return PlaybackStreamRecoveryService(ref);
});
