import '../../generation/application/generation_parameter_rejection.dart';
import '../../generation/application/generation_plan.dart';
import '../../model_catalog/model_compatibility.dart';
import '../../model_catalog/workflow_definition.dart';
import 'canvas_model_operations.dart';

/// 这里仅解析画板。预览路径复用切模和提示词保护规则，绝不提交编辑。
extension CanvasGeneration on CanvasModelOperations {
  Future<GenerationPlan> prepareManual(
    CanvasModelEdit edit,
    int? count,
    bool Function() current,
  ) async {
    final prepared = await prepareCanvasRequest(
      reviewed: edit,
      current: current,
    );
    return GenerationPlan(
      workflow: prepared.workflow,
      request: prepared.request,
      positive: prepared.input.prompt,
      negative: prepared.input.negativePrompt,
      agent: false,
      locked: edit.locks.contains('batch_size'),
      count: count,
    );
  }

  GenerationPlan prepareVariant(CanvasModelEdit edit, GenerationIntent intent) {
    final selection = intent.model ?? edit.selection;
    if (selection == null) throw const FormatException('请先选择生图模型');
    final preview = planCanvasAgentEdit(
      baseline: edit,
      request: ModelSwitchRequest(
        modelId: selection,
        tier: intent.mode,
        aspect: intent.ratio,
        patch: intent.values,
      ),
      positive: intent.positive,
      negative: intent.negative,
    );
    if (preview is CanvasAgentPreparationRejected) {
      if (preview.workflow case final workflow?) {
        GenerationParameterRejection.checkModelEdit(workflow, preview.outcome);
      }
      throw FormatException(preview.outcome.message!);
    }
    final plan = preview as PreparedCanvasAgentEdit;
    if (plan.lockedChanges.isNotEmpty) throw const FormatException('不能覆盖锁定的参数');
    intent.checkPromptBindings(WorkflowDefinition.fromModel(plan.model));
    final request = edit.canvas.previewCanvasGeneration(
      workflow: edit.flow,
      params: edit.input,
      model: plan.model,
      selection: selection,
      parameters: plan.parameters,
      prompt: plan.prompt,
      composition: intent.conditions(
        plan.composition ?? edit.canvas.conditionsForModel(selection),
        agentModel: plan.model,
      ),
    );
    final fields = plan.prompt?.presetFields;
    return GenerationPlan(
      workflow: edit.computer.captureWorkflow(plan.model),
      request: request,
      positive: fields?[0] ?? edit.input.prompt,
      negative: fields?[1] ?? edit.input.negativePrompt,
      agent: true,
      locked: edit.locks.contains('batch_size'),
      count: intent.count,
    );
  }
}
