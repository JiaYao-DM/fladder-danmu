import 'dart:async';
import 'dart:convert';
import 'dart:developer';

import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fladder/danmaku/models/danmaku_comment.dart';
import 'package:fladder/danmaku/models/danmaku_settings.dart';
import 'package:fladder/danmaku/services/danmaku_repository.dart';
import 'package:fladder/danmaku/services/danmaku_scheduler.dart';
import 'package:fladder/danmaku/services/danmaku_smart_matcher.dart';
import 'package:fladder/models/item_base_model.dart';
import 'package:fladder/models/items/episode_model.dart';
import 'package:fladder/models/items/movie_model.dart';
import 'package:fladder/network_routes/providers/route_profile_provider.dart';
import 'package:fladder/network_routes/services/secure_token_store.dart';
import 'package:fladder/playback_core/playback_timeline.dart';
import 'package:fladder/providers/api_provider.dart';
import 'package:fladder/providers/shared_provider.dart';
import 'package:fladder/providers/user_provider.dart';
import 'package:fladder/providers/video_player_provider.dart';

const String _danmakuSettingsPrefsKey = 'fladder_danmu_settings_v1';
const String _danmakuOverridesPrefsKey = 'fladder_danmu_overrides_v1';

final danmakuRepositoryProvider = Provider<DanmakuRepository>((ref) {
  return DanmakuRepository();
});

class DanmakuSettingsNotifier extends Notifier<DanmakuSettings> {
  @override
  DanmakuSettings build() {
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      final raw = prefs.getString(_danmakuSettingsPrefsKey);
      if (raw == null || raw.isEmpty) return const DanmakuSettings();
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return DanmakuSettings.fromJson(decoded);
      }
    } catch (e) {
      log('Failed to load danmaku settings: ${e.runtimeType}');
    }
    return const DanmakuSettings();
  }

  Future<void> update(
    DanmakuSettings Function(DanmakuSettings current) transform,
  ) async {
    final next = transform(state);
    state = next;
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      await prefs.setString(
        _danmakuSettingsPrefsKey,
        jsonEncode(next.toJson()),
      );
    } catch (e) {
      log('Failed to persist danmaku settings: ${e.runtimeType}');
    }
  }

  Future<void> toggleEnabled() =>
      update((s) => s.copyWith(enabled: !s.enabled));

  Future<void> adjustItemOffset(String itemId, int deltaMs) {
    if (itemId.isEmpty) return Future.value();
    return update((s) {
      final map = Map<String, int>.from(s.itemOffsetsMs);
      final nextVal = ((map[itemId] ?? 0) + deltaMs).clamp(-120000, 120000);
      if (nextVal == 0) {
        map.remove(itemId);
      } else {
        map[itemId] = nextVal;
      }
      return s.copyWith(itemOffsetsMs: map);
    });
  }

  Future<void> resetItemOffset(String itemId) {
    if (itemId.isEmpty) return Future.value();
    return update((s) {
      final map = Map<String, int>.from(s.itemOffsetsMs)..remove(itemId);
      return s.copyWith(itemOffsetsMs: map);
    });
  }

  Future<void> importShareablePreferences(Map<String, dynamic> prefs) {
    if (prefs.isEmpty) return Future.value();
    return update((s) => s.applyShareablePreferences(prefs));
  }
}

final danmakuSettingsProvider =
    NotifierProvider<DanmakuSettingsNotifier, DanmakuSettings>(
      DanmakuSettingsNotifier.new,
    );

