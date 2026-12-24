import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:nai_launcher/shared/utils/localization_extension.dart';
import '../../../providers/image_generation_provider.dart';
import '../../../../creation/application/image_workflow_controller.dart';
import '../../../providers/generation/local_generation_controller.dart';
import '../../../../queue/providers/replication_queue_provider.dart';
import '../../../../../shared/widgets/common/app_toast.dart';
import '../../../../queue/widgets/queue/enqueue_result_toast.dart';

/// 带资产保护确认的生成入口（经典布局与官网式布局共用）
Future<void> generateWithProtection(BuildContext context, WidgetRef ref) async {
  final computer = ref.read(localGenerationProvider);
  if (computer.restoringConnection) {
    await computer.restore();
    if (!context.mounted || computer.phase == LocalPhase.failed) return;
  }
  await submitComputerGeneration(context, ref);
}

Future<void> submitComputerGeneration(
  BuildContext context,
  WidgetRef ref, {
  VoidCallback? closePromptEditor,
}) async {
  final computer = ref.read(localGenerationProvider);
  if (computer.busy ||
      computer.hasJob ||
      ref.read(imageGenerationNotifierProvider).isBusy) {
    return;
  }
  if (!computer.connected) {
    AppToast.warning(context, context.l10n.localImage_offline);
    return;
  }
  final workflow = ref.read(imageWorkflowControllerProvider);
  final params = ref.read(generationParamsNotifierProvider);
  if (computer.canvas.canvasDraft(computer.canvas.canvasOperation(workflow, params)) ==
      null) {
    AppToast.warning(context, context.l10n.localImageUnsupportedOperation);
    return;
  }
  closePromptEditor?.call();
  await computer.generateCanvas(
    ref.read(imageWorkflowControllerProvider),
    ref.read(generationParamsNotifierProvider),
  );
}

Future<void> enqueueComputerGeneration(
  BuildContext context,
  WidgetRef ref,
) async {
  final queue = ref.read(replicationQueueNotifierProvider.notifier);
  try {
    final result = await queue.addCurrentCanvas();
    if (context.mounted) {
      showEnqueueResultToast(
        context,
        result,
        successMessage: context.l10n.queue_taskAdded,
      );
    }
  } on FormatException catch (error) {
    if (context.mounted) {
      showEnqueuePreparationToast(context, error);
    }
  } catch (_) {
    if (context.mounted) {
      showEnqueueErrorToast(context);
    }
  }
}
