import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:nai_launcher/shared/core/platform/platform_capabilities.dart';
import 'package:nai_launcher/shared/core/utils/localization_extension.dart';
import '../../../../data/services/auth_provider.dart';
import '../../../../data/models/queue/replication_task.dart';
import '../../../../data/models/fixed_tag/fixed_tag_usage_snapshot.dart';
import '../../../../data/models/image/image_params.dart';
import '../../../providers/cost_estimate_provider.dart';
import '../../../providers/image_generation_provider.dart';
import '../../../providers/generation/image_workflow_controller.dart';
import '../../../providers/generation/local_generation_controller.dart';
import '../../../../../desktop/presentation/providers/krita/krita_bridge_notifier.dart';
import '../../../providers/replication_queue_provider.dart';
import '../../../utils/asset_protection_guard.dart';
import '../../../widgets/common/app_toast.dart';
import '../../../widgets/queue/enqueue_result_toast.dart';

/// 带资产保护确认的生成入口（经典布局与官网式布局共用）
Future<void> generateWithProtection(BuildContext context, WidgetRef ref) async {
  final computer = ref.read(localGenerationProvider);
  if (computer.restoringConnection) {
    await computer.restore();
    if (!context.mounted || computer.phase == LocalPhase.failed) return;
  }
  if (computer.usesComputer) {
    await submitComputerGeneration(context, ref);
    return;
  }
  final currentParams = ref.read(generationParamsNotifierProvider);
  if (ref.read(generationCooldownProvider).isActive) {
    return;
  }
  if (PlatformCapabilities.current.supportsKritaBridge &&
      ref.read(kritaBridgeNotifierProvider).isBridgeGenerating) {
    AppToast.warning(context, context.l10n.kritaBridge_busyGenerating);
    return;
  }
  if (currentParams.prompt.isEmpty) {
    AppToast.warning(context, context.l10n.generation_pleaseInputPrompt);
    return;
  }
  await submitGenerationWithProtection(context, ref);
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
  if (computer.canvasDraft(computer.canvasOperation(workflow, params)) ==
      null) {
    AppToast.warning(context, context.l10n.localImageUnsupportedOperation);
    return;
  }
  closePromptEditor?.call();
  await computer.generateCanvas(workflow, params);
}

Future<void> enqueueComputerGeneration(
  BuildContext context,
  WidgetRef ref,
) async {
  final params = ref.read(generationParamsNotifierProvider);
  final workflow = ref.read(imageWorkflowControllerProvider);
  final computer = ref.read(localGenerationProvider);
  final queue = ref.read(replicationQueueNotifierProvider.notifier);
  try {
    final snapshot = computer.prepareQueuedCanvas(workflow, params);
    final result = await queue.add(
      ReplicationTask.create(
        prompt: params.prompt,
        negativePrompt: params.negativePrompt,
        applyNegativePrompt: true,
        generationSnapshot: snapshot,
        source: ReplicationTaskSource.local,
      ),
    );
    if (context.mounted) {
      showEnqueueResultToast(
        context,
        result,
        successMessage: context.l10n.queue_taskAdded,
      );
    }
  } on FormatException catch (error) {
    if (context.mounted) {
      AppToast.warning(
        context,
        '${context.l10n.localImage_invalid} · ${error.message}',
      );
    }
  }
}

Future<void> submitGenerationWithProtection(
  BuildContext context,
  WidgetRef ref, {
  VoidCallback? closePromptEditor,
  ({ImageParams params, FixedTagUsageSnapshot fixed, VoidCallback onSubmitted})?
  artwork,
}) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final request = artwork == null
      ? readGenerationPageRequest(container)
      : (artwork.params, const ImageWorkflowState(), 1);
  var accountChanged = false;
  final account = container.listen(
    authNotifierProvider.select((auth) => auth.accountId),
    (_, __) => accountChanged = true,
  );
  try {
    if (closePromptEditor != null) {
      closePromptEditor();
      await Future<void>.delayed(Duration.zero);
    }
    if (!context.mounted || accountChanged) return;
    final confirmed = await AssetProtectionGuard.confirmHighAnlasCost(
      context: context,
      ref: ref,
      estimateCost: () async {
        final cost = await readSettledEstimatedCost(container, request);
        return accountChanged ? null : cost;
      },
    );
    if (!confirmed || !context.mounted || accountChanged) return;
    final (params, workflow, batchSize) = request;
    final generation = ref.read(imageGenerationNotifierProvider.notifier);
    if (artwork != null) {
      generation.generateArtwork(params, artwork.fixed);
      artwork.onSubmitted();
      return;
    }
    generation.generate(
      params,
      batchSizeOverride: batchSize,
      focusedOverride: workflow.focusedSnapshot,
    );
  } finally {
    account.close();
  }
}
