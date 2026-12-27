import 'package:material_ui/material_ui.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fladder/jellyfin/jellyfin_open_api.enums.swagger.dart';
import 'package:fladder/syncplay/providers/syncplay_provider.dart';
import 'package:fladder/syncplay/widgets/syncplay_room_sheet.dart';

/// Compact translucent capsule displayed in the video player top bar.
class SyncPlayCapsule extends ConsumerWidget {
  const SyncPlayCapsule({super.key, this.onTapBeforeOpen});

  final VoidCallback? onTapBeforeOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sp = ref.watch(syncPlayProvider);
    final activeColor = switch (sp.groupState) {
      GroupStateType.playing => Colors.greenAccent,
      GroupStateType.waiting => Colors.amberAccent,
      GroupStateType.paused => Colors.lightBlueAccent,
      GroupStateType.idle || GroupStateType.swaggerGeneratedUnknown => Theme.of(
        context,
      ).colorScheme.primary,
    };

    if (!sp.inGroup) {
      return Tooltip(
        message: '一起看（SyncPlay）',
        child: IconButton(
          onPressed: () {
            onTapBeforeOpen?.call();
            showSyncPlayRoomSheet(context);
          },
          icon: const Icon(Icons.group_outlined),
        ),
      );
    }

    return Material(
      color: Colors.black.withValues(alpha: 0.55),
      shape: StadiumBorder(
        side: BorderSide(color: activeColor.withValues(alpha: 0.7), width: 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () {
          onTapBeforeOpen?.call();
          showSyncPlayRoomSheet(context);
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.circle, size: 8, color: activeColor),
              const SizedBox(width: 6),
              Text(
                sp.capsuleSummary,
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Entry button placed next to `SettingsUserIcon` in home/navigation AppBars.
class SyncPlayAppBarButton extends ConsumerWidget {
  const SyncPlayAppBarButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sp = ref.watch(syncPlayProvider);
    final primary = Theme.of(context).colorScheme.primary;

    return Tooltip(
      message: sp.inGroup ? sp.capsuleSummary : '一起看（SyncPlay）',
      child: IconButton.filledTonal(
        onPressed: () => showSyncPlayRoomSheet(context),
        style: sp.inGroup
            ? IconButton.styleFrom(
                backgroundColor: primary.withValues(alpha: 0.22),
                foregroundColor: primary,
              )
            : null,
        icon: Badge(
          isLabelVisible: sp.inGroup,
          label: Text(
            '${sp.participants.isEmpty ? 1 : sp.participants.length}',
          ),
          child: Icon(sp.inGroup ? Icons.group : Icons.group_outlined),
        ),
      ),
    );
  }
}
