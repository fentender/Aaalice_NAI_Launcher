import 'package:flutter/material.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../../shared/utils/localization_extension.dart';
import '../../../providers/generation/image_upscale_coordinator.dart';
import '../../../providers/generation/novel_ai_upscale_task_provider.dart';
import '../../../widgets/common/anlas_cost_badge.dart';

class Img2ImgUpscaleSection extends ConsumerWidget {
  const Img2ImgUpscaleSection({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final naiTask = ref.watch(novelAiUpscaleTaskProvider);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            context.l10n.image_upscale,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          Text(
            context.l10n.img2img_novelAiCloudUpscale,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (naiTask.isRunning) ...[
            const SizedBox(height: 8),
            const LinearProgressIndicator(),
          ] else if (naiTask.status == NovelAiUpscaleTaskStatus.failed &&
              naiTask.errorMessage != null) ...[
            const SizedBox(height: 8),
            Text(
              naiTask.errorMessage!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ],
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: naiTask.isRunning
                ? null
                : () => ref
                      .read(imageUpscaleCoordinatorProvider)
                      .runFromGenerationPage(),
            icon: const Icon(Icons.play_arrow, size: 20),
            label: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(context.l10n.img2img_startUpscale),

                AnlasCostBadge(
                  key: const ValueKey('upscale_anlas_cost_badge'),
                  isGenerating: naiTask.isRunning,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
