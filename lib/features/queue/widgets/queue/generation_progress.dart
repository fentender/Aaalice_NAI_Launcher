import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/utils/localization_extension.dart';
import '../../providers/queue_execution_provider.dart';
import '../../providers/replication_queue_provider.dart';

/// 进度以实际请求计数，不把一批误报成一张已完成的图片。
class GenerationTaskProgress extends ConsumerWidget {
  const GenerationTaskProgress({super.key, required this.onOpen});
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tasks = ref.watch(replicationQueueNotifierProvider);
    final run = ref.watch(queueExecutionNotifierProvider);
    final problem =
        run.stopNotice != null ||
        tasks.queueUnreadable ||
        tasks.executionUnreadable ||
        tasks.failedTasksUnreadable;
    if (tasks.isEmpty && !tasks.hasFailedTasks && !problem) {
      return const SizedBox.shrink();
    }
    final l = context.l10n;
    final active = run.isReady || run.isRunning || run.isPaused;
    final done = active ? run.completedCount : 0;
    final failed = active ? run.failedCount : 0;
    final label = [
      l.queue_management,
      if (problem)
        l.queue_recoveryPending
      else if (run.isPaused)
        l.queue_paused
      else if (!tasks.isEmpty && !run.isRunning)
        l.queue_pending,
      if (!tasks.isEmpty) '$done/${done + failed + tasks.count}',
      if (tasks.hasFailedTasks) '${l.queue_failedTasks} ${tasks.failedCount}',
    ].join(' · ');
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainer,
      child: InkWell(
        key: const ValueKey('generation-progress'),
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            spacing: 8,
            children: [
              Icon(
                problem || tasks.hasFailedTasks
                    ? Icons.error_outline
                    : run.isPaused
                    ? Icons.pause_circle_outline
                    : Icons.collections_outlined,
                size: 18,
              ),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const Icon(Icons.expand_less, size: 18),
            ],
          ),
        ),
      ),
    );
  }
}