class DanmakuOverridesNotifier
    extends Notifier<Map<String, DanmakuManualOverride>> {
  @override
  Map<String, DanmakuManualOverride> build() {
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      final raw = prefs.getString(_danmakuOverridesPrefsKey);
      if (raw == null || raw.isEmpty) return const {};
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return const {};
      final result = <String, DanmakuManualOverride>{};
      for (final entry in decoded.entries) {
        if (entry.value is Map<String, dynamic>) {
          final item = DanmakuManualOverride.fromJson(
            entry.value as Map<String, dynamic>,
          );
          if (item.episodeId > 0 && item.itemId.isNotEmpty) {
            result[item.storageKey] = item;
          }
        }
      }
      return result;
    } catch (e) {
      log('Failed to load danmaku overrides: ${e.runtimeType}');
      return const {};
    }
  }

  static String keyFor(String serverId, String itemId) =>
      '${serverId.trim().toLowerCase()}::${itemId.trim()}';

  DanmakuManualOverride? findFor(String serverId, String itemId) =>
      state[keyFor(serverId, itemId)];

  Future<void> saveOverride(DanmakuManualOverride override) async {
    final next = Map<String, DanmakuManualOverride>.from(state);
    next[override.storageKey] = override;
    state = next;
    await _persist(next);
  }

  Future<void> removeOverride(String serverId, String itemId) async {
    final key = keyFor(serverId, itemId);
    if (!state.containsKey(key)) return;
    final next = Map<String, DanmakuManualOverride>.from(state)..remove(key);
    state = next;
    await _persist(next);
  }

  Future<void> _persist(Map<String, DanmakuManualOverride> next) async {
    try {
      final prefs = ref.read(sharedPreferencesProvider);
      await prefs.setString(
        _danmakuOverridesPrefsKey,
        jsonEncode({for (final e in next.entries) e.key: e.value.toJson()}),
      );
    } catch (e) {
      log('Failed to persist danmaku overrides: ${e.runtimeType}');
    }
  }
}

final danmakuOverridesProvider =
    NotifierProvider<
      DanmakuOverridesNotifier,
      Map<String, DanmakuManualOverride>
    >(DanmakuOverridesNotifier.new);

class DanmakuSessionState {
  const DanmakuSessionState({this.itemId, this.loading = false, this.track});

  final String? itemId;
  final bool loading;
  final DanmakuTrack? track;

  int get commentCount => track?.comments.length ?? 0;

  DanmakuSourceType get source => track?.source ?? DanmakuSourceType.none;

  DanmakuErrorKind get errorKind => track?.errorKind ?? DanmakuErrorKind.none;

  String? get errorMessage => track?.errorMessage;

  String get statusLabel {
    if (loading) return '加载弹幕中...';
    final t = track;
    if (t == null) return '未加载';
    if (t.hasComments) {
      final prefix =
          t.sourceLabel ??
          switch (t.source) {
            DanmakuSourceType.localXml => '本地 XML',
            DanmakuSourceType.danmuApi => 'danmu-api',
            DanmakuSourceType.cache => '本地缓存',
            DanmakuSourceType.none => '弹幕',
          };
      return '$prefix · ${t.comments.length} 条';
    }
    return t.errorMessage ?? '暂无弹幕';
  }

  DanmakuSessionState copyWith({
    String? itemId,
    bool? loading,
    DanmakuTrack? track,
    bool clearTrack = false,
  }) {
    return DanmakuSessionState(
      itemId: itemId ?? this.itemId,
      loading: loading ?? this.loading,
      track: clearTrack ? null : (track ?? this.track),
    );
  }
}

/// Builds structured media identity for multi-stage smart danmaku matching.
DanmakuMediaQuery buildDanmakuMediaQuery(ItemBaseModel item) {
  if (item is EpisodeModel) {
    return DanmakuMediaQuery(
      title: item.name,
      seriesName: item.seriesName,
      season: item.season,
      episode: item.episode,
      yearAired: item.overview.yearAired,
      isMovie: false,
    );
  }
  if (item is MovieModel) {
    return DanmakuMediaQuery(
      title: item.name,
      originalTitle: item.originalTitle,
      yearAired: item.overview.yearAired,
      isMovie: true,
    );
  }
  return DanmakuMediaQuery(
    title: item.name,
    yearAired: item.overview.yearAired,
    isMovie: true,
  );
}

/// Builds a clean filename string for `POST /{token}/api/v2/match`.
String buildDanmuMatchFileName(ItemBaseModel item) {
  if (item is EpisodeModel) {
    final series = (item.seriesName ?? '').trim();
    final s = item.season.toString().padLeft(2, '0');
    final e = item.episode.toString().padLeft(2, '0');
    if (series.isNotEmpty) {
      return '$series S${s}E$e.mkv';
    }
  }
  final year = item.overview.yearAired;
  if (year != null && year > 1900) {
    return '${item.name} ($year).mkv';
  }
  return '${item.name}.mkv';
}

