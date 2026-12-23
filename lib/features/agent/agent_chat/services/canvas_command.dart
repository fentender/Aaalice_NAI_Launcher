import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../artwork/canvas_prompt_state.dart';
import '../../../artwork/studio_draft.dart';
import '../../../generation/providers/generation/image_workflow_controller.dart';
import '../../../model_catalog/model_selection.dart';
import '../../../model_catalog/model_recommendations.dart';
import '../../../generation/providers/generation/local_generation_controller.dart';
import '../../../generation/providers/generation/preview_selection_provider.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../agent/agent_types.dart';
import 'creation_command.dart';

/// 画布指令捕获生成配置。浏览到的历史图不作为参数来源。
CreationCommand? canvasCommand(
  WidgetRef ref,
  String instruction, {
  required bool Function() mounted,
  required void Function() updated,
  List<AgentTool>? onlyTools,
  void Function(List<SuggestedModel>)? recommend,
}) {
  final pc = ref.read(localGenerationProvider);
  final workflow = ref.read(imageWorkflowControllerProvider);
  final selected = ref.read(generationPreviewSelectionProvider);
  var params = ref.read(generationParamsNotifierProvider);
  final operation = pc.canvasOperation(workflow, params);
  if (workflow.isEnhance ||
      workflow.isUpscale ||
      pc.canvasParameters(workflow, params) == null) {
    return null;
  }
  final canvasPrompts = ref.read(canvasPromptProvider.notifier);
  var selection = pc.selection;
  var draft = pc.canvasDraft(operation)!;
  var snapshot = pc.canvasParameters(workflow, params)!;
  bool current() =>
      mounted() &&
      pc.selection == selection &&
      ref.read(generationParamsNotifierProvider) == params &&
      ref.read(imageWorkflowControllerProvider) == workflow &&
      ref.read(generationPreviewSelectionProvider) == selected &&
      pc.canvasDraft(operation) == draft &&
      jsonEncode(pc.canvasParameters(workflow, params)?.encode()) ==
          jsonEncode(snapshot.encode());
  bool capture() {
    if (!mounted()) return false;
    final nextParams = ref.read(generationParamsNotifierProvider);
    final nextSnapshot = pc.canvasParameters(workflow, nextParams);
    if (nextSnapshot == null) return false;
    params = nextParams;
    snapshot = nextSnapshot;
    updated();
    return true;
  }

  final options = ModelOptions(
    pc,
    operation,
    localAllowed: !workflow.focusedInpaintEnabled && !workflow.isOutpaint,
  );
  return CreationCommand(
    onlyTools: onlyTools,
    options: onlyTools == null ? options : null,
    recommend: recommend,
    instruction: instruction,
    references: [
      if (onlyTools == null &&
          workflow.mode == ImageWorkflowMode.base &&
          params.sourceImage != null)
        params.sourceImage!,
    ],
    current: current,
    parameters: () => snapshot,
    describe: () {
      final locked = canvasPrompts.lockedSummary();
      return {
        'target': 'canvas',
        'model': selection,
        'operation': operation,
        'positive': params.prompt,
        'negative': params.negativePrompt,
        'locked_terms': locked.all,
        'locked_positive_terms': locked.positive,
        'locked_negative_terms': locked.negative,
      };
    },
    apply: (next) async {
      pc.applyParameters(draft, next);
      return capture();
    },
    selectModel: (id) async {
      var captured = false;
      if (!await selectCanvasModel(
            ref,
            id,
            current: current,
            onApplied: () {
              selection = id;
              final nextDraft = pc.canvasDraft(operation);
              if (nextDraft == null) return;
              draft = nextDraft;
              captured = capture();
            },
          ) ||
          !captured) {
        return false;
      }
      await recordModelUse(id);
      return current();
    },
    switchModel: (request) async {
      final outcome = await selectCanvasModelForAgent(
        pc: pc,
        workflow: workflow,
        input: params,
        mounted: mounted,
        currentWorkflow: () => ref.read(imageWorkflowControllerProvider),
        currentParameters: () => ref.read(generationParamsNotifierProvider),
        request: request,
        current: current,
      );
      if (!outcome.ok) return outcome;
      final modelId = outcome.modelId;
      final workflowId = outcome.workflowId;
      if (modelId == null || workflowId == null) {
        return ModelSwitchOutcome.error(
          'target_changed',
          'The canvas model switch returned no confirmed target.',
        );
      }
      final activeWorkflow = ref.read(imageWorkflowControllerProvider);
      final activeParams = ref.read(generationParamsNotifierProvider);
      final activeOperation = pc.canvasOperation(activeWorkflow, activeParams);
      final actualDraft = pc.canvasDraft(activeOperation);
      final actualParameters = actualDraft?.parameters.withLocks(
        pc.canvasLocks,
      );
      if (!mounted() ||
          activeOperation != operation ||
          pc.selection != modelId ||
          actualDraft == null ||
          actualDraft.model.id != workflowId ||
          actualParameters == null ||
          outcome.parameters == null ||
          jsonEncode(actualParameters.encode()) !=
              jsonEncode(outcome.parameters!.encode())) {
        return ModelSwitchOutcome.error(
          'target_changed',
          'The canvas target changed before the model switch was captured.',
        );
      }
      selection = modelId;
      draft = actualDraft;
      params = activeParams;
      snapshot = actualParameters;
      updated();
      if (!current()) {
        return ModelSwitchOutcome.error(
          'target_changed',
          'The canvas target changed after the model switch was captured.',
        );
      }
      await recordModelUse(modelId);
      return outcome;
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
        () => pc.generateCanvas(workflow, params, task: task, agent: true),
      );
    },
  );
}
