import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:material_ui/material_ui.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fladder/danmaku/providers/danmaku_controller_provider.dart';
import 'package:fladder/playback_core/playback_timeline.dart';
import 'package:fladder/providers/pip_provider.dart';

/// Non-interactive `canvas_danmaku` overlay mounted explicitly between the
/// video surface (`widget.video`) and `controlsBuilder` so it scales with
/// Next-Up layout, respects bottom subtitle avoidance, and never blocks touch
/// or pointer playback gestures.
class DanmakuOverlay extends ConsumerStatefulWidget {
  const DanmakuOverlay({super.key});

  @override
  ConsumerState<DanmakuOverlay> createState() => _DanmakuOverlayState();
}

class _DanmakuOverlayState extends ConsumerState<DanmakuOverlay> {
  DanmakuController<dynamic>? _controller;

  @override
  void dispose() {
    final ctrl = _controller;
    if (ctrl != null) {
      ref.read(danmakuSessionProvider.notifier).detachCanvasController(ctrl);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isInPip = ref.watch(pipStateProvider).asData?.value ?? false;
    final settings = ref.watch(danmakuSettingsProvider);

    // Ensure the session provider stays alive while the overlay is mounted.
    ref.watch(danmakuSessionProvider);

    if (isInPip || !settings.enabled) {
      return const SizedBox.shrink();
    }

    final rate = ref.read(playbackTimelineProvider).currentSnapshot.rate;

    return IgnorePointer(
      ignoring: true,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final bottomAvoidancePx =
              (constraints.maxHeight * settings.bottomSubtitleAvoidanceRatio)
                  .clamp(0.0, 220.0);
          return Padding(
            padding: EdgeInsets.only(bottom: bottomAvoidancePx),
            child: DanmakuScreen<void>(
              option: buildCanvasDanmakuOption(settings, playbackRate: rate),
              createdController: (controller) {
                _controller = controller;
                ref
                    .read(danmakuSessionProvider.notifier)
                    .attachCanvasController(controller);
              },
            ),
          );
        },
      ),
    );
  }
}
