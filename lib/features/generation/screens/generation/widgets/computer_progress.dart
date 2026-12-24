import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../../shared/utils/localization_extension.dart';
import '../../../../../design_system/feedback/app_toast.dart';
import '../../../providers/generation/local_generation_controller.dart';

class AgentComputerProgress extends ConsumerWidget {
  const AgentComputerProgress({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final jobs = ref.watch(localGenerationProvider).watching;
    if (jobs.isEmpty) return const SizedBox.shrink();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final entry in jobs.entries)
          ComputerProgressBar(entry.value, id: entry.key),
      ],
    );
  }
}

class ComputerProgressBar extends ConsumerWidget {
  const ComputerProgressBar(this.task, {super.key, this.id});
  final ComputerProgress task;
  final String? id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    final id = this.id;
    final label = switch (task.stage) {
      'pending' => l.comfyWorkflow_queued,
      'upscaling' => l.image_upscale,
      'saving' => l.common_save,
      'sampling' => l.generation_sampler,
      _ => l.comfyWorkflow_processing,
    };
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              LinearProgressIndicator(
                value: task.total == null ? null : task.step! / task.total!,
              ),
              Text(
                [
                  if (id != null) 'Agent · ${id.split('-').first}',
                  label,
                  if (task.total != null) '${task.step} / ${task.total}',
                  '${task.elapsed.elapsed.inSeconds}s',
                ].join(' · '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
        if (id != null)
          IconButton(
            tooltip: l.common_cancel,
            onPressed: () async {
              try {
                await ref.read(localGenerationProvider).agentCancel(id);
              } on DioException {
                if (context.mounted) {
                  AppToast.error(context, l.localImage_failed);
                }
              } on FormatException catch (e) {
                if (context.mounted) AppToast.error(context, e.message);
              }
            },
            icon: const Icon(Icons.stop_circle_outlined),
          ),
      ],
    );
  }
}
