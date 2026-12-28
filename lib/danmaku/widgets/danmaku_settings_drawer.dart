import 'package:material_ui/material_ui.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fladder/danmaku/models/danmaku_comment.dart';
import 'package:fladder/danmaku/providers/danmaku_controller_provider.dart';
import 'package:fladder/models/settings/video_player_settings.dart';
import 'package:fladder/network_routes/providers/route_profile_provider.dart';
import 'package:fladder/providers/api_provider.dart';
import 'package:fladder/providers/settings/video_player_settings_provider.dart';
import 'package:fladder/providers/user_provider.dart';
import 'package:fladder/providers/video_player_provider.dart';

Future<void> showDanmakuSettingsSheet(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  final isLandscapeWide = size.width >= 760 && size.width > size.height;

  if (isLandscapeWide) {
    return showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '弹幕设置',
      barrierColor: Colors.black54,
      transitionDuration: const Duration(milliseconds: 220),
      pageBuilder: (ctx, _, _) => Align(
        alignment: Alignment.centerRight,
        child: Material(
          color: Colors.black.withValues(alpha: 0.86),
          borderRadius: const BorderRadius.horizontal(
            left: Radius.circular(16),
          ),
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            width: 380,
            height: size.height,
            child: const SafeArea(child: DanmakuSettingsPanel()),
          ),
        ),
      ),
      transitionBuilder: (_, animation, _, child) => SlideTransition(
        position: Tween<Offset>(begin: const Offset(1, 0), end: Offset.zero)
            .animate(
              CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
            ),
        child: child,
      ),
    );
  }

  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    backgroundColor: Colors.black.withValues(alpha: 0.90),
    builder: (ctx) => const FractionallySizedBox(
      heightFactor: 0.82,
      child: DanmakuSettingsPanel(),
    ),
  );
}

class DanmakuSettingsPanel extends ConsumerStatefulWidget {
  const DanmakuSettingsPanel({super.key});

  @override
  ConsumerState<DanmakuSettingsPanel> createState() =>
      _DanmakuSettingsPanelState();
}

class _DanmakuSettingsPanelState extends ConsumerState<DanmakuSettingsPanel> {
  final TextEditingController _keywordCtrl = TextEditingController();
  final TextEditingController _searchCtrl = TextEditingController();
  bool _searching = false;
  List<DanmakuMatchCandidate> _searchResults = const [];
  String? _searchNote;

  @override
  void initState() {
    super.initState();
    final item = ref.read(playBackModel)?.item;
    if (item != null) {
      _searchCtrl.text = buildDanmuSearchKeyword(item);
    }
  }

