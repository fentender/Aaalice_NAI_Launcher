import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:nai_launcher/shared/utils/localization_extension.dart';
import '../../../../agent/agent_chat/widgets/workspace_assistant.dart';
import '../../../../creation/application/canvas_model_operations.dart';
import '../../../../creation/application/canvas_generation.dart';
import '../../../../creation/presentation/condition_feedback.dart';
import '../../../providers/generation/local_generation_controller.dart';
import '../../../../queue/application/generation_dispatch.dart';
import '../../../../queue/data/services/replication_queue_enqueue_result.dart';
import '../../../../../design_system/feedback/app_toast.dart';
import '../../../../queue/widgets/queue/enqueue_result_toast.dart';

Future<void> generateWithProtection(BuildContext context, WidgetRef ref) async {
  final computer = ref.read(localGenerationProvider);
  if (computer.restoringConnection) {
    await computer.restore();
    if (!context.mounted || computer.phase == LocalPhase.failed) return;
  }
  await submitComputerGeneration(context, ref);
}

/// 只有本次接收的任务成功写入队列索引才确认已提交。
Future<bool> submitComputerGeneration(
  BuildContext context,
  WidgetRef ref, {
  VoidCallback? closePromptEditor,
  CanvasModelEdit? reviewed,
}) async {
  final operations = ref.read(canvasModelOperationsProvider);
  final baseline = reviewed ?? operations.beginEdit();
  if (!baseline.current) return false;
  if (!baseline.computer.connected) {
    AppToast.warning(context, context.l10n.localImage_offline);
    return false;
  }
  if (baseline.original == null) {
    AppToast.warning(context, context.l10n.localImageUnsupportedOperation);
    return false;
  }
  if (hasUnsentCanvasAssistantDraft(ref)) {
    AppToast.info(context, context.l10n.canvasQuick_unsentMessage);
  }
  final dispatch = ref.read(generationDispatchProvider);
  final count = baseline.requestedCount;
  closePromptEditor?.call();
  try {
    final plan = await operations.prepareManual(
      baseline,
      count,
      () => baseline.current,
    );
    final receipt = await dispatch.submit(
      [plan],
      agent: false,
      current: () => true,
    );
    final result = receipt.result;
    if (context.mounted) {
      if (!showEnqueueFailureToast(context, result) && result.accepted == 0) {
        AppToast.warning(context, context.l10n.onlineGallery_queueFullMax);
      }
    }
    return result.outcome == EnqueueOutcome.saved &&
        result.indexSaved &&
        result.queuedTaskIds.isNotEmpty;
  } on FormatException catch (error) {
    if (context.mounted) {
      AppToast.warning(context, conditionFeedback(context.l10n, error));
    }
  } catch (_) {
    if (context.mounted) showEnqueueErrorToast(context);
  }
  return false;
}
