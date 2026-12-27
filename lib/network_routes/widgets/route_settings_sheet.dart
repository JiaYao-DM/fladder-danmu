import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart';

import 'package:fladder/danmaku/providers/danmaku_controller_provider.dart';
import 'package:fladder/network_routes/models/server_route_profile.dart';
import 'package:fladder/network_routes/providers/route_profile_provider.dart';
import 'package:fladder/network_routes/services/config_share_codec.dart';
import 'package:fladder/network_routes/services/route_selector.dart';
import 'package:fladder/network_routes/services/secure_token_store.dart';
import 'package:fladder/providers/api_provider.dart';
import 'package:fladder/providers/connectivity_provider.dart';
import 'package:fladder/providers/user_provider.dart';

Future<void> showRouteSettingsSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) => const FractionallySizedBox(
      heightFactor: 0.88,
      child: RouteSettingsSheet(),
    ),
  );
}

class RouteSettingsSheet extends ConsumerStatefulWidget {
  const RouteSettingsSheet({super.key});

  @override
  ConsumerState<RouteSettingsSheet> createState() => _RouteSettingsSheetState();
}

class _RouteSettingsSheetState extends ConsumerState<RouteSettingsSheet> {
  final TextEditingController _danmuTokenController = TextEditingController();
  bool _obscureToken = true;
  bool _loadingToken = true;
  bool _probing = false;
  String? _statusMessage;

  @override
  void initState() {
    super.initState();
    _loadToken();
  }

  Future<void> _loadToken() async {
    final serverId = ref.read(userProvider)?.credentials.serverId ?? '';
    if (serverId.isNotEmpty) {
      final token = await ref
          .read(secureTokenStoreProvider)
          .readDanmuToken(serverId);
      if (mounted && token != null) {
        _danmuTokenController.text = token;
      }
    }
    if (mounted) {
      setState(() => _loadingToken = false);
    }
  }

  @override
  void dispose() {
    _danmuTokenController.dispose();
    super.dispose();
  }

  Future<void> _saveProfile(ServerRouteProfile updated) async {
    await ref.read(routeProfilesProvider.notifier).saveProfile(updated);
  }

  Future<void> _triggerProbe({bool forceSwitch = true}) async {
    setState(() {
      _probing = true;
      _statusMessage = null;
    });
    try {
      await ref
          .read(connectivityStatusProvider.notifier)
          .checkConnectivity(
            immediate: true,
            forceSwitch: forceSwitch,
            recoverPlaybackOnSwitch: false,
          );
      await ref.read(connectivityStatusProvider.notifier).waitForProbe();
      if (mounted) {
        setState(() => _statusMessage = '线路探测完成');
      }
    } finally {
      if (mounted) {
        setState(() => _probing = false);
      }
    }
  }

