import '../generation/application/generation_parameter_rejection.dart';
import '../generation/application/generation_plan.dart';
import '../generation/providers/generation/local_generation_controller.dart';
import '../generation/providers/generation/local_workflow_draft.dart';
import '../model_catalog/model_compatibility.dart';
import '../model_catalog/workflow_definition.dart';
import '../prompt/domain/studio_presets.dart';
import 'artwork_repository.dart';
import 'creation_store.dart';

/// 作品的基线始终是选中的父版本。后台返回的每批图片都是其子版本。
extension ArtworkGeneration on ArtworkVersion {
  GenerationPlan prepareGeneration(
    LocalGenerationController computer,
    Creation project, {
    required bool agent,
    required GenerationIntent intent,
    List<StudioPreset> presets = const [],
    ComputerWorkflowTarget? reviewed,
  }) {
    if (project.current != work.image.id ||
        progress != work.progress ||
        !available(computer, allowWaiting: true)) {
      throw const FormatException('作品版本或模型已变更');
    }
    var version = this;
    var params = parameters!;
    final model = intent.model ?? modelId;
    if (intent.model != null ||
        intent.values.isNotEmpty ||
        intent.mode != null ||
        intent.ratio != null) {
      if (params.locks.contains('model') && model != modelId) {
        throw const FormatException('作品模型已锁定');
      }
      final target = model == null
          ? null
          : work.modelTarget(changes, computer, model);
      if (target == null) throw const FormatException('作品不支持该模型');
      final result = target.resolveAgent(
        ModelSwitchRequest(
          modelId: model!,
          tier: intent.mode,
          aspect: intent.ratio,
          patch: intent.values,
        ),
      );
      GenerationParameterRejection.checkModelEdit(target.workflow, result);
      params = result.parameters!;
      final next = target.reconcile(changes, presets);
      if (next == null) throw const FormatException('无法保留作品提示词');
      version = work.version(next, computer, candidate: target.binding);
    }
    final workflow = reviewed ?? computer.captureWorkflow(version.workflow!);
    if (agent) {
      intent.checkPromptBindings(WorkflowDefinition.fromModel(workflow.model));
    }
    final input = version.request(
      agent: agent,
      overrides: params,
      composition: intent.conditions(
        version.conditions,
        agentModel: agent ? workflow.model : null,
      ),
    );
    if (computer.canvas.conditionConflict(
          workflow.model,
          input.conditions,
          agent: agent,
        )
        case final conflict?) {
      throw conflict;
    }
    final origin = work.origin(
      version.effective,
      project: project.token,
      revision: project.revision,
    );
    return GenerationPlan(
      workflow: workflow,
      origin: origin,
      request: agent
          ? input.forAgent(workflow.model)
          : computer.validateManualRequest(input, workflow),
      positive: origin.positive,
      negative: origin.negative,
      count: intent.count,
      agent: agent,
      locked: params.locks.contains('batch_size'),
    );
  }
}
