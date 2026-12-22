import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/utils/localization_extension.dart';
import '../../../generation/providers/generation/image_generation_selectors.dart';
import '../../../generation/providers/generation/local_generation_controller.dart';
import '../../../generation/providers/image_generation_provider.dart';

class CanvasTaskStatus extends ConsumerWidget {
  const CanvasTaskStatus({
    super.key,
    required this.busy,
    this.computer,
    this.waitingForConnection = false,
    this.idleMessage,
    this.idleConfirmation,
    this.busyMessage,
    this.trackLauncher = true,
  });

  final bool busy;
  final LocalGenerationController? computer;
  final bool waitingForConnection;
  final String? idleMessage;
  final String? idleConfirmation;
  final String? busyMessage;
  final bool trackLauncher;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pc = computer;
    final l = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final launcher = trackLauncher
        ? ref.watch(
            imageGenerationNotifierProvider.select(
              (state) => (state.status, selectGenerationProgress(state)),
            ),
          )
        : null;
    final launcherProgress = launcher?.$1 == GenerationStatus.generating
        ? launcher!.$2
        : null;
    final task = pc?.progress;
    final recoveryPending = pc != null && pc.hasJob && !pc.busy;
    final String? message = task != null
        ? [
            switch (task.stage) {
              'pending' => l.comfyWorkflow_queued,
              'upscaling' => l.image_upscale,
              'saving' => l.common_save,
              'sampling' => l.canvasStatus_sampling,
              _ => l.comfyWorkflow_processing,
            },
            if (task.total != null) '${task.step}/${task.total}',
            '${MaterialLocalizations.of(context).formatDecimal(task.elapsed.elapsed.inSeconds)}s',
          ].join(' · ')
        : waitingForConnection
        ? l.common_loading
        : busy
        ? busyMessage ??
              switch (pc?.phase) {
                LocalPhase.pending => l.comfyWorkflow_queued,
                LocalPhase.running => l.comfyWorkflow_processing,
                LocalPhase.saving => l.common_save,
                LocalPhase.connecting => l.common_loading,
                LocalPhase.submitting => l.comfyWorkflow_uploadingImage,
                _ =>
                  launcherProgress != null && launcherProgress > 0
                      ? l.generation_progress(
                          (launcherProgress * 100).toInt().toString(),
                        )
                      : l.generation_generating,
              }
        : pc?.phase == LocalPhase.offline
        ? l.localImage_offline
        : pc?.error ??
              (pc?.phase == LocalPhase.failed ? l.localImage_failed : null) ??
              (pc?.usesComputer == true && !pc!.connected
                  ? l.localImage_offline
                  : null) ??
              (recoveryPending
                  ? l.queue_pending
                  : null) ??
              idleMessage ??
              (launcher?.$1 == GenerationStatus.error &&
                      pc?.usesComputer != true
                  ? l.generation_generationFailed
                  : null);
    final progress = task?.total != null
        ? task!.step! / task.total!
        : pc?.usesComputer != true && busyMessage == null
        ? launcherProgress
        : null;
    final style = Theme.of(context).textTheme.labelSmall!;
    final confirmation = busy || waitingForConnection ||
            recoveryPending || pc?.error != null
        ? null
        : idleConfirmation;
    return SizedBox(
      height:
          MediaQuery.textScalerOf(context).scale(style.fontSize!) * 1.25 + 6,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (message != null || confirmation != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(3, 2, 3, 2),
              child: Row(
                children: [
                  if (message != null)
                    Expanded(
                      child: Tooltip(
                        message: message,
                        child: Text(
                          message,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: style.copyWith(color: colors.onSurfaceVariant),
                        ),
                      ),
                    ),
                  if (message != null && confirmation != null)
                    const SizedBox(width: 8),
                  if (confirmation != null)
                    Flexible(
                      child: Text(
                        confirmation,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: style.copyWith(color: colors.onSurfaceVariant),
                      ),
                    ),
                ],
              ),
            ),
          if (busy || waitingForConnection)
            Align(
              alignment: Alignment.bottomCenter,
              child: MobileGenerationProgressBar(progress: progress),
            ),
        ],
      ),
    );
  }
}

class MobileGenerationProgressBar extends StatelessWidget {
  const MobileGenerationProgressBar({super.key, required this.progress});

  final double? progress;

  @override
  Widget build(BuildContext context) {
    if (progress == null && MediaQuery.disableAnimationsOf(context)) {
      return SizedBox(
        height: 2,
        width: double.infinity,
        child: ColoredBox(color: Theme.of(context).colorScheme.primary),
      );
    }
    return LinearProgressIndicator(
      value: progress,
      minHeight: 2,
      borderRadius: BorderRadius.circular(1),
    );
  }
}
