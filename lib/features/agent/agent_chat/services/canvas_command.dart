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
  void capture() {
    params = ref.read(generationParamsNotifierProvider);
    snapshot = pc.canvasParameters(workflow, params)!;
    updated();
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
      capture();
      return true;
    },
    selectModel: (id) async {
      if (!await selectCanvasModel(
        ref,
        id,
        current: current,
        onApplied: () {
          selection = id;
          draft = pc.canvasDraft(operation)!;
          capture();
        },
      )) {
        return false;
      }
      await recordModelUse(id);
      return current();
    },
    editPrompt: (positive, negative) async {
      final applied = canvasPrompts.applyAgentEdit(
        positive: positive,
        negative: negative,
      );
      if (!applied.ok) {
        throw LockedTermsException(applied.violation!);
      }
      capture();
      return true;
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
