import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'canvas_prompt_state.dart';
import '../../prompt/domain/studio_draft.dart';
import '../../../infrastructure/gateway/local_image_api.dart';
import '../../generation/data/models/image/image_params.dart';
import '../domain/creation_parameters.dart';
import '../../generation/providers/generation/generation_params_notifier.dart';
import 'image_workflow_controller.dart';
import '../../generation/providers/generation/local_generation_controller.dart';
import '../../generation/providers/generation/local_workflow_draft.dart';
import '../../model_catalog/display_recipe.dart';
import '../../model_catalog/model_compatibility.dart';
import '../../prompt/providers/studio_presets.dart';

final canvasModelOperationsProvider = Provider(CanvasModelOperations.new);

typedef SharedCanvasGeneration = ({
  ModelSwitchOutcome outcome,
  LocalImageModel? model,
  LocalWorkflowRequest? request,
});

enum CanvasSelectionResult { applied, abandoned, unavailable, locked }

/// 模型切换所针对的画布版本。手动确认期间也要保留这份版本。
class CanvasModelEdit {
  CanvasModelEdit._(this._ref, this.computer)
    : input = _ref.read(generationParamsNotifierProvider),
      flow = _ref.read(imageWorkflowControllerProvider),
      prompt = _ref.read(canvasPromptProvider).draft,
      selection = computer.canvas.selection,
      locks = Set.unmodifiable(computer.canvas.canvasLocks) {
    operation = computer.canvas.canvasOperation(flow, input);
    original = computer.canvas.canvasDraft(operation);
    before = computer.canvas.canvasParameters(flow, input);
  }

  final Ref _ref;
  final LocalGenerationController computer;
  final ImageParams input;
  final ImageWorkflowState flow;
  final StudioDraft prompt;
  final String? selection;
  final Set<String> locks;
  late final String operation;
  late final LocalWorkflowDraft? original;
  late final CreationParameters? before;

  bool get current =>
      _ref.mounted &&
      identical(_ref.read(generationParamsNotifierProvider), input) &&
      identical(_ref.read(imageWorkflowControllerProvider), flow) &&
      identical(_ref.read(canvasPromptProvider).draft, prompt) &&
      computer.canvas.selection == selection &&
      identical(computer.canvas.canvasDraft(operation), original) &&
      const SetEquality<String>().equals(computer.canvas.canvasLocks, locks) &&
      const DeepCollectionEquality().equals(
        computer.canvas.canvasParameters(flow, input)?.encode(),
        before?.encode(),
      );

  List<LocalImageModel> _workflowsFor(String model, {String? preferred}) {
    final operation = computer.canvas.canvasOperation(
      flow,
      input,
      model: model,
    );
    if (!model.startsWith('#')) {
      return workflowChoices(
        computer.models,
        model,
        operation,
        preferred: preferred,
      );
    }
    if (operation != 'txt2img' || !computer.canvasChoices.containsKey(model)) {
      return const [];
    }
    return computer.models
        .where(
          (workflow) => workflow.canvas == null && '#${workflow.id}' == model,
        )
        .toList();
  }

  Future<bool> _commit({
    required String selection,
    required LocalImageModel model,
    required CreationParameters parameters,
    StudioDraft? nextPrompt,
    required bool Function() targetCurrent,
    void Function()? onCommitted,
  }) async {
    if (!targetCurrent() ||
        !current ||
        computer.busy ||
        computer.hasJob ||
        !computer.models.contains(model)) {
      return false;
    }
    final persistence = computer.canvas.commitCanvasModel(
      selection: selection,
      model: model,
      parameters: parameters,
      prompt: nextPrompt,
    );
    onCommitted?.call();
    await persistence;
    return true;
  }
}

class CanvasModelOperations {
  const CanvasModelOperations(this._ref);

  final Ref _ref;

  CanvasModelEdit beginEdit() =>
      CanvasModelEdit._(_ref, _ref.read(localGenerationProvider));

