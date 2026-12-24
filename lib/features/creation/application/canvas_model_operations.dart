import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'canvas_prompt_state.dart';
import 'computer_canvas.dart';
import '../../prompt/domain/studio_draft.dart';
import '../../../infrastructure/gateway/local_image_api.dart';
import '../../../infrastructure/gateway/local_composition.dart';
import '../../generation/data/models/image/image_params.dart';
import '../domain/creation_parameters.dart';
import '../../generation/providers/image_generation_provider.dart';
import 'image_workflow_controller.dart';
import 'model_edit_locks.dart';
import '../../generation/providers/generation/local_generation_controller.dart';
import '../../generation/providers/generation/local_workflow_draft.dart';
import '../../model_catalog/display_recipe.dart';
import '../../model_catalog/model_compatibility.dart';
import '../../model_catalog/workflow_definition.dart';
import '../../prompt/application/studio_library.dart';
import '../../prompt/providers/prompt_config_provider.dart';
import '../../prompt/providers/studio_presets.dart';

final canvasModelOperationsProvider = Provider(CanvasModelOperations.new);

enum CanvasSelectionResult { applied, abandoned, unavailable, locked }

sealed class CanvasAgentPreparation {
  const CanvasAgentPreparation();
}

final class CanvasAgentPreparationRejected extends CanvasAgentPreparation {
  const CanvasAgentPreparationRejected(this.outcome);
  final ModelSwitchOutcome outcome;
}

final class PreparedCanvasAgentEdit extends CanvasAgentPreparation {
  PreparedCanvasAgentEdit._({
    required this.baseline,
    required this.model,
    required this.modelId,
    required this.lockedChanges,
    required this.switchesToTextOnly,
    required ModelSwitchOutcome outcome,
    required StudioDraft? prompt,
    required bool generate,
    required List<String>? outputs,
    required ComputerWorkflowTarget? binding,
    required int destinationRevision,
    required this.composition,
    required this.approvalInputs,
    required this.approvalOutputs,
    required this.approvalComposition,
    required this.definitionRevision,
  }) : _outcome = outcome,
       _prompt = prompt,
       _generate = generate,
       _outputs = outputs,
       _binding = binding,
       _destinationRevision = destinationRevision;

  final CanvasModelEdit baseline;
  final LocalImageModel model;
  final String modelId;
  final Map<String, Object?> lockedChanges;
  final bool switchesToTextOnly;
  final LocalConditions? composition;
  final Map<String, Object> approvalInputs;
  final List<String>? approvalOutputs;
  final LocalConditions? approvalComposition;
  final String definitionRevision;
  final ModelSwitchOutcome _outcome;
  final StudioDraft? _prompt;
  final bool _generate;
  final List<String>? _outputs;
  final ComputerWorkflowTarget? _binding;
  final int _destinationRevision;
  bool _consumed = false;
}

sealed class CanvasAgentApplication {
  const CanvasAgentApplication(this.outcome);
  final ModelSwitchOutcome outcome;
}

final class CanvasAgentApplicationRejected extends CanvasAgentApplication {
  const CanvasAgentApplicationRejected(super.outcome);
}

final class CanvasAgentEditApplied extends CanvasAgentApplication {
  const CanvasAgentEditApplied(super.outcome);
}

final class CanvasAgentGenerationReady extends CanvasAgentApplication {
  const CanvasAgentGenerationReady(super.outcome, this.prepared);
  final PreparedComputerGeneration prepared;
  LocalImageModel get model => prepared.workflow.model;
  LocalWorkflowRequest get request => prepared.request;
}

/// 模型切换所针对的画布版本。手动确认期间也要保留这份版本。
class CanvasModelEdit {
  CanvasModelEdit._(this._ref, this.computer, this.canvas)
    : input = _ref.read(generationParamsNotifierProvider),
      flow = _ref.read(imageWorkflowControllerProvider),
      prompt = _ref.read(canvasPromptProvider).draft,
      selection = canvas.selection,
      pairingTarget = computer.pairingTarget,
      connection = computer.agentConnectionIdentity,
      composition = canvas.conditions,
      locks = Set.unmodifiable(canvas.canvasLocks) {
    operation = canvas.canvasOperation(flow, input);
    original = canvas.canvasDraft(operation);
    _revision = original?.revision;
    before = canvas.canvasParameters(flow, input);
  }

