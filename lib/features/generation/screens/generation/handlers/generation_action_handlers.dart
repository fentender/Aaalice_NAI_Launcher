import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:nai_launcher/shared/utils/localization_extension.dart';
import '../../../../agent/agent_chat/widgets/workspace_assistant.dart';
import '../../../providers/image_generation_provider.dart';
import '../../../../creation/application/canvas_model_operations.dart';
import '../../../../creation/presentation/condition_feedback.dart';
import '../../../providers/generation/local_generation_controller.dart';
import '../../../../queue/providers/replication_queue_provider.dart';
import '../../../../../design_system/feedback/app_toast.dart';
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
  CanvasModelEdit? reviewed,
}) async {
  final computer = ref.read(localGenerationProvider);
  if (!computer.connected) {
    AppToast.warning(context, context.l10n.localImage_offline);
    return;
  }
  if (!computer.canPrepareForeground ||
      ref.read(imageGenerationNotifierProvider).isBusy) {
    return;
  }
  final operations = ref.read(canvasModelOperationsProvider);
  final baseline = reviewed ?? operations.beginEdit();
  if (!baseline.current) return;
  if (baseline.original == null) {
    AppToast.warning(context, context.l10n.localImageUnsupportedOperation);
    return;
  }
  if (hasUnsentCanvasAssistantDraft(ref)) {
    AppToast.info(context, context.l10n.canvasQuick_unsentMessage);
  }
  closePromptEditor?.call();
  final outcome = await operations.submitCanvas(
    baseline: baseline,
    current: () => context.mounted,
  );
  if (outcome case GenerationRejected(
    :final errorCode,
    :final cause,
  ) when context.mounted) {
    AppToast.warning(
      context,
      cause == null ? errorCode : conditionFeedback(context.l10n, cause),
    );
  }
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