  Future<CanvasSelectionResult> selectModel({
    required String modelId,
    required bool Function() current,
    required Future<LocalImageModel?> Function(List<LocalImageModel>) choose,
    required Future<bool> Function(ModelChange) confirm,
    DisplayRecipe? recipe,
    void Function()? onApplied,
  }) async {
    final edit = beginEdit();
    if (!current() || edit.computer.busy || edit.computer.hasJob) {
      return CanvasSelectionResult.abandoned;
    }
    if (recipe != null &&
        edit.selection != modelId &&
        edit.locks.contains('model')) {
      return CanvasSelectionResult.locked;
    }
    final choices = edit._workflowsFor(
      modelId,
      preferred: recipe?.workflow.id ?? edit.original?.model.id,
    );
    if (choices.isEmpty ||
        edit.flow.focusedInpaintEnabled ||
        edit.flow.isOutpaint) {
      return CanvasSelectionResult.unavailable;
    }
    final model = choices.length == 1 ? choices.single : await choose(choices);
    if (model == null || !current() || !edit.current) {
      return CanvasSelectionResult.abandoned;
    }
    final migration = ModelChange.prepare(
      edit.before,
      LocalWorkflowDraft(model).parameters.withLocks(edit.locks),
    );
    final CreationParameters parameters;
    try {
      parameters = recipe?.apply(migration.parameters) ?? migration.parameters;
    } on FormatException {
      return CanvasSelectionResult.locked;
    }
    StudioDraft? prompt;
    final positive = recipe?.prompt('prompt');
    final negative = recipe?.prompt('negative_prompt');
    if (positive != null || negative != null) {
      final check = edit.prompt.checkPromptsEdit(
        positive: positive,
        negative: negative,
        protectIncomplete: false,
      );
      if (check.violation != null) return CanvasSelectionResult.locked;
      prompt = check.draft;
    }
    if (!await confirm(migration)) return CanvasSelectionResult.abandoned;
    final applied = await edit._commit(
      selection: modelId,
      model: model,
      parameters: parameters,
      nextPrompt: prompt,
      targetCurrent: current,
      onCommitted: onApplied,
    );
    return applied
        ? CanvasSelectionResult.applied
        : CanvasSelectionResult.abandoned;
  }

  Future<ModelSwitchOutcome> editCanvasForAgent({
    required ModelSwitchRequest request,
    required bool Function() current,
    String? preferredWorkflowId,
    String? positive,
    String? negative,
    CanvasModelEdit? baseline,
    void Function(CanvasModelEdit)? onCommitted,
  }) async {
    final result = await _applyAgentEdit(
      edit: baseline ?? beginEdit(),
      request: request,
      current: current,
      preferredWorkflowId: preferredWorkflowId,
      positive: positive,
      negative: negative,
      prepareGeneration: false,
      onCommitted: onCommitted,
    );
    return result.outcome;
  }

  Future<SharedCanvasGeneration?> prepareSharedCanvasGeneration({
    required LocalImageModel workflow,
    required Map<String, dynamic> inputs,
    required bool Function() current,
    CanvasModelEdit? baseline,
  }) async {
    final canvas = workflow.canvas;
    if (canvas?.operation != 'txt2img' ||
        inputs.values.any((value) => value is Uint8List || value is Map)) {
      return null;
    }
    final edit = baseline ?? beginEdit();
    if (edit.operation != 'txt2img') return null;
    final positive = inputs[canvas!.bindings['prompt']];
    final negative = inputs[canvas.bindings['negative_prompt']];
    if (positive != null && positive is! String ||
        negative != null && negative is! String) {
      return _error('invalid_input', 'Canvas prompt inputs must be strings.');
    }
    final bindings = canvas.bindings.values.toSet();
    final patch = <String, Object>{
      for (final entry in inputs.entries)
        if (!bindings.contains(entry.key))
          if (entry.value case final Object value) entry.key: value,
    };
    final tier = workflow.creationModes.isEmpty
        ? null
        : patch.remove('creation_mode');
    if (tier != null &&
        (tier is! String || !workflow.creationModes.containsKey(tier))) {
      return _error('invalid_input', 'Invalid creation_mode.');
    }
    return _applyAgentEdit(
      edit: edit,
      request: ModelSwitchRequest(
        modelId: canvas.model,
        tier: tier as String?,
        patch: patch,
      ),
      current: current,
      preferredWorkflowId: workflow.id,
      positive: positive as String?,
      negative: negative as String?,
      prepareGeneration: true,
    );
  }