  final Ref _ref;
  final LocalGenerationController computer;
  final ComputerCanvas canvas;
  final ImageParams input;
  final ImageWorkflowState flow;
  final StudioDraft prompt;
  final String? selection;
  final String? pairingTarget;
  final Object? connection;
  final LocalConditions composition;
  final Set<String> locks;
  late final String operation;
  late final LocalWorkflowDraft? original;
  late final int? _revision;
  late final CreationParameters? before;

  bool get current =>
      _ref.mounted &&
      identical(_ref.read(generationParamsNotifierProvider), input) &&
      identical(_ref.read(imageWorkflowControllerProvider), flow) &&
      identical(_ref.read(canvasPromptProvider).draft, prompt) &&
      computer.pairingTarget == pairingTarget &&
      identical(computer.agentConnectionIdentity, connection) &&
      identical(canvas.conditions, composition) &&
      canvas.selection == selection &&
      identical(canvas.canvasDraft(operation), original) &&
      original?.revision == _revision &&
      const SetEquality<String>().equals(canvas.canvasLocks, locks) &&
      const DeepCollectionEquality().equals(
        canvas.canvasParameters(flow, input)?.encode(),
        before?.encode(),
      );

  List<LocalImageModel> _workflowsFor(String model, {String? preferred}) {
    final operation = canvas.canvasOperation(flow, input, model: model);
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
    bool suspendSource = false,
    List<String>? outputs,
    LocalConditions? composition,
    void Function()? onCommitted,
  }) async {
    final published = canvas.publishedWorkflow(model.id);
    if (!targetCurrent() ||
        !current ||
        computer.busy ||
        computer.hasJob ||
        published == null ||
        workflowDefinitionVersion(published) !=
            workflowDefinitionVersion(model)) {
      return false;
    }
    final persistence = canvas.commitCanvasModel(
      selection: selection,
      model: published,
      parameters: parameters,
      prompt: nextPrompt,
      suspendSource: suspendSource,
      outputs: outputs,
      conditions: composition,
    );
    onCommitted?.call();
    await persistence;
    return true;
  }
}

class CanvasModelOperations {
  const CanvasModelOperations(this._ref);

  final Ref _ref;

  CanvasModelEdit beginEdit() => CanvasModelEdit._(
    _ref,
    _ref.read(localGenerationProvider),
    _ref.read(computerCanvasProvider),
  );

  /// 先绑定配对及定义，再做可能等待的抽词。已应用的提示词仍留在画布。
  Future<GenerationOutcome> submitCanvas({
    required CanvasModelEdit baseline,
    required bool Function() current,
    GenerationTask? task,
    bool agent = false,
  }) async {
    final run = task ?? GenerationTask();
    final computer = baseline.computer;
    if (!computer.connected) {
      return run.finish(const GenerationRejected('电脑未连接'));
    }
    if (!computer.canPrepareForeground ||
        _ref.read(imageGenerationNotifierProvider).isBusy) {
      return run.finish(const GenerationBusy());
    }
    if (!current() || !baseline.current || run.cancellationRequested) {
      return run.finish(const GenerationCancelledBeforeStart());
    }
    final draft = baseline.original;
    if (draft == null) {
      return run.finish(const GenerationRejected('当前工作流不支持画布操作'));
    }
    try {
      final binding = computer.captureWorkflow(draft.model);
      var input = baseline.input;
      bool requestCurrent() => current() && !run.cancellationRequested;
      if (!agent &&
          draft.model.canvas?.bindings.containsKey('prompt') == true &&
          _ref.read(randomPromptModeProvider)) {
        final prompt = await _ref
            .read(imageGenerationNotifierProvider.notifier)
            .generateAndApplyRandomPrompt(
              model: input.model,
              current: () =>
                  requestCurrent() &&
                  baseline.current &&
                  _ref.read(randomPromptModeProvider),
            );
        if (!requestCurrent()) {
          return run.finish(const GenerationCancelledBeforeStart());
        }
        if (prompt.isEmpty) {
          return run.finish(const GenerationRejected('抽词没有应用新的提示词'));
        }
        input = _ref.read(generationParamsNotifierProvider);
      }
      final request = baseline.canvas.prepareCanvas(
        baseline.flow,
        input,
        agent: agent,
      );
      final prepared = computer.prepareGeneration(
        request,
        workflow: binding,
        source: GenerationSource.canvas,
      );
      return await computer.submitPrepared(
        prepared,
        task: run,
        agent: agent,
        stillCurrent: current,
      );
    } on LibraryUnavailable {
      return run.finish(const GenerationRejected('当前随机词库不可用'));
    } on UnsupportedRandomPromptModelException {
      return run.finish(const GenerationRejected('当前模型没有匹配的随机词库'));
    } on FormatException catch (error) {
      return run.finish(GenerationRejected(error.message));
    }
  }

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
      edit.canvas.previewDraft(model).parameters.withLocks(edit.locks),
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

