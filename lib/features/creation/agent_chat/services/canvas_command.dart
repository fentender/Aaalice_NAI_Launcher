import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/canvas_prompt_state.dart';
import '../../../prompt/domain/studio_draft.dart';
import '../../application/image_workflow_controller.dart';
import '../../../model_catalog/model_selection.dart';
import '../../../model_catalog/model_recommendations.dart';
import '../../../generation/providers/generation/preview_selection_provider.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../../agent/agent/agent_types.dart';
import '../../application/canvas_model_operations.dart';
import 'creation_command.dart';
import 'canvas_agent_tool_plan.dart';

/// 画布指令捕获生成配置。浏览到的历史图不作为参数来源。
CreationCommand? canvasCommand(
  WidgetRef ref,
  String instruction, {
  required bool Function() mounted,
  required void Function() updated,
  List<AgentTool>? onlyTools,
  void Function(List<SuggestedModel>)? recommend,
}) {
  final operations = ref.read(canvasModelOperationsProvider);
  var edit = operations.beginEdit();
  final pc = edit.computer;
  final workflow = edit.flow;
  final selected = ref.read(generationPreviewSelectionProvider);
  final operation = edit.operation;
  if (workflow.isEnhance || workflow.isUpscale || edit.before == null) {
    return null;
  }
  final canvasPrompts = ref.read(canvasPromptProvider.notifier);
  bool current() =>
      mounted() &&
      ref.read(generationPreviewSelectionProvider) == selected &&
      edit.current;
  bool capture() {
    if (!mounted()) return false;
    edit = operations.beginEdit();
    updated();
    return current();
  }

  final options = ModelOptions(
    pc,
    operation,
    localAllowed: !workflow.focusedInpaintEnabled && !workflow.isOutpaint,
  );
  return CreationCommand(
    onlyTools: onlyTools,
    allowsCanvasEnqueue: onlyTools == null,
    options: onlyTools == null ? options : null,
    recommend: recommend,
    instruction: instruction,
    references: [
      if (onlyTools == null &&
          workflow.mode == ImageWorkflowMode.base &&
          !workflow.sourceSuspended &&
          edit.input.sourceImage != null)
        edit.input.sourceImage!,
    ],
    current: current,
    parameters: () => edit.before,
    describe: () {
      final locked = canvasPrompts.lockedSummary();
      return {
        'target': 'canvas',
        'model': edit.selection,
        'operation': operation,
        'positive': edit.input.prompt,
        'negative': edit.input.negativePrompt,
        'locked_terms': locked.all,
        'locked_positive_terms': locked.positive,
        'locked_negative_terms': locked.negative,
      };
    },
    apply: (next) async {
      pc.canvas.applyParameters(edit.original!, next);
      return capture();
    },
    prepareModelSwitch: (request, requestedLocks, applied) {
      final preparation = operations.planCanvasAgentEdit(
        baseline: edit,
        request: ModelSwitchRequest(
          modelId: request.modelId,
          tier: request.tier,
          aspect: request.aspect,
          patch: request.patch,
          explicitLocked: requestedLocks,
        ),
      );
      return canvasAgentToolPlan(
        operations,
        preparation,
        current: current,
        onCommitted: (next) {
          edit = next;
          if (mounted()) updated();
        },
        complete: (result, _) async {
          await recordModelUse(result.outcome.modelId!);
          return applied();
        },
      );
    },
    editPrompt: (positive, negative) async {
      final applied = canvasPrompts.applyAgentEdit(
        positive: positive,
        negative: negative,
      );
      if (!applied.ok) {
        throw LockedTermsException(applied.violation!);
      }
      return capture();
    },
    generate: (signal) {
      final task = GenerationTask();
      return CreationCommand.run(
        task,
        signal,
        () => operations.submitCanvas(
          baseline: edit,
          current: current,
          task: task,
          agent: true,
        ),
      );
    },
  );
}