  Future<SharedCanvasGeneration> _applyAgentEdit({
    required CanvasModelEdit edit,
    required ModelSwitchRequest request,
    required bool Function() current,
    required String? preferredWorkflowId,
    required String? positive,
    required String? negative,
    required bool prepareGeneration,
    void Function(CanvasModelEdit)? onCommitted,
  }) async {
    if (!current() || !edit.current) return _changedTarget();
    final computer = edit.computer;
    if (computer.busy || computer.hasJob) {
      return _error('generation_busy', 'Finish the current generation first.');
    }
    if (!computer.connected) {
      return _error(
        'computer_offline',
        'Connect the generation computer first.',
      );
    }
    final flow = edit.flow;
    if (flow.isEnhance ||
        flow.isUpscale ||
        flow.focusedInpaintEnabled ||
        flow.isOutpaint) {
      return _error(
        'unsupported_target',
        'This canvas operation cannot switch models.',
      );
    }
    final selection = request.modelId;
    if (edit.locks.contains('model') &&
        edit.selection != selection &&
        !request.explicitLocked.contains('model')) {
      return _error(
        'model_locked',
        'The current canvas model is locked.',
        details: {
          'locked': ['model'],
        },
      );
    }
    final model = edit
        ._workflowsFor(selection, preferred: preferredWorkflowId)
        .singleOrNull;
    if (model == null ||
        (!selection.startsWith('#') && !model.agentRunnable) ||
        (prepareGeneration && model.id != preferredWorkflowId)) {
      return _error(
        'model_unavailable',
        'The model is unavailable for the current operation.',
        details: {'model': selection, 'operation': edit.operation},
      );
    }
    final destination = LocalWorkflowDraft(model).parameters;
    final resolved = ModelChange.resolveForAgent(
      edit.before,
      destination,
      locks: edit.locks,
      request: request,
    );
    if (!resolved.ok) return (outcome: resolved, model: null, request: null);
    StudioDraft? nextPrompt;
    if (positive != null || negative != null) {
      final prompts = _ref.read(canvasPromptProvider.notifier);
      final targetKey = studioModel(model.canvas?.model, workflow: model.id);
      final check = edit.prompt.checkPromptsEdit(
        positive: positive,
        negative: negative,
        fixedTerms: (index) => {
          ...prompts.fixedTermsFor(index),
          ...CanvasPromptNotifier.canvasFixedTerms(
            _ref,
            index,
            modelKey: targetKey,
            modelSelection: selection,
          ),
        },
      );
      if (check.violation case final violation?) {
        return _error(
          'locked_terms_violation',
          violation.describe(),
          details: {
            'locked_terms': [
              ...violation.removedTerms,
              ...violation.lockedGroups,
            ],
          },
        );
      }
      nextPrompt = check.draft;
    }
    final parameters = resolved.parameters!;
    LocalWorkflowRequest? snapshot;
    if (prepareGeneration) {
      try {
        snapshot = computer.canvas
            .previewCanvasGeneration(
              workflow: flow,
              params: edit.input,
              model: model,
              selection: selection,
              parameters: parameters,
              prompt: nextPrompt,
            )
            .forAgent(model);
      } on FormatException catch (error) {
        return _error('invalid_input', error.message);
      }
    }
    final applied = await edit._commit(
      selection: selection,
      model: model,
      parameters: parameters,
      nextPrompt: nextPrompt,
      targetCurrent: current,
      onCommitted: onCommitted == null ? null : () => onCommitted(beginEdit()),
    );
    if (!applied) return _changedTarget();
    return (
      outcome: ModelSwitchOutcome.ok(
        modelId: selection,
        workflowId: model.id,
        parameters: parameters,
        autoAdjusted: resolved.autoAdjusted,
      ),
      model: model,
      request: snapshot,
    );
  }

  SharedCanvasGeneration _changedTarget() => _error(
    'target_changed',
    'The current canvas changed before the model edit was applied.',
  );

  SharedCanvasGeneration _error(
    String code,
    String message, {
    Map<String, Object?> details = const {},
  }) => (
    outcome: ModelSwitchOutcome.error(code, message, details: details),
    model: null,
    request: null,
  );
}