  @override
  void dispose() {
    _keywordCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _runSearch() async {
    final query = _searchCtrl.text.trim();
    if (query.isEmpty) return;
    setState(() {
      _searching = true;
      _searchNote = null;
    });
    try {
      final results = await ref
          .read(danmakuSessionProvider.notifier)
          .searchManualEpisodes(query);
      if (mounted) {
        setState(() {
          _searchResults = results;
          _searchNote = results.isEmpty
              ? '未找到匹配剧集，请检查关键词或 danmu-api 线路配置'
              : '找到 ${results.length} 条分集候选';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _searching = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(danmakuSettingsProvider);
    final session = ref.watch(danmakuSessionProvider);
    final currentItem = ref.watch(playBackModel.select((v) => v?.item));
    final wantedPlayer = ref.watch(
      videoPlayerSettingsProvider.select((v) => v.wantedPlayer),
    );
    final danmuRoute = ref.watch(activeDanmuApiRouteProvider);
    final serverUrl = ref.watch(serverUrlProvider) ?? '';
    final autoDiscovered = serverUrl.isNotEmpty
        ? ref
              .read(danmakuRepositoryProvider)
              .endpointResolver
              .getCachedFor(serverUrl)
        : null;
    final canSearchDanmu = danmuRoute != null || serverUrl.isNotEmpty;
    final serverId = ref.watch(
      userProvider.select((u) => u?.credentials.serverId ?? ''),
    );
    final activeOverride = (currentItem != null && serverId.isNotEmpty)
        ? ref.watch(danmakuOverridesProvider)[DanmakuOverridesNotifier.keyFor(
            serverId,
            currentItem.id,
          )]
        : null;

    final offsetMs = settings.offsetMsFor(currentItem?.id);
    final offsetSecLabel =
        '${offsetMs >= 0 ? '+' : ''}${(offsetMs / 1000.0).toStringAsFixed(1)}s';

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: ListView(
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('弹幕设置', style: Theme.of(context).textTheme.titleLarge),
                    const SizedBox(height: 2),
                    Text(
                      session.statusLabel,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: '重新拉取弹幕',
                onPressed: session.loading
                    ? null
                    : () => ref.read(danmakuSessionProvider.notifier).reload(),
                icon: const Icon(Icons.refresh),
              ),
              Switch(
                value: settings.enabled,
                onChanged: (_) =>
                    ref.read(danmakuSettingsProvider.notifier).toggleEnabled(),
              ),
            ],
          ),
          if (wantedPlayer == PlayerOptions.nativePlayer) ...[
            const SizedBox(height: 8),
            Card(
              color: Theme.of(context).colorScheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '当前选择了系统原生播放器（native_player），无法叠加弹幕层。',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onErrorContainer,
                      ),
                    ),
                    const SizedBox(height: 8),
                    FilledButton.tonal(
                      onPressed: () {
                        ref
                            .read(videoPlayerSettingsProvider.notifier)
                            .setPlayerOptions(PlayerOptions.libMPV);
                      },
                      child: const Text('一键切换回 media_kit (libmpv)'),
                    ),
                  ],
                ),
              ),
            ),
          ],
          const Divider(height: 20),
          Text(
            '单剧时间轴偏移（当前：$offsetSecLabel）',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              OutlinedButton(
                onPressed: currentItem == null
                    ? null
                    : () => ref
                          .read(danmakuSettingsProvider.notifier)
                          .adjustItemOffset(currentItem.id, -5000),
                child: const Text('-5s'),
              ),
              OutlinedButton(
                onPressed: currentItem == null
                    ? null
                    : () => ref
                          .read(danmakuSettingsProvider.notifier)
                          .adjustItemOffset(currentItem.id, -500),
                child: const Text('-0.5s'),
              ),
              OutlinedButton(
                onPressed: currentItem == null
                    ? null
                    : () => ref
                          .read(danmakuSettingsProvider.notifier)
                          .resetItemOffset(currentItem.id),
                child: const Text('归零'),
              ),
              OutlinedButton(
                onPressed: currentItem == null
                    ? null
                    : () => ref
                          .read(danmakuSettingsProvider.notifier)
                          .adjustItemOffset(currentItem.id, 500),
                child: const Text('+0.5s'),
              ),
              OutlinedButton(
                onPressed: currentItem == null
                    ? null
                    : () => ref
                          .read(danmakuSettingsProvider.notifier)
                          .adjustItemOffset(currentItem.id, 5000),
                child: const Text('+5s'),
              ),
            ],
          ),
          const Divider(height: 20),
          _SliderRow(
            label: '透明度 (${(settings.opacity * 100).round()}%)',
            value: settings.opacity,
            min: 0.15,
            max: 1.0,
            onChanged: (v) => ref
                .read(danmakuSettingsProvider.notifier)
                .update((s) => s.copyWith(opacity: v)),
          ),
          _SliderRow(
            label: '字号 (${settings.fontSize.round()} px)',
            value: settings.fontSize,
            min: 12,
            max: 32,
            divisions: 20,
            onChanged: (v) => ref
                .read(danmakuSettingsProvider.notifier)
                .update((s) => s.copyWith(fontSize: v)),
          ),
          _SliderRow(
            label: '显示区域 (${(settings.displayArea * 100).round()}%)',
            value: settings.displayArea,
            min: 0.25,
            max: 1.0,
            divisions: 15,
            onChanged: (v) => ref
                .read(danmakuSettingsProvider.notifier)
                .update((s) => s.copyWith(displayArea: v)),
          ),
          _SliderRow(
            label:
                '底部字幕避让 (${(settings.bottomSubtitleAvoidanceRatio * 100).round()}%)',
            value: settings.bottomSubtitleAvoidanceRatio,
            min: 0.0,
            max: 0.35,
            divisions: 14,
            onChanged: (v) => ref
                .read(danmakuSettingsProvider.notifier)
                .update((s) => s.copyWith(bottomSubtitleAvoidanceRatio: v)),
          ),
          _SliderRow(
            label:
                '滚动时长 (${settings.scrollDurationSec.toStringAsFixed(1)}s，越小越快)',
            value: settings.scrollDurationSec,
            min: 4.0,
            max: 14.0,
            divisions: 20,
            onChanged: (v) => ref
                .read(danmakuSettingsProvider.notifier)
                .update((s) => s.copyWith(scrollDurationSec: v)),
          ),
          _SliderRow(
            label: '同屏密度上限 (${settings.maxPerSecond} 条/秒)',
            value: settings.maxPerSecond.toDouble(),
            min: 4,
            max: 60,
            divisions: 28,
            onChanged: (v) => ref
                .read(danmakuSettingsProvider.notifier)
                .update((s) => s.copyWith(maxPerSecond: v.round())),
          ),
          const Divider(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              FilterChip(
                label: const Text('防重叠'),
                selected: settings.preventOverlap,
                onSelected: (v) => ref
                    .read(danmakuSettingsProvider.notifier)
                    .update((s) => s.copyWith(preventOverlap: v)),
              ),
              FilterChip(
                label: const Text('屏蔽滚动'),
                selected: settings.hideScroll,
                onSelected: (v) => ref
                    .read(danmakuSettingsProvider.notifier)
                    .update((s) => s.copyWith(hideScroll: v)),
              ),
              FilterChip(
                label: const Text('屏蔽顶部'),
                selected: settings.hideTop,
                onSelected: (v) => ref
                    .read(danmakuSettingsProvider.notifier)
                    .update((s) => s.copyWith(hideTop: v)),
              ),
              FilterChip(
                label: const Text('屏蔽底部'),
                selected: settings.hideBottom,
                onSelected: (v) => ref
                    .read(danmakuSettingsProvider.notifier)
                    .update((s) => s.copyWith(hideBottom: v)),
              ),
              FilterChip(
                label: const Text('屏蔽彩色'),
                selected: settings.hideColorful,
                onSelected: (v) => ref
                    .read(danmakuSettingsProvider.notifier)
                    .update((s) => s.copyWith(hideColorful: v)),
              ),
            ],
          ),
          const Divider(height: 20),
          Text(
            '关键词 / 正则屏蔽（如 剧透 或 /第\\d+刷/）',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _keywordCtrl,
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: '输入屏蔽词或 /正则/',
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.tonal(
                onPressed: () {
                  final kw = _keywordCtrl.text.trim();
                  if (kw.isEmpty) return;
                  if (!settings.blockedKeywords.contains(kw)) {
                    ref
                        .read(danmakuSettingsProvider.notifier)
                        .update(
                          (s) => s.copyWith(
                            blockedKeywords: [...s.blockedKeywords, kw],
                          ),
                        );
                  }
                  _keywordCtrl.clear();
                },
                child: const Text('添加'),
              ),
            ],
          ),
          if (settings.blockedKeywords.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final kw in settings.blockedKeywords)
                  InputChip(
                    label: Text(kw),
                    onDeleted: () => ref
                        .read(danmakuSettingsProvider.notifier)
                        .update(
                          (s) => s.copyWith(
                            blockedKeywords: s.blockedKeywords
                                .where((e) => e != kw)
                                .toList(),
                          ),
                        ),
                  ),
              ],
            ),
          ],
          const Divider(height: 24),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '手动换源 / 纠偏（danmu-api）',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              if (activeOverride != null)
                TextButton(
                  onPressed: () => ref
                      .read(danmakuSessionProvider.notifier)
                      .clearManualOverride(),
                  child: const Text('恢复自动匹配'),
                ),
            ],
          ),
          if (activeOverride != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                '已固定：${activeOverride.animeTitle} ${activeOverride.episodeTitle} (#${activeOverride.episodeId})',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          if (!canSearchDanmu)
            const Text(
              '请先连接 Jellyfin 服务器或配置 danmu-api 线路。',
              style: TextStyle(fontSize: 12),
            )
          else ...[
            if (danmuRoute == null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  autoDiscovered != null
                      ? '已自动发现：${autoDiscovered.displayLabel}'
                      : '零配置模式：将自动探测同源 /danmu-api 或局域网 :9321（也可在多线路设置手动指定）',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _searchCtrl,
                    decoration: const InputDecoration(
                      isDense: true,
                      hintText: '搜索剧名 / 电影名',
                    ),
                    onSubmitted: (_) => _runSearch(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonal(
                  onPressed: _searching ? null : _runSearch,
                  child: _searching
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('搜索'),
                ),
              ],
            ),
            if (_searchNote != null) ...[
              const SizedBox(height: 6),
              Text(_searchNote!, style: Theme.of(context).textTheme.bodySmall),
            ],
            for (final candidate in _searchResults.take(30))
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  candidate.episodeTitle.isEmpty
                      ? 'EP #${candidate.episodeId}'
                      : candidate.episodeTitle,
                ),
                subtitle: Text(
                  candidate.animeTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: Text(
                  '#${candidate.episodeId}',
                  style: const TextStyle(fontSize: 11),
                ),
                onTap: () async {
                  await ref
                      .read(danmakuSessionProvider.notifier)
                      .applyManualOverride(candidate);
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          '已切换弹幕源：${candidate.animeTitle} ${candidate.episodeTitle}',
                        ),
                      ),
                    );
                  }
                },
              ),
          ],
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.divisions,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: Theme.of(context).textTheme.bodySmall),
        Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          divisions: divisions,
          onChanged: onChanged,
        ),
      ],
    );
  }
}