/// Builds a clean search keyword for manual `GET /{token}/api/v2/search/episodes`.
String buildDanmuSearchKeyword(ItemBaseModel item) {
  if (item is EpisodeModel && item.seriesName?.trim().isNotEmpty == true) {
    return item.seriesName!.trim();
  }
  return item.name.trim();
}

DanmakuOption buildCanvasDanmakuOption(
  DanmakuSettings settings, {
  required double playbackRate,
}) {
  return DanmakuOption(
    fontSize: settings.fontSize,
    area: settings.displayArea,
    duration: settings.effectiveScrollDurationSec(playbackRate),
    staticDuration: (5.0 / playbackRate.clamp(0.5, 3.0)).clamp(2.0, 10.0),
    opacity: settings.opacity,
    hideTop: settings.hideTop,
    hideBottom: settings.hideBottom,
    hideScroll: settings.hideScroll,
    hideSpecial: true,
    strokeWidth: settings.strokeWidth,
    massiveMode: !settings.preventOverlap,
    safeArea: true,
  );
}

class DanmakuSessionNotifier extends Notifier<DanmakuSessionState> {
  final DanmakuScheduler _scheduler = DanmakuScheduler();
  DanmakuController<dynamic>? _canvasController;
  StreamSubscription<PlaybackTimelineSnapshot>? _snapshotSub;
  StreamSubscription<PlaybackTimelineDiscontinuity>? _discontinuitySub;
  Timer? _pumpTimer;
  DanmakuCancellationToken? _activeCancelToken;
  int _loadGeneration = 0;
  double _lastAppliedRate = 1.0;

  @override
  DanmakuSessionState build() {
    final timeline = ref.watch(playbackTimelineProvider);

    _snapshotSub?.cancel();
    _discontinuitySub?.cancel();
    _pumpTimer?.cancel();

    _snapshotSub = timeline.snapshots.listen(_handleTimelineSnapshot);
    _discontinuitySub = timeline.discontinuities.listen(_handleDiscontinuity);

    ref.listen<ItemBaseModel?>(playBackModel.select((value) => value?.item), (
      previous,
      next,
    ) {
      if (previous?.id != next?.id) {
        unawaited(_loadForCurrentItem(next));
      }
    });

    ref.listen<DanmakuSettings>(danmakuSettingsProvider, (previous, next) {
      _applyOptionToCanvas(next);
      final itemId = state.itemId;
      if (previous != null &&
          itemId != null &&
          previous.offsetMsFor(itemId) != next.offsetMsFor(itemId)) {
        clearAndReanchor();
      }
      if (!next.enabled) {
        _canvasController?.clear();
        _canvasController?.pause();
      } else {
        _syncCanvasRunningState();
      }
    });

    ref.onDispose(() {
      _activeCancelToken?.cancel();
      _snapshotSub?.cancel();
      _discontinuitySub?.cancel();
      _pumpTimer?.cancel();
      _canvasController = null;
    });

    final initialItem = ref.read(playBackModel)?.item;
    if (initialItem != null) {
      Future.microtask(() => _loadForCurrentItem(initialItem));
    }

    _pumpTimer = Timer.periodic(
      const Duration(milliseconds: 100),
      (_) => _pumpDueComments(),
    );

    return DanmakuSessionState(itemId: initialItem?.id);
  }

  void attachCanvasController(DanmakuController<dynamic> controller) {
    _canvasController = controller;
    _applyOptionToCanvas(ref.read(danmakuSettingsProvider));
    _syncCanvasRunningState();
  }

  void detachCanvasController(DanmakuController<dynamic> controller) {
    if (identical(_canvasController, controller)) {
      _canvasController = null;
    }
  }

  /// Clears on-screen danmaku and re-anchors the cursor to the current timeline position.
  /// Called on seeks, backward jumps, SyncPlay hard jumps, and offset edits.
  void clearAndReanchor() {
    _canvasController?.clear();
    final timeline = ref.read(playbackTimelineProvider);
    final settings = ref.read(danmakuSettingsProvider);
    _scheduler.reanchor(
      currentTimelineSec: timeline.currentPosition.inMilliseconds / 1000.0,
      offsetMs: settings.offsetMsFor(state.itemId),
    );
  }

