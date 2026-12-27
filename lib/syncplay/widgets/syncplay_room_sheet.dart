import 'package:material_ui/material_ui.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fladder/jellyfin/jellyfin_open_api.enums.swagger.dart';
import 'package:fladder/providers/user_provider.dart';
import 'package:fladder/providers/video_player_provider.dart';
import 'package:fladder/syncplay/providers/syncplay_provider.dart';

Future<void> showSyncPlayRoomSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) => const FractionallySizedBox(
      heightFactor: 0.72,
      child: SyncPlayRoomSheet(),
    ),
  );
}

class SyncPlayRoomSheet extends ConsumerStatefulWidget {
  const SyncPlayRoomSheet({super.key});

  @override
  ConsumerState<SyncPlayRoomSheet> createState() => _SyncPlayRoomSheetState();
}

class _SyncPlayRoomSheetState extends ConsumerState<SyncPlayRoomSheet> {
  final TextEditingController _groupNameCtrl = TextEditingController();
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final userName = ref.read(userProvider)?.name ?? '';
    _groupNameCtrl.text = userName.isNotEmpty ? '$userName的一起看' : '一起看房间';
    Future.microtask(() => ref.read(syncPlayProvider.notifier).refreshGroups());
  }

  @override
  void dispose() {
    _groupNameCtrl.dispose();
    super.dispose();
  }

  Future<void> _runAction(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sp = ref.watch(syncPlayProvider);
    final hasActivePlayback = ref.watch(playBackModel.select((v) => v != null));

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: ListView(
        children: [
          Row(
            children: [
              const Icon(Icons.group_outlined),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '一起看（Jellyfin SyncPlay）',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              IconButton(
                tooltip: '刷新房间列表',
                onPressed: _busy
                    ? null
                    : () => _runAction(
                        () =>
                            ref.read(syncPlayProvider.notifier).refreshGroups(),
                      ),
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          if (sp.statusNotice != null && sp.statusNotice!.isNotEmpty) ...[
            const SizedBox(height: 8),
            Card(
              color: Theme.of(context).colorScheme.secondaryContainer,
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Text(
                  sp.statusNotice!,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSecondaryContainer,
                  ),
                ),
              ),
            ),
          ],
          const Divider(height: 20),
          if (sp.inGroup) ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.circle,
                          size: 10,
                          color: sp.groupState == GroupStateType.playing
                              ? Colors.greenAccent
                              : sp.groupState == GroupStateType.waiting
                              ? Colors.amber
                              : Theme.of(context).colorScheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            sp.groupName?.isNotEmpty == true
                                ? sp.groupName!
                                : '一起看房间',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                        Text(
                          sp.timeSyncReady
                              ? '单程 ${sp.oneWayLatencyMs}ms / RTT ${sp.lastRttMs}ms'
                              : '校时中...',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '房间状态：${sp.capsuleSummary}',
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                    if (sp.participants.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final user in sp.participants)
                            Chip(
                              avatar: const Icon(
                                Icons.person_outline,
                                size: 16,
                              ),
                              label: Text(user),
                            ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        if (hasActivePlayback)
                          FilledButton.icon(
                            onPressed: _busy
                                ? null
                                : () => _runAction(
                                    () => ref
                                        .read(syncPlayProvider.notifier)
                                        .syncCurrentPlaybackToRoom(),
                                  ),
                            icon: const Icon(Icons.cast_connected),
                            label: const Text('同步当前影片给房间'),
                          ),
                        OutlinedButton.icon(
                          onPressed: _busy
                              ? null
                              : () => _runAction(
                                  () => ref
                                      .read(syncPlayProvider.notifier)
                                      .recoverAfterResume(),
                                ),
                          icon: const Icon(Icons.sync),
                          label: const Text('重新校时对齐'),
                        ),
                        FilledButton.tonalIcon(
                          onPressed: _busy
                              ? null
                              : () => _runAction(
                                  () => ref
                                      .read(syncPlayProvider.notifier)
                                      .leaveGroup(),
                                ),
                          icon: const Icon(Icons.logout),
                          label: const Text('离开房间'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ] else ...[
            Text('创建新房间', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _groupNameCtrl,
                    decoration: const InputDecoration(
                      isDense: true,
                      labelText: '房间名称',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: _busy
                      ? null
                      : () => _runAction(() async {
                          final ok = await ref
                              .read(syncPlayProvider.notifier)
                              .createGroup(_groupNameCtrl.text);
                          if (ok && hasActivePlayback) {
                            await ref
                                .read(syncPlayProvider.notifier)
                                .syncCurrentPlaybackToRoom();
                          }
                        }),
                  icon: const Icon(Icons.add),
                  label: const Text('建房'),
                ),
              ],
            ),
            const Divider(height: 24),
            Text(
              '当前活跃房间（点击一键加入）',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 8),
            if (sp.availableGroups.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  '暂无其他人在房间内，可以先点上方「建房」，再让对方一键加入（也支持与 Jellyfin 浏览器端互通）。',
                ),
              )
            else
              for (final group in sp.availableGroups)
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.live_tv_outlined),
                    title: Text(
                      group.groupName?.isNotEmpty == true
                          ? group.groupName!
                          : (group.groupId ?? '未命名房间'),
                    ),
                    subtitle: Text(
                      '成员：${(group.participants ?? const []).isEmpty ? '1 人' : group.participants!.join('、')}',
                    ),
                    trailing: FilledButton.tonal(
                      onPressed: _busy || (group.groupId?.isEmpty ?? true)
                          ? null
                          : () => _runAction(
                              () => ref
                                  .read(syncPlayProvider.notifier)
                                  .joinGroup(group.groupId!),
                            ),
                      child: const Text('加入'),
                    ),
                  ),
                ),
          ],
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