  Future<void> _addOrEditJellyfinRoute(
    ServerRouteProfile profile, {
    ServerRouteEndpoint? existing,
  }) async {
    final labelCtrl = TextEditingController(
      text: existing?.label ?? RouteKind.lan.defaultLabel,
    );
    final urlCtrl = TextEditingController(text: existing?.baseUrl ?? '');
    var selectedKind = existing?.kind ?? RouteKind.lan;
    final timeoutCtrl = TextEditingController(
      text: (existing?.timeoutMs ?? selectedKind.defaultTimeoutMs).toString(),
    );

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(existing == null ? '添加 Jellyfin 线路' : '编辑 Jellyfin 线路'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<RouteKind>(
                  initialValue: selectedKind,
                  decoration: const InputDecoration(labelText: '线路类型'),
                  items: RouteKind.values
                      .map(
                        (k) => DropdownMenuItem(
                          value: k,
                          child: Text(k.defaultLabel),
                        ),
                      )
                      .toList(),
                  onChanged: (value) {
                    if (value == null) return;
                    setDialogState(() {
                      selectedKind = value;
                      if (existing == null) {
                        labelCtrl.text = value.defaultLabel;
                        timeoutCtrl.text = value.defaultTimeoutMs.toString();
                      }
                    });
                  },
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: labelCtrl,
                  decoration: const InputDecoration(
                    labelText: '线路名称（如：家庭局域网 / Tailscale / 公网 Lucky）',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: urlCtrl,
                  decoration: const InputDecoration(
                    labelText: '服务器地址',
                    hintText: 'http://192.168.x.x:8096 或 https://example.com',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: timeoutCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: '探测超时（毫秒）'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true) return;
    final rawUrl = urlCtrl.text.trim();
    if (rawUrl.isEmpty) return;

    final nextRoutes = List<ServerRouteEndpoint>.from(profile.jellyfinRoutes);
    final entry = ServerRouteEndpoint(
      id: existing?.id ?? 'jf_${DateTime.now().millisecondsSinceEpoch}',
      label: labelCtrl.text.trim().isEmpty
          ? selectedKind.defaultLabel
          : labelCtrl.text.trim(),
      baseUrl: rawUrl,
      kind: selectedKind,
      priority: existing?.priority ?? nextRoutes.length,
      timeoutMs:
          int.tryParse(timeoutCtrl.text.trim()) ??
          selectedKind.defaultTimeoutMs,
      enabled: existing?.enabled ?? true,
    );

    if (existing == null) {
      nextRoutes.add(entry);
    } else {
      final idx = nextRoutes.indexWhere((r) => r.id == existing.id);
      if (idx >= 0) {
        nextRoutes[idx] = entry;
      }
    }

    await _saveProfile(
      profile.copyWith(jellyfinRoutes: _reindexJellyfin(nextRoutes)),
    );
  }

  Future<void> _addOrEditDanmuRoute(
    ServerRouteProfile profile, {
    DanmuApiRoute? existing,
  }) async {
    final labelCtrl = TextEditingController(
      text: existing?.label ?? RouteKind.lan.defaultLabel,
    );
    final urlCtrl = TextEditingController(text: existing?.baseUrl ?? '');
    var selectedKind = existing?.kind ?? RouteKind.lan;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(existing == null ? '添加 danmu-api 线路' : '编辑 danmu-api 线路'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<RouteKind>(
                  initialValue: selectedKind,
                  decoration: const InputDecoration(labelText: '对应网络类型'),
                  items: RouteKind.values
                      .map(
                        (k) => DropdownMenuItem(
                          value: k,
                          child: Text(k.defaultLabel),
                        ),
                      )
                      .toList(),
                  onChanged: (value) {
                    if (value == null) return;
                    setDialogState(() {
                      selectedKind = value;
                      if (existing == null) {
                        labelCtrl.text = value.defaultLabel;
                      }
                    });
                  },
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: labelCtrl,
                  decoration: const InputDecoration(labelText: '线路名称'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: urlCtrl,
                  decoration: const InputDecoration(
                    labelText: 'danmu-api 基础地址（不含 Token）',
                    hintText:
                        'http://192.168.x.x:9321 或 https://danmu.example.com',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true) return;
    final rawUrl = urlCtrl.text.trim();
    if (rawUrl.isEmpty) return;

    final nextRoutes = List<DanmuApiRoute>.from(profile.danmuApiRoutes);
    final entry = DanmuApiRoute(
      id: existing?.id ?? 'dm_${DateTime.now().millisecondsSinceEpoch}',
      label: labelCtrl.text.trim().isEmpty
          ? selectedKind.defaultLabel
          : labelCtrl.text.trim(),
      baseUrl: rawUrl,
      kind: selectedKind,
      priority: existing?.priority ?? nextRoutes.length,
      enabled: existing?.enabled ?? true,
    );

    if (existing == null) {
      nextRoutes.add(entry);
    } else {
      final idx = nextRoutes.indexWhere((r) => r.id == existing.id);
      if (idx >= 0) {
        nextRoutes[idx] = entry;
      }
    }

    await _saveProfile(
      profile.copyWith(danmuApiRoutes: _reindexDanmu(nextRoutes)),
    );
  }

  Future<void> _showExportDialog(ServerRouteProfile profile) async {
    var includeEncryptedToken = false;
    final passphraseCtrl = TextEditingController();
    String? generatedCode;
    String? errorText;

    final token = await ref
        .read(secureTokenStoreProvider)
        .readDanmuToken(profile.serverId);
    final danmakuPrefs = ref
        .read(danmakuSettingsProvider)
        .toShareablePreferences();

    Future<void> buildCode(StateSetter setDialogState) async {
      final bundle = ShareableConfigBundle(
        serverId: profile.serverId,
        serverName: profile.serverName,
        jellyfinRoutes: profile.jellyfinRoutes,
        danmuApiRoutes: profile.danmuApiRoutes,
        danmakuPreferences: danmakuPrefs,
        danmuApiToken: includeEncryptedToken ? token : null,
      );

      if (!includeEncryptedToken) {
        setDialogState(() {
          generatedCode = ConfigShareCodec.encodePlain(bundle);
          errorText = null;
        });
        return;
      }

      try {
        final code = await ConfigShareCodec.encodeEncrypted(
          bundle,
          passphrase: passphraseCtrl.text.trim(),
        );
        setDialogState(() {
          generatedCode = code;
          errorText = null;
        });
      } on ConfigShareFormatException catch (e) {
        setDialogState(() {
          generatedCode = null;
          errorText = e.message;
        });
      }
    }

    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          if (generatedCode == null &&
              !includeEncryptedToken &&
              errorText == null) {
            final bundle = ShareableConfigBundle(
              serverId: profile.serverId,
              serverName: profile.serverName,
              jellyfinRoutes: profile.jellyfinRoutes,
              danmuApiRoutes: profile.danmuApiRoutes,
              danmakuPreferences: danmakuPrefs,
            );
            generatedCode = ConfigShareCodec.encodePlain(bundle);
          }

          return AlertDialog(
            title: const Text('导出配置分享码 / 二维码'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    '默认仅导出多线路列表与显示偏好，绝不包含 Jellyfin 登录凭据。',
                    style: TextStyle(fontSize: 12),
                  ),
                  if (token != null && token.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('口令加密附带 danmu-api Token'),
                      subtitle: const Text('使用 AES-256-GCM + PBKDF2 认证加密'),
                      value: includeEncryptedToken,
                      onChanged: (v) {
                        setDialogState(() {
                          includeEncryptedToken = v;
                          generatedCode = null;
                          errorText = null;
                        });
                        if (!v) {
                          buildCode(setDialogState);
                        }
                      },
                    ),
                  ],
                  if (includeEncryptedToken) ...[
                    TextField(
                      controller: passphraseCtrl,
                      obscureText: true,
                      decoration: const InputDecoration(
                        labelText: '设置分享口令（至少 6 位）',
                      ),
                    ),
                    const SizedBox(height: 8),
                    FilledButton.tonal(
                      onPressed: () => buildCode(setDialogState),
                      child: const Text('生成加密分享码'),
                    ),
                  ],
                  if (errorText != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      errorText!,
                      style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                    ),
                  ],
                  if (generatedCode != null) ...[
                    const SizedBox(height: 12),
                    if (generatedCode!.length <= 1800)
                      Center(
                        child: Container(
                          color: Colors.white,
                          padding: const EdgeInsets.all(12),
                          width: 220,
                          height: 220,
                          child: PrettyQrView.data(data: generatedCode!),
                        ),
                      ),
                    const SizedBox(height: 12),
                    SelectableText(
                      generatedCode!,
                      maxLines: 4,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 11,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              if (generatedCode != null)
                TextButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(
                      ClipboardData(text: generatedCode!),
                    );
                    if (ctx.mounted) {
                      ScaffoldMessenger.of(
                        ctx,
                      ).showSnackBar(const SnackBar(content: Text('已复制配置分享码')));
                    }
                  },
                  icon: const Icon(Icons.copy),
                  label: const Text('复制文本码'),
                ),
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('完成'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _showImportDialog(String fallbackServerId) async {
    final codeCtrl = TextEditingController();
    final passphraseCtrl = TextEditingController();
    String? errorText;

    final imported = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final isEncrypted = ConfigShareCodec.isEncryptedCode(codeCtrl.text);
          return AlertDialog(
            title: const Text('导入配置分享码'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: codeCtrl,
                    maxLines: 4,
                    decoration: const InputDecoration(
                      labelText: '粘贴分享码（FLADDER_DANMU_CFG_V1:... 或 ENC_V1:...）',
                    ),
                    onChanged: (_) => setDialogState(() => errorText = null),
                  ),
                  if (isEncrypted) ...[
                    const SizedBox(height: 12),
                    TextField(
                      controller: passphraseCtrl,
                      obscureText: true,
                      decoration: const InputDecoration(labelText: '输入解密口令'),
                    ),
                  ],
                  if (errorText != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      errorText!,
                      style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () async {
                  try {
                    final bundle = await ConfigShareCodec.decode(
                      codeCtrl.text,
                      passphrase: passphraseCtrl.text.trim(),
                    );
                    await ref
                        .read(routeProfilesProvider.notifier)
                        .importShareBundle(
                          bundle,
                          fallbackServerId: fallbackServerId,
                        );
                    if (bundle.danmakuPreferences.isNotEmpty) {
                      await ref
                          .read(danmakuSettingsProvider.notifier)
                          .importShareablePreferences(
                            bundle.danmakuPreferences,
                          );
                    }
                    if (ctx.mounted) Navigator.of(ctx).pop(true);
                  } on ConfigShareFormatException catch (e) {
                    setDialogState(() => errorText = e.message);
                  }
                },
                child: const Text('导入'),
              ),
            ],
          );
        },
      ),
    );

    if (imported == true && mounted) {
      await _loadToken();
      await _triggerProbe(forceSwitch: true);
    }
  }

  List<ServerRouteEndpoint> _reindexJellyfin(List<ServerRouteEndpoint> list) {
    return [
      for (var i = 0; i < list.length; i++) list[i].copyWith(priority: i),
    ];
  }

  List<DanmuApiRoute> _reindexDanmu(List<DanmuApiRoute> list) {
    return [
      for (var i = 0; i < list.length; i++) list[i].copyWith(priority: i),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final profile = ref.watch(activeServerRouteProfileProvider);
    final activeUrl = ref.watch(serverUrlProvider);
    final activeRouteId = ref.watch(activeRouteIdProvider);
    final attempts = ref.watch(lastRouteProbeAttemptsProvider);

    if (profile == null) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text('请先登录 Jellyfin 服务器后再管理多线路配置。'),
        ),
      );
    }

    RouteProbeAttempt? attemptFor(String id) {
      for (final a in attempts) {
        if (a.route.id == id) return a;
      }
      return null;
    }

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
                    Text(
                      '多线路管理与配置分享',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '当前生效：${activeUrl ?? "未连接"}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              FilledButton.tonalIcon(
                onPressed: _probing
                    ? null
                    : () => _triggerProbe(forceSwitch: true),
                icon: _probing
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.speed),
                label: const Text('测速择优'),
              ),
            ],
          ),
          if (_statusMessage != null) ...[
            const SizedBox(height: 8),
            Text(
              _statusMessage!,
              style: TextStyle(color: Theme.of(context).colorScheme.primary),
            ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: () => _showExportDialog(profile),
                icon: const Icon(Icons.qr_code_2),
                label: const Text('导出分享码 / 二维码'),
              ),
              OutlinedButton.icon(
                onPressed: () => _showImportDialog(profile.serverId),
                icon: const Icon(Icons.download),
                label: const Text('导入配置分享码'),
              ),
            ],
          ),
          const Divider(height: 24),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Jellyfin 线路（按优先级顺序）',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              TextButton.icon(
                onPressed: () => _addOrEditJellyfinRoute(profile),
                icon: const Icon(Icons.add),
                label: const Text('添加'),
              ),
            ],
          ),
          for (var i = 0; i < profile.jellyfinRoutes.length; i++) ...[
            Builder(
              builder: (context) {
                final route = profile.jellyfinRoutes[i];
                final isCurrent = route.id == activeRouteId;
                final attempt = attemptFor(route.id);
                final latencyLabel = attempt == null
                    ? ''
                    : attempt.success
                    ? ' · ${attempt.latencyMs ?? 0}ms'
                    : ' · ${attempt.skippedReason ?? attempt.error ?? "不可达"}';
                return Card(
                  child: ListTile(
                    leading: Icon(
                      isCurrent ? Icons.check_circle : Icons.router,
                      color: isCurrent
                          ? Theme.of(context).colorScheme.primary
                          : null,
                    ),
                    title: Text('${route.label}$latencyLabel'),
                    subtitle: Text(
                      '${route.baseUrl} (${route.kind.defaultLabel})',
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: '编辑',
                          icon: const Icon(Icons.edit_outlined),
                          onPressed: () =>
                              _addOrEditJellyfinRoute(profile, existing: route),
                        ),
                        IconButton(
                          tooltip: '删除',
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () async {
                            final next = List<ServerRouteEndpoint>.from(
                              profile.jellyfinRoutes,
                            )..removeAt(i);
                            await _saveProfile(
                              profile.copyWith(
                                jellyfinRoutes: _reindexJellyfin(next),
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ],
          const Divider(height: 24),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'danmu-api 聚合弹幕线路',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              TextButton.icon(
                onPressed: () => _addOrEditDanmuRoute(profile),
                icon: const Icon(Icons.add),
                label: const Text('添加'),
              ),
            ],
          ),
          for (var i = 0; i < profile.danmuApiRoutes.length; i++) ...[
            Card(
              child: ListTile(
                leading: const Icon(Icons.subtitles_outlined),
                title: Text(profile.danmuApiRoutes[i].label),
                subtitle: Text(
                  '${profile.danmuApiRoutes[i].baseUrl} (${profile.danmuApiRoutes[i].kind.defaultLabel})',
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: '编辑',
                      icon: const Icon(Icons.edit_outlined),
                      onPressed: () => _addOrEditDanmuRoute(
                        profile,
                        existing: profile.danmuApiRoutes[i],
                      ),
                    ),
                    IconButton(
                      tooltip: '删除',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () async {
                        final next = List<DanmuApiRoute>.from(
                          profile.danmuApiRoutes,
                        )..removeAt(i);
                        await _saveProfile(
                          profile.copyWith(danmuApiRoutes: _reindexDanmu(next)),
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          TextField(
            controller: _danmuTokenController,
            enabled: !_loadingToken,
            obscureText: _obscureToken,
            decoration: InputDecoration(
              labelText: 'danmu-api Token（仅存入系统安全存储，不入普通配置）',
              suffixIcon: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: Icon(
                      _obscureToken ? Icons.visibility : Icons.visibility_off,
                    ),
                    onPressed: () =>
                        setState(() => _obscureToken = !_obscureToken),
                  ),
                  IconButton(
                    tooltip: '保存 Token',
                    icon: const Icon(Icons.save),
                    onPressed: () async {
                      await ref
                          .read(secureTokenStoreProvider)
                          .writeDanmuToken(
                            profile.serverId,
                            _danmuTokenController.text,
                          );
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('danmu-api Token 已安全保存'),
                          ),
                        );
                      }
                    },
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('播放期间保持当前健康线路'),
            subtitle: const Text('避免网络抖动时频繁切线打断播放或触发转码重启；仅在断流时自动切线续播'),
            value: profile.keepHealthyRouteDuringPlayback,
            onChanged: (v) => _saveProfile(
              profile.copyWith(keepHealthyRouteDuringPlayback: v),
            ),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