  CanvasAgentPreparation planCanvasAgentEdit({
    required CanvasModelEdit baseline,
    required ModelSwitchRequest request,
    String? preferredWorkflowId,
    String? positive,
    String? negative,
  }) => _planAgentEdit(
    edit: baseline,
    request: request,
    preferredWorkflowId: preferredWorkflowId,
    positive: positive,
    negative: negative,
  );

  CanvasAgentPreparation planSharedCanvasGeneration({
    required CanvasModelEdit baseline,
    required LocalImageModel workflow,
    required Map<String, dynamic> inputs,
    List<String>? outputs,
    LocalConditions? composition,
    Set<String> requestedLocked = const {},
  }) {
    final canvas = workflow.canvas;
    if (canvas == null || canvas.operation != 'txt2img') {
      return _reject(
        'unsupported_target',
        'The workflow does not generate text on the shared canvas.',
      );
    }
    if (baseline.operation != 'txt2img' && baseline.operation != 'img2img') {
      return _reject(
        'unsupported_target',
        'The current edit must be closed before using text generation.',
      );
    }
    final positive = inputs[canvas.bindings['prompt']];
    final negative = inputs[canvas.bindings['negative_prompt']];
    if ((positive != null && positive is! String) ||
        (negative != null && negative is! String)) {
      return _reject('invalid_input', 'Canvas prompt inputs must be strings.');
    }
    final bindings = canvas.bindings.values.toSet();
    if (inputs.entries.any(
      (entry) =>
          bindings.contains(entry.key) &&
          entry.key != canvas.bindings['prompt'] &&
          entry.key != canvas.bindings['negative_prompt'],
    )) {
      return _reject(
        'invalid_input',
        'Text generation cannot accept a canvas source image or mask.',
      );
    }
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
      return _reject('invalid_input', 'Invalid creation_mode.');
    }
    if (outputs != null &&
        (outputs.isEmpty ||
            outputs.toSet().length != outputs.length ||
            outputs.any(
              (id) => !workflow.outputs.any((field) => field['id'] == id),
            ))) {
      return _reject('invalid_input', 'Invalid workflow outputs.');
    }
    return _planAgentEdit(
      edit: baseline,
      request: ModelSwitchRequest(
        modelId: canvas.model,
        tier: tier as String?,
        patch: patch,
        explicitLocked: requestedLocked,
      ),
      preferredWorkflowId: workflow.id,
      positive: positive as String?,
      negative: negative as String?,
      generate: true,
      outputs: outputs,
      composition: composition ?? baseline.composition,
      expectedDefinition: WorkflowDefinition.fromModel(workflow).revision,
    );
  }

  CanvasAgentPreparation _planAgentEdit({
    required CanvasModelEdit edit,
    required ModelSwitchRequest request,
    required String? preferredWorkflowId,
    required String? positive,
    required String? negative,
    bool generate = false,
    List<String>? outputs,
    LocalConditions? composition,
    String? expectedDefinition,
  }) {
    if (!edit.current) return CanvasAgentPreparationRejected(_changedTarget());
    final computer = edit.computer;
    if (computer.busy || computer.hasJob) {
      return _reject('generation_busy', 'Finish the current generation first.');
    }
    if (!computer.connected) {
      return _reject(
        'computer_offline',
        'Connect the generation computer first.',
      );
    }
    final flow = edit.flow;
    if (flow.isEnhance ||
        flow.isUpscale ||
        flow.focusedInpaintEnabled ||
        flow.isOutpaint) {
      return _reject(
        'unsupported_target',
        'This canvas operation cannot switch models.',
      );
    }

    final selection = request.modelId;
    if (edit.locks.contains('model') &&
        edit.selection != selection &&
        !request.explicitLocked.contains('model')) {
      return _reject(
        'model_locked',
        'The current canvas model is locked.',
        details: {
          'locked': ['model'],
        },
      );
    }
    final targetOperation = generate
        ? 'txt2img'
        : selection == edit.selection
        ? edit.operation
        : edit.canvas.canvasOperation(flow, edit.input, model: selection);
    final workflowId =
        preferredWorkflowId ??
        (selection == edit.selection ? edit.original?.model.id : null);
    final model = workflowId == null
        ? edit._workflowsFor(selection).singleOrNull
        : edit.canvas.publishedWorkflow(workflowId);
    if (model == null ||
        (model.canvas?.model ?? '#${model.id}') != selection ||
        (model.canvas?.operation ?? 'txt2img') != targetOperation ||
        (!selection.startsWith('#') && !model.agentRunnable) ||
        (generate && workflowDefinitionVersion(model) != expectedDefinition)) {
      return _reject(
        'model_unavailable',
        'The model is unavailable for the current operation.',
        details: {'model': selection, 'operation': targetOperation},
      );
    }

    final destination = edit.canvas.previewDraft(model);
    final tentativeLocks = requestedModelEditLocks(
      request,
      model: edit.selection,
      locks: edit.locks,
      requested: request.explicitLocked,
      previous: edit.before,
      destination: destination.parameters,
    );
    final resolved = ModelChange.resolveForAgent(
      edit.before,
      destination.parameters,
      locks: edit.locks,
      request: ModelSwitchRequest(
        modelId: selection,
        tier: request.tier,
        aspect: request.aspect,
        patch: request.patch,
        explicitLocked: tentativeLocks,
      ),
    );
    if (!resolved.ok) return CanvasAgentPreparationRejected(resolved);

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
        return _reject(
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
    final switchesToTextOnly = generate && edit.operation == 'img2img';
    ComputerWorkflowTarget? binding;
    LocalWorkflowRequest? preview;
    if (generate) {
      try {
        binding = computer.captureWorkflow(model);
        preview = edit.canvas.previewCanvasGeneration(
          workflow: switchesToTextOnly
              ? flow.copyWith(sourceSuspended: true)
              : flow,
          params: edit.input,
          model: model,
          selection: selection,
          parameters: parameters,
          prompt: nextPrompt,
          outputs: outputs,
          composition: composition,
        );
      } on FormatException catch (error) {
        return _reject('invalid_input', error.message);
      }
    }

    final inputs = preview?.inputs ?? parameters.values;
    final bindings = model.canvas?.bindings.values ?? const <String>[];
    final approvalComposition = preview?.conditions ?? composition;
    return PreparedCanvasAgentEdit._(
      baseline: edit,
      model: model,
      modelId: selection,
      lockedChanges: changedModelEditLocks(
        tentativeLocks,
        previousModel: edit.selection,
        nextModel: selection,
        previous: edit.before,
        next: parameters,
      ),
      switchesToTextOnly: switchesToTextOnly,
      outcome: ModelSwitchOutcome.ok(
        modelId: selection,
        workflowId: model.id,
        parameters: parameters,
        autoAdjusted: resolved.autoAdjusted,
      ),
      prompt: nextPrompt,
      generate: generate,
      outputs: outputs == null ? null : List.unmodifiable(outputs),
      binding: binding,
      destinationRevision: destination.revision,
      composition: composition?.frozen(),
      approvalInputs: Map.unmodifiable({
        if (parameters.mode case final mode? when preview == null)
          'creation_mode': mode,
        for (final MapEntry(:key, :value) in inputs.entries)
          if (!bindings.contains(key) &&
              key != 'prompt' &&
              key != 'negative_prompt')
            if (value case String() || num() || bool()) key: value,
      }),
      approvalOutputs: preview?.outputs,
      approvalComposition: approvalComposition == null
          ? null
          : LocalConditions(
              references: List.unmodifiable([
                for (final item in approvalComposition.references)
                  LocalReference(item.id, item.role, item.strength, null),
              ]),
              loras: approvalComposition.loras,
              upscaler: approvalComposition.upscaler,
              upscaleInputs: approvalComposition.upscaleInputs,
            ).frozen(),
      definitionRevision: binding?.revision ?? workflowDefinitionVersion(model),
    );
  }

  Future<CanvasAgentApplication> applyPreparedCanvasEdit(
    PreparedCanvasAgentEdit plan, {
    required bool Function() current,
    Set<String> approvedLocked = const {},
    bool approveTextOnly = false,
    void Function(CanvasModelEdit)? onCommitted,
  }) async {
    if (plan._consumed ||
        !current() ||
        !plan.baseline.current ||
        plan.baseline.canvas.previewDraft(plan.model).revision !=
            plan._destinationRevision) {
      return CanvasAgentApplicationRejected(_changedTarget());
    }
    if (!const SetEquality<String>().equals(
          approvedLocked,
          plan.lockedChanges.keys.toSet(),
        ) ||
        (plan.switchesToTextOnly && !approveTextOnly)) {
      return CanvasAgentApplicationRejected(
        ModelSwitchOutcome.error(
          'confirmation_required',
          'This canvas edit needs approval for the displayed changes.',
          details: {'locked': plan.lockedChanges.keys.toList()},
        ),
      );
    }
    final edit = plan.baseline;
    PreparedComputerGeneration? prepared;
    FormatException? generationFailure;
    if (plan._binding case final binding?) {
      try {
        edit.computer.checkWorkflow(binding);
        if (binding.model.operationVersion != null) {
          await edit.computer.confirmPublishedWorkflow(
            binding,
            agent: true,
            conditions: plan.composition!,
          );
        }
      } on FormatException catch (error) {
        return CanvasAgentApplicationRejected(
          ModelSwitchOutcome.error('target_changed', error.message),
        );
      }
    }
    if (plan._consumed ||
        !current() ||
        !edit.current ||
        edit.canvas.previewDraft(plan.model).revision !=
            plan._destinationRevision) {
      return CanvasAgentApplicationRejected(_changedTarget());
    }
    plan._consumed = true;
    final applied = await edit._commit(
      selection: plan.modelId,
      model: plan.model,
      parameters: plan._outcome.parameters!,
      nextPrompt: plan._prompt,
      suspendSource: plan.switchesToTextOnly,
      outputs: plan._outputs,
      composition: plan.composition,
      targetCurrent: current,
      onCommitted: () {
        final committed = beginEdit();
        if (plan._generate) {
          try {
            final request = committed.canvas.prepareCanvas(
              committed.flow,
              committed.input,
              agent: true,
            );
            prepared = committed.computer.prepareGeneration(
              request,
              workflow: plan._binding!,
              source: GenerationSource.canvas,
            );
          } on FormatException catch (error) {
            generationFailure = error;
          }
        }
        onCommitted?.call(committed);
      },
    );
    if (!applied) return CanvasAgentApplicationRejected(_changedTarget());
    if (!plan._generate) return CanvasAgentEditApplied(plan._outcome);
    if (generationFailure case final error?) {
      return CanvasAgentApplicationRejected(
        ModelSwitchOutcome.error('invalid_input', error.message),
      );
    }
    return CanvasAgentGenerationReady(plan._outcome, prepared!);
  }

  ModelSwitchOutcome _changedTarget() => ModelSwitchOutcome.error(
    'target_changed',
    'The current canvas changed before the model edit was applied.',
  );

  CanvasAgentPreparationRejected _reject(
    String code,
    String message, {
    Map<String, Object?> details = const {},
  }) => CanvasAgentPreparationRejected(
    ModelSwitchOutcome.error(code, message, details: details),
  );
}
