import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/constants/api_constants.dart';
import '../../../character/providers/character_prompt_provider.dart';
import '../../../generation/providers/generation/image_workflow_controller.dart';
import '../../../model_catalog/model_selection.dart';
import '../../../model_catalog/model_recommendations.dart';
import '../../../generation/providers/generation/local_generation_controller.dart';
import '../../../generation/providers/generation/preview_selection_provider.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../agent/agent_types.dart';
import 'creation_command.dart';

/// 手机画布的编辑器与对话面板是同级视图。面板通过当前挂载的编辑器执行修改，
/// 即使编辑器已折叠，也必须按原稿中的锁和来源校验正负词。
final canvasPromptBindingProvider = Provider.autoDispose(
  (_) => CanvasPromptBinding(),
);

class CanvasPromptBinding {
  List<String> Function()? lockedTerms;
  bool Function(String?, String?)? edit;
}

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
  final people = ref.read(characterPromptNotifierProvider);
  var params = ref.read(generationParamsNotifierProvider);
  final operation = pc.canvasOperation(workflow, params);
  if (workflow.isEnhance ||
      workflow.isUpscale ||
      pc.canvasParameters(workflow, params) == null) {
    return null;
  }
  final editor = ref.read(canvasPromptBindingProvider);
  final notifier = ref.read(generationParamsNotifierProvider.notifier);
  var selection = pc.selection;
  var draft = pc.usesComputer ? pc.canvasDraft(operation) : null;
  var snapshot = pc.canvasParameters(workflow, params)!;
  bool current() =>
      mounted() &&
      pc.selection == selection &&
      ref.read(generationParamsNotifierProvider) == params &&
      ref.read(imageWorkflowControllerProvider) == workflow &&
      ref.read(generationPreviewSelectionProvider) == selected &&
      ref.read(characterPromptNotifierProvider) == people &&
      (!pc.usesComputer || pc.canvasDraft(operation) == draft) &&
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
    params,
    canvasCharacters: people.characters.where((c) => c.enabled).length,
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
    describe: () => {
      'target': 'canvas',
      'model': pc.usesComputer ? selection : params.model,
      'operation': operation,
      'positive': params.prompt,
      'negative': params.negativePrompt,
      if (editor.lockedTerms case final locked?) 'locked_terms': locked(),
    },
    apply: (next) async {
      pc.applyParameters(draft, next);
      capture();
      return true;
    },
    selectModel: (id) async {
      final cloud = ImageModels.supportedModels.contains(id);
      final chosen = cloud ? '' : id;
      if (!await selectCanvasModel(
        ref,
        chosen,
        cloud ? id : params.model,
        current: current,
        onApplied: () {
          selection = chosen;
          draft = cloud ? null : pc.canvasDraft(operation);
          capture();
        },
      )) {
        return false;
      }
      await recordModelUse(chosen);
      return current();
    },
    editPrompt: (positive, negative) async {
      if (editor.edit case final edit?) {
        if (!edit(positive, negative)) return false;
      } else {
        if (positive != null) notifier.updatePrompt(positive);
        if (negative != null) notifier.updateNegativePrompt(negative);
      }
      capture();
      return true;
    },
    estimate: (estimator) => pc.usesComputer
        ? Future.value(0)
        : estimator.estimateFresh(params, requestCount: 1),
    generate: (signal) {
      final task = GenerationTask(
        pc.usesComputer
            ? GenerationChannel.computer
            : GenerationChannel.novelAI,
      );
      final batch = ref.read(imagesPerRequestProvider);
      return CreationCommand.run(
        task,
        signal,
        () => pc.usesComputer
            ? pc.generateCanvas(workflow, params, task: task, agent: true)
            : ref
                  .read(imageGenerationNotifierProvider.notifier)
                  .generate(
                    params,
                    task: task,
                    batchSizeOverride: batch,
                    bypassRandomPrompt: true,
                  ),
      );
    },
  );
}
