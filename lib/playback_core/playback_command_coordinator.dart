import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Origin of a playback command.
///
/// - [local]: User UI interactions, system media keys, lockscreen buttons, or
///   automatic next-episode transitions.
/// - [remote]: Commands received from Jellyfin SyncPlay server.
/// - [recovery]: Internal stream reload or route-failover recovery actions.
enum PlaybackCommandSource { local, remote, recovery }

enum PlaybackCommandKind {
  play,
  pause,
  playOrPause,
  seek,
  setSpeed,
  nextItem,
  previousItem,
  loadItem,
}

class PlaybackCommandRequest {
  const PlaybackCommandRequest({
    required this.kind,
    required this.source,
    this.expectedEpoch,
    this.position,
    this.speed,
    this.autoPlay,
    this.expiresAt,
  });

  final PlaybackCommandKind kind;
  final PlaybackCommandSource source;
  final int? expectedEpoch;
  final Duration? position;
  final double? speed;
  final bool? autoPlay;
  final DateTime? expiresAt;
}

class PlaybackCommandResult {
  const PlaybackCommandResult({
    required this.executed,
    this.intercepted = false,
    this.droppedStale = false,
    this.error,
  });

  final bool executed;
  final bool intercepted;
  final bool droppedStale;
  final Object? error;
}

/// Interceptor called for [PlaybackCommandSource.local] requests.
///
/// Returning `true` indicates the interceptor took ownership of the command
/// (e.g., SyncPlay forwarding the action to the server instead of mutating
/// local playback directly). Returning `false` allows local execution to proceed.
typedef LocalCommandInterceptor =
    Future<bool> Function(PlaybackCommandRequest request);

typedef PlaybackCommandExecutor = Future<void> Function();

/// Serialized playback command coordinator with session-epoch fencing,
/// source attribution, stale-command dropping, and SyncPlay load-paused support.
class PlaybackCommandCoordinator {
  PlaybackCommandCoordinator({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;

  Future<void> _serialTail = Future<void>.value();
  int _sessionEpoch = 0;
  bool _suppressAutoPlayOnLoad = false;
  PlaybackCommandSource? _activeSource;
  LocalCommandInterceptor? _localInterceptor;

  int get sessionEpoch => _sessionEpoch;

  bool get suppressAutoPlayOnLoad => _suppressAutoPlayOnLoad;

  PlaybackCommandSource? get activeSource => _activeSource;

  bool get hasLocalInterceptor => _localInterceptor != null;

  /// Increments the session epoch so stale queued commands targeting a
  /// previous item, room, or stream generation are safely dropped.
  int advanceEpoch() {
    _sessionEpoch += 1;
    return _sessionEpoch;
  }

  void setSuppressAutoPlayOnLoad(bool suppress) {
    _suppressAutoPlayOnLoad = suppress;
  }

  /// Registers or clears the local-command interceptor (used by SyncPlay).
  void setLocalInterceptor(LocalCommandInterceptor? interceptor) {
    _localInterceptor = interceptor;
  }

  /// Enqueues [request] on the serial queue and executes [execute] unless the
  /// request is stale, expired, or claimed by the active local interceptor.
  Future<PlaybackCommandResult> submit(
    PlaybackCommandRequest request,
    PlaybackCommandExecutor execute,
  ) {
    final completer = Completer<PlaybackCommandResult>();

    Future<void> runTask() async {
      if (_isStale(request)) {
        completer.complete(
          const PlaybackCommandResult(executed: false, droppedStale: true),
        );
        return;
      }

      if (request.source == PlaybackCommandSource.local &&
          _localInterceptor != null) {
        try {
          final claimed = await _localInterceptor!(request);
          if (claimed) {
            completer.complete(
              const PlaybackCommandResult(executed: false, intercepted: true),
            );
            return;
          }
        } catch (error) {
          completer.complete(
            PlaybackCommandResult(
              executed: false,
              intercepted: true,
              error: error,
            ),
          );
          return;
        }
      }

      if (_isStale(request)) {
        completer.complete(
          const PlaybackCommandResult(executed: false, droppedStale: true),
        );
        return;
      }

      final previousSource = _activeSource;
      _activeSource = request.source;
      try {
        await execute();
        completer.complete(const PlaybackCommandResult(executed: true));
      } catch (error) {
        completer.complete(
          PlaybackCommandResult(executed: false, error: error),
        );
      } finally {
        _activeSource = previousSource;
      }
    }

    _serialTail = _serialTail.catchError((_) {}).then((_) => runTask());
    return completer.future;
  }

  bool _isStale(PlaybackCommandRequest request) {
    if (request.expectedEpoch != null &&
        request.expectedEpoch != _sessionEpoch) {
      return true;
    }
    if (request.expiresAt != null && _clock().isAfter(request.expiresAt!)) {
      return true;
    }
    return false;
  }
}

final playbackCommandCoordinatorProvider = Provider<PlaybackCommandCoordinator>(
  (ref) {
    return PlaybackCommandCoordinator();
  },
);