  Future<void> reload({bool clearCache = true}) async {
    if (clearCache) {
      ref.read(danmakuRepositoryProvider).clearCache();
    }
    await _loadForCurrentItem(ref.read(playBackModel)?.item);
  }

  Future<List<DanmakuMatchCandidate>> searchManualEpisodes(
    String keyword,
  ) async {
    final danmuRoute = ref.read(activeDanmuApiRouteProvider);
    final serverUrl = ref.read(serverUrlProvider) ?? '';
    final serverId = ref.read(userProvider)?.credentials.serverId ?? '';
    final token = serverId.isNotEmpty
        ? await ref.read(secureTokenStoreProvider).readDanmuToken(serverId)
        : null;
    final repo = ref.read(danmakuRepositoryProvider);
    final candidates = repo.endpointResolver.resolveCandidates(
      jellyfinBaseUrl: serverUrl,
      manualBaseUrl: danmuRoute?.baseUrl,
      manualToken: token,
      allowAutoDiscovery: true,
    );
    if (candidates.isEmpty) return const [];
    return repo.searchEpisodesAcrossCandidates(
      candidates: candidates,
      jellyfinBaseUrl: serverUrl,
      animeKeyword: keyword,
    );
  }

  Future<void> applyManualOverride(DanmakuMatchCandidate candidate) async {
    final item = ref.read(playBackModel)?.item;
    final serverId = ref.read(userProvider)?.credentials.serverId ?? '';
    if (item == null || serverId.isEmpty) return;

    final override = DanmakuManualOverride(
      serverId: serverId,
      itemId: item.id,
      episodeId: candidate.episodeId,
      animeId: candidate.animeId,
      animeTitle: candidate.animeTitle,
      episodeTitle: candidate.episodeTitle,
      sourcePlatform: candidate.sourcePlatform,
      seasonNumber: item is EpisodeModel ? item.season : null,
      episodeNumber: item is EpisodeModel ? item.episode : null,
      updatedAtIso: DateTime.now().toUtc().toIso8601String(),
    );

    await ref.read(danmakuOverridesProvider.notifier).saveOverride(override);
    await reload(clearCache: true);
  }

  Future<void> clearManualOverride() async {
    final item = ref.read(playBackModel)?.item;
    final serverId = ref.read(userProvider)?.credentials.serverId ?? '';
    if (item == null || serverId.isEmpty) return;
    await ref
        .read(danmakuOverridesProvider.notifier)
        .removeOverride(serverId, item.id);
    await reload(clearCache: true);
  }

  Future<void> _loadForCurrentItem(ItemBaseModel? item) async {
    _activeCancelToken?.cancel();
    _activeCancelToken = null;
    final generation = ++_loadGeneration;

    _canvasController?.clear();
    _scheduler.attachTrack(null, currentTimelineSec: 0);

    if (item == null) {
      state = const DanmakuSessionState();
      return;
    }

    final user = ref.read(userProvider);
    final serverUrl = ref.read(serverUrlProvider);
    if (user == null || serverUrl == null || serverUrl.isEmpty) {
      state = DanmakuSessionState(
        itemId: item.id,
        loading: false,
        track: DanmakuTrack.empty(itemId: item.id, errorMessage: '未连接服务器'),
      );
      return;
    }

    final cancelToken = DanmakuCancellationToken();
    _activeCancelToken = cancelToken;

    state = DanmakuSessionState(itemId: item.id, loading: true);

    final serverId = user.credentials.serverId;
    final danmuRoute = ref.read(activeDanmuApiRouteProvider);
    final danmuToken = serverId.isNotEmpty
        ? await ref.read(secureTokenStoreProvider).readDanmuToken(serverId)
        : null;
    if (cancelToken.isCancelled || generation != _loadGeneration) return;

    final manualOverride = ref
        .read(danmakuOverridesProvider.notifier)
        .findFor(serverId, item.id);

    final request = DanmakuLookupRequest(
      serverId: serverId,
      itemId: item.id,
      fileNameForMatch: buildDanmuMatchFileName(item),
      mediaQuery: buildDanmakuMediaQuery(item),
      jellyfinBaseUrl: serverUrl,
      jellyfinHeaders: user.credentials.header(ref),
      danmuApiBaseUrl: danmuRoute?.baseUrl,
      danmuApiToken: danmuToken,
      manualOverride: manualOverride,
      enableAutoDiscovery: true,
      danmuApiTimeout: Duration(
        milliseconds: (danmuRoute?.timeoutMs ?? 15000).clamp(3000, 30000),
      ),
    );

    final track = await ref
        .read(danmakuRepositoryProvider)
        .loadTrack(
          request,
          cancelToken: cancelToken,
          onStaleOverride: (stale) async {
            await ref
                .read(danmakuOverridesProvider.notifier)
                .removeOverride(stale.serverId, stale.itemId);
          },
        );

    // Reject stale results if episode changed while in-flight.
    if (cancelToken.isCancelled || generation != _loadGeneration) return;

    final timeline = ref.read(playbackTimelineProvider);
    final settings = ref.read(danmakuSettingsProvider);
    _scheduler.attachTrack(
      track,
      currentTimelineSec: timeline.currentPosition.inMilliseconds / 1000.0,
      offsetMs: settings.offsetMsFor(item.id),
    );

    state = DanmakuSessionState(itemId: item.id, loading: false, track: track);
    _syncCanvasRunningState();
  }

  void _handleTimelineSnapshot(PlaybackTimelineSnapshot snapshot) {
    if ((snapshot.rate - _lastAppliedRate).abs() > 0.001) {
      _lastAppliedRate = snapshot.rate;
      _applyOptionToCanvas(ref.read(danmakuSettingsProvider));
    }
    _syncCanvasRunningState();
  }

  void _handleDiscontinuity(PlaybackTimelineDiscontinuity event) {
    switch (event.reason) {
      case TimelineDiscontinuityReason.seek:
      case TimelineDiscontinuityReason.backwardJump:
      case TimelineDiscontinuityReason.externalReset:
        clearAndReanchor();
      case TimelineDiscontinuityReason.rateChanged:
        _applyOptionToCanvas(ref.read(danmakuSettingsProvider));
      case TimelineDiscontinuityReason.itemChanged:
        _canvasController?.clear();
    }
  }

  void _syncCanvasRunningState() {
    final controller = _canvasController;
    if (controller == null) return;
    final settings = ref.read(danmakuSettingsProvider);
    final snapshot = ref.read(playbackTimelineProvider).currentSnapshot;
    final shouldRun =
        settings.enabled &&
        snapshot.playing &&
        !snapshot.buffering &&
        !snapshot.completed;
    if (shouldRun) {
      if (!controller.running) controller.resume();
    } else {
      if (controller.running) controller.pause();
    }
  }

  void _applyOptionToCanvas(DanmakuSettings settings) {
    final controller = _canvasController;
    if (controller == null) return;
    final rate = ref.read(playbackTimelineProvider).currentSnapshot.rate;
    _lastAppliedRate = rate;
    controller.updateOption(
      buildCanvasDanmakuOption(settings, playbackRate: rate),
    );
  }

  void _pumpDueComments() {
    final controller = _canvasController;
    if (controller == null) return;
    final settings = ref.read(danmakuSettingsProvider);
    if (!settings.enabled) return;

    final timeline = ref.read(playbackTimelineProvider);
    final snapshot = timeline.currentSnapshot;
    if (!snapshot.playing || snapshot.buffering || snapshot.completed) return;

    final currentSec = timeline.currentPosition.inMilliseconds / 1000.0;
    final due = _scheduler.collectDue(
      currentTimelineSec: currentSec,
      settings: settings,
      offsetMs: settings.offsetMsFor(state.itemId),
    );
    for (final comment in due) {
      controller.addDanmaku(
        DanmakuContentItem<void>(
          comment.text,
          color: Color(0xFF000000 | (comment.color & 0xFFFFFF)),
          type: switch (comment.mode) {
            DanmakuMode.scroll => DanmakuItemType.scroll,
            DanmakuMode.top => DanmakuItemType.top,
            DanmakuMode.bottom => DanmakuItemType.bottom,
          },
        ),
      );
    }
  }
}

final danmakuSessionProvider =
    NotifierProvider<DanmakuSessionNotifier, DanmakuSessionState>(
      DanmakuSessionNotifier.new,
    );
