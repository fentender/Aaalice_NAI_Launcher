import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'canvas_prompt_state.dart';
import 'computer_canvas.dart';
import '../../prompt/domain/studio_draft.dart';
import '../../../infrastructure/gateway/local_image_api.dart';
import '../../../infrastructure/gateway/local_composition.dart';
import '../../../core/utils/decoded_image_size.dart';
import '../../generation/data/models/image/image_params.dart';
import '../domain/creation_parameters.dart';
import '../../generation/providers/image_generation_provider.dart';
import 'image_workflow_controller.dart';
import 'model_edit_locks.dart';
import '../../generation/providers/generation/local_generation_controller.dart';
import '../../generation/providers/generation/local_workflow_draft.dart';
import '../../generation/providers/generation/lora_suggestions.dart';
import '../../model_catalog/display_recipe.dart';
import '../../model_catalog/model_compatibility.dart';
import '../../model_catalog/workflow_definition.dart';
import '../../prompt/application/studio_library.dart';
import '../../prompt/providers/prompt_config_provider.dart';
import '../../prompt/providers/studio_presets.dart';
import '../domain/creation_lora_choices.dart';
import '../domain/lora_selection.dart';

export '../domain/creation_lora_choices.dart';
export '../domain/lora_selection.dart' show LoraSelection;

final canvasModelOperationsProvider = Provider(CanvasModelOperations.new);

enum CanvasSelectionResult { applied, abandoned, unavailable, locked }

enum CreationEditStatus { applied, stale, rejected, locked }

final class CreationEditResult {
  const CreationEditResult(this.status, [this._reason]) : conditionError = null;
  const CreationEditResult.invalidConditions(this.conditionError)
    : status = CreationEditStatus.rejected,
      _reason = null;

  final CreationEditStatus status;
  final String? _reason;
  final FormatException? conditionError;
  String? get reason => conditionError?.message ?? _reason;
  bool get applied => status == CreationEditStatus.applied;
}

final class CanvasImageUses {
  const CanvasImageUses({
    this.allowsSource = false,
    this.allowsMask = false,
    this.roles = const [],
    this.referenceLimit = 0,
  });

  final bool allowsSource, allowsMask;
  final List<LocalConditionOption> roles;
  final int referenceLimit;
}

final class CanvasCreationSnapshot {
  CanvasCreationSnapshot._(CanvasModelEdit edit)
    : modelId = edit.selection,
      operation = edit.operation,
      prompt = edit.prompt,
      parameters = edit.before,
      conditions = edit.composition,
      loras = edit.selectedLoras;

  final String? modelId;
  final String operation;
  final StudioDraft prompt;
  final CreationParameters? parameters;
  final LocalConditions conditions;
  final List<LoraSelection> loras;
}

final class CanvasCreationChange {
  CanvasCreationChange._(
    CanvasModelEdit before,
    CanvasModelEdit after,
    this.undo,
  ) : before = CanvasCreationSnapshot._(before),
      after = CanvasCreationSnapshot._(after);

  final CanvasCreationSnapshot before, after;
  final Future<bool> Function() undo;
}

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
      selectedLoras = canvas.selectedLoras,
      _loraMemory = canvas.loraMemory,
      _receiptOperation = canvas.receiptOperation,
      locks = Set.unmodifiable(canvas.canvasLocks) {
    operation = canvas.canvasOperation(flow, input);
    original = canvas.canvasDraft(operation);
    _revision = original?.revision;
    before = canvas.canvasParameters(flow, input);
    _outputs = [
      if (original case final draft?)
        for (final output in draft.model.outputs)
          if (draft.includesOutput(output['id'] as String))
            output['id'] as String,
    ];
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
  final List<LoraSelection> selectedLoras;
  final LoraMemory _loraMemory;
  final String? _receiptOperation;
  int get activeLoraCount => selectedLoras.where((item) => item.enabled).length;
  final Set<String> locks;
  late final String operation;
  late final LocalWorkflowDraft? original;
  late final int? _revision;
  late final CreationParameters? before;
  late final List<String> _outputs;

  bool get current =>
      _ref.mounted &&
      identical(_ref.read(generationParamsNotifierProvider), input) &&
      identical(_ref.read(imageWorkflowControllerProvider), flow) &&
      identical(_ref.read(canvasPromptProvider).draft, prompt) &&
      computer.pairingTarget == pairingTarget &&
      identical(computer.agentConnectionIdentity, connection) &&
      identical(canvas.conditions, composition) &&
      identical(canvas.selectedLoras, selectedLoras) &&
      canvas.selection == selection &&
      identical(canvas.canvasDraft(operation), original) &&
      original?.revision == _revision &&
      const SetEquality<String>().equals(canvas.canvasLocks, locks) &&
      const DeepCollectionEquality().equals(
        canvas.canvasParameters(flow, input)?.encode(),
        before?.encode(),
      );

  List<LocalImageModel> _workflowsFor(String model, {String? operation}) {
    final op = operation ?? canvas.canvasOperation(flow, input, model: model);
    if (!model.startsWith('#')) {
      return workflowChoices(computer.models, model, op);
    }
    if (op != 'txt2img' || !computer.canvasChoices.containsKey(model)) {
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
    List<LoraSelection>? loras,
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
      loras: loras,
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

  CanvasCreationChange creationChange(
    CanvasModelEdit before,
    CanvasModelEdit after, {
    required bool Function() attached,
  }) {
    // 输出选择由可能随后被编辑的工作流草稿持有，需要在编辑前捕获。
    return CanvasCreationChange._(before, after, () async {
      final original = before.original;
      final model = original == null
          ? null
          : before.canvas.publishedWorkflow(original.model.id);
      final parameters = before.before;
      final selection = before.selection;
      if (!after.current ||
          !attached() ||
          !after.computer.canPrepareForeground ||
          !identical(before.flow, after.flow) ||
          model == null ||
          parameters == null ||
          selection == null ||
          workflowDefinitionVersion(model) !=
              workflowDefinitionVersion(original!.model)) {
        return false;
      }
      await before.canvas.commitCanvasModel(
        selection: selection,
        model: model,
        parameters: parameters,
        prompt: before.prompt,
        conditions: before.composition,
        outputs: before._outputs,
        restoreMemory: before._loraMemory,
        receiptOperation: before._receiptOperation,
      );
      return true;
    });
  }

  List<LocalConditionOption> supportedLoras(
    String modelId, {
    String? operation,
    bool agent = false,
  }) {
    final computer = _ref.read(localGenerationProvider);
    return [
      ...{
        for (final model in computer.publishedWorkflows)
          if ((model.operationVersion?.model ?? model.canvas?.model) ==
                  modelId &&
              (operation == null ||
                  (model.operationVersion?.operation ??
                          model.canvas?.operation) ==
                      operation))
            for (final item
                in model.composition?.loras.values ??
                    const <LocalConditionOption>[])
              if (!agent || item.agent) item.id: item,
      }.values,
    ];
  }

  CanvasImageUses imageUses(CanvasModelEdit baseline) {
    final selection = baseline.selection;
    if (selection == null ||
        !baseline.current ||
        !baseline.computer.connected) {
      return const CanvasImageUses();
    }
    final cap = baseline.original?.model.composition;
    return CanvasImageUses(
      allowsSource: baseline
          ._workflowsFor(selection, operation: 'img2img')
          .isNotEmpty,
      allowsMask: baseline
          ._workflowsFor(selection, operation: 'inpaint')
          .isNotEmpty,
      roles: List.unmodifiable(
        cap?.roles.values ?? const <LocalConditionOption>[],
      ),
      referenceLimit: cap?.referenceLimit ?? 0,
    );
  }

  Future<CreationEditResult> applyImages({
    required CanvasModelEdit baseline,
    required bool Function() current,
    required Uint8List? source,
    required Uint8List? mask,
    required List<LocalReference> references,
    bool? strictMask,
    bool activateSource = false,
  }) async {
    if (!baseline.current ||
        !current() ||
        !baseline.computer.canPrepareForeground) {
      return const CreationEditResult(CreationEditStatus.stale);
    }
    final selection = baseline.selection;
    if (selection == null ||
        baseline.flow.focusedInpaintEnabled ||
        baseline.flow.isOutpaint ||
        !{'txt2img', 'img2img', 'inpaint'}.contains(baseline.operation)) {
      return const CreationEditResult(
        CreationEditStatus.rejected,
        '当前画布不能修改生成图片',
      );
    }
    final sourceChanged = !identical(source, baseline.input.sourceImage);
    final maskChanged = !identical(mask, baseline.input.maskImage);
    final changeSource = sourceChanged || maskChanged || activateSource;
    final operation = !changeSource
        ? baseline.operation
        : mask != null
        ? 'inpaint'
        : source != null
        ? 'img2img'
        : 'txt2img';
    final model = baseline
        ._workflowsFor(selection, operation: operation)
        .singleOrNull;
    if (model == null || (mask != null && source == null)) {
      return const CreationEditResult(
        CreationEditStatus.rejected,
        '当前模型不支持所选画布操作',
      );
    }
    final size = source == null
        ? null
        : DecodedImageSize.readDeclaredSize(source);
    if ((source != null && changeSource && size == null) ||
        (mask != null &&
            changeSource &&
            DecodedImageSize.readDeclaredSize(mask) != size)) {
      return const CreationEditResult(
        CreationEditStatus.rejected,
        '原图和蒙版的尺寸不一致或无法读取',
      );
    }
    if (changeSource && size != null && baseline.locks.contains('ratio')) {
      final before = baseline.before;
      if (CreationParameters.aspectRatio(size.$1, size.$2) !=
          CreationParameters.aspectRatio(before?.width, before?.height)) {
        return const CreationEditResult(CreationEditStatus.locked);
      }
    }
    final candidate = baseline.selectedLoras
        .forConditions(
          LocalConditions(
            references: references,
            upscaler: baseline.composition.upscaler,
            upscaleInputs: baseline.composition.upscaleInputs,
          ),
        )
        .frozen();
    final conflict = baseline.canvas.conditionConflict(model, candidate);
    if (conflict != null) {
      return CreationEditResult.invalidConditions(conflict);
    }
    if (!baseline.current || !current()) {
      return const CreationEditResult(CreationEditStatus.stale);
    }
    if (changeSource) {
      final flow = _ref.read(imageWorkflowControllerProvider.notifier);
      baseline.canvas.clearReceiptOperation();
      if (source == null) {
        flow.clearSourceImage();
      } else {
        if (sourceChanged || baseline.flow.sourceSuspended) {
          flow.replaceSourceImage(
            source,
            sourceWidth: size!.$1,
            sourceHeight: size.$2,
            autoAdapt: false,
          );
        }
        if (mask == null) {
          flow.enterBaseMode(clearMask: true);
        } else {
          flow.enterInpaintMode();
          flow.onMaskChanged(mask);
        }
      }
    }
    final draft = baseline.canvas.canvasDraft(operation)!;
    if (strictMask != null && mask != null) draft.strictMask = strictMask;
    await baseline.canvas.editConditions(candidate, replaceActiveLoras: false);
    return const CreationEditResult(CreationEditStatus.applied);
  }

  List<CreationLoraChoice> loraChoices(
    CanvasModelEdit baseline, {
    String? modelId,
    List<LoraSelection>? selections,
    LocalReference? subject,
    bool agent = false,
  }) {
    final selectedModel = modelId ?? baseline.selection;
    if (selectedModel == null) return const [];
    final current = selectedModel == baseline.selection;
    final model = current
        ? baseline.original?.model
        : baseline._workflowsFor(selectedModel).singleOrNull;
    final saved =
        selections ??
        (current
            ? baseline.selectedLoras
            : baseline.canvas.lorasFor(selectedModel));
    final ready = baseline.current && baseline.computer.connected;
    return [
      for (final id in {
        ...?model?.composition?.loras.keys,
        for (final item in saved) item.id,
      })
        CreationLoraChoice.evaluate(
          id: id,
          capability: model?.composition,
          conditions: _withSubject(baseline.composition, subject),
          selections: saved,
          agent: agent,
          ready: ready,
        ),
    ];
  }

  LoraSuggestions loraSuggestionsFor(CanvasModelEdit baseline) =>
      LoraSuggestions(
        baseline.computer.registry,
        baseline.before,
        options: baseline.original?.model.composition?.loras.values ?? const [],
      );

  Future<CreationEditResult> applyLoras({
    required CanvasModelEdit baseline,
    required List<LoraSelection> selections,
    required bool Function() current,
    LoraSuggestions? suggestions,
    LocalReference? subject,
    bool agent = false,
    void Function()? onCommitted,
  }) => _applyConditions(
    baseline: baseline,
    conditions: _withSubject(baseline.composition, subject),
    selections: List.unmodifiable(selections),
    current: current,
    suggestions: suggestions,
    agent: agent,
    onCommitted: onCommitted,
  );

  LocalConditions _withSubject(
    LocalConditions conditions,
    LocalReference? subject,
  ) => subject == null
      ? conditions
      : LocalConditions(
          references: [
            for (final item in conditions.references)
              if (item.role != 'subject') item,
            subject,
          ],
          loras: conditions.loras,
          upscaler: conditions.upscaler,
          upscaleInputs: conditions.upscaleInputs,
        );

  Future<CreationEditResult> editConditions({
    required CanvasModelEdit baseline,
    required LocalConditions conditions,
    required bool Function() current,
    LoraSuggestions? suggestions,
    bool agent = false,
    bool replaceActiveLoras = false,
  }) => _applyConditions(
    baseline: baseline,
    conditions: conditions,
    selections: replaceActiveLoras
        ? baseline.selectedLoras.replaceEnabled(conditions.loras)
        : null,
    current: current,
    suggestions: suggestions,
    agent: agent,
  );

  Future<CreationEditResult> _applyConditions({
    required CanvasModelEdit baseline,
    required LocalConditions conditions,
    required List<LoraSelection>? selections,
    required bool Function() current,
    required LoraSuggestions? suggestions,
    required bool agent,
    void Function()? onCommitted,
  }) async {
    if (!baseline.current ||
        !current() ||
        !baseline.computer.canPrepareForeground) {
      return const CreationEditResult(CreationEditStatus.stale);
    }
    final draft = baseline.original;
    if (draft == null || baseline.selection == null) {
      return const CreationEditResult(CreationEditStatus.rejected, '组合条件不可用');
    }
    if (conditions.references.any((item) => item.role == 'subject') &&
        draft.model.composition?.roles['subject'] == null) {
      return const CreationEditResult(
        CreationEditStatus.rejected,
        '参考用途不可用：subject',
      );
    }
    final ordered = selections == null
        ? baseline.selectedLoras
        : selections.withPublishedResources(draft.model.composition);
    if (ordered.map((item) => item.id).toSet().length != ordered.length) {
      return const CreationEditResult(CreationEditStatus.rejected, 'LoRA 重复');
    }
    if (agent) {
      bool restricted(LoraSelection item) =>
          draft.model.composition?.loras[item.id]?.agent != true;
      final before = baseline.selectedLoras
          .where(restricted)
          .map((item) => item.toJson())
          .toList();
      final after = ordered
          .where(restricted)
          .map((item) => item.toJson())
          .toList();
      if (!const DeepCollectionEquality().equals(before, after)) {
        return const CreationEditResult(
          CreationEditStatus.rejected,
          'LoRA 不可由助手修改',
        );
      }
    }
    final projected = ordered.forConditions(conditions);
    final conflict = baseline.canvas.conditionConflict(
      draft.model,
      projected,
      agent: agent,
    );
    if (conflict != null) {
      // 暂停或移除仍需可用，否则目录更新后无法逐项清理失效配置。
      final before = baseline.composition.loras
          .map((item) => item.toJson())
          .toList();
      final after = projected.loras.map((item) => item.toJson()).toList();
      final removing =
          identical(conditions, baseline.composition) &&
          (after.length < before.length ||
              ordered.length < baseline.selectedLoras.length) &&
          after.every(
            (item) =>
                before.any((old) => const MapEquality().equals(old, item)),
          );
      if (!removing) {
        return CreationEditResult.invalidConditions(conflict);
      }
    }

    StudioDraft? prompt;
    if (suggestions?.hasTriggers == true) {
      final editor = _ref.read(canvasPromptProvider.notifier);
      prompt = editor
          .checkPromptsEdit(
            positive: suggestions!.withTriggers(
              baseline.prompt.fields.first,
              projected.loras,
            ),
          )
          .draft;
      if (prompt == null) {
        return const CreationEditResult(CreationEditStatus.locked);
      }
    }
    final persistence = baseline.canvas.editConditions(
      projected,
      loras: selections,
      replaceActiveLoras: false,
      draft: draft,
      parameters: suggestions?.appliedParameters,
      prompt: prompt,
    );
    onCommitted?.call();
    await persistence;
    return const CreationEditResult(CreationEditStatus.applied);
  }

  /// 入队和审批只能使用同一份已解析请求，抽词不写入现场画布。
  Future<
    ({
      LocalWorkflowRequest request,
      ComputerWorkflowTarget workflow,
      ImageParams input,
    })
  >
  prepareCanvasForQueue({bool Function()? current}) async {
    final baseline = beginEdit();
    final computer = baseline.computer;
    final model = baseline.original?.model;
    if (!computer.connected || model == null) {
      throw const FormatException('当前模型不支持所选画布操作');
    }
    final workflow = computer.captureWorkflow(model);
    bool valid() => baseline.current && current?.call() != false;
    if (!valid()) throw const FormatException('画布已变更，请重新确认');
    var input = baseline.input;
    if (model.canvas?.bindings.containsKey('prompt') == true &&
        _ref.read(randomPromptModeProvider)) {
      final StudioDraft? draw;
      try {
        draw = await _ref
            .read(canvasPromptProvider.notifier)
            .prepareRandomDraw(
              model: input.model,
              current: () => valid() && _ref.read(randomPromptModeProvider),
            );
      } on LibraryUnavailable {
        throw const FormatException('当前随机词库不可用');
      } on UnsupportedRandomPromptModelException {
        throw const FormatException('当前模型没有匹配的随机词库');
      }
      if (!valid()) throw const FormatException('画布已变更，请重新确认');
      if (draw == null) throw const FormatException('抽词没有应用新的提示词');
      input = input.copyWith(prompt: draw.presetFields.first);
    }
    final request = baseline.canvas.prepareCanvas(baseline.flow, input);
    return (
      request: computer.validateManualRequest(request, workflow),
      workflow: workflow,
      input: input,
    );
  }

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
      return run.finish(const GenerationRejected('当前模型不支持所选画布操作'));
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
      return run.finish(GenerationRejected(error.message, cause: error));
    }
  }

  Future<CanvasSelectionResult> selectModel({
    required String modelId,
    required bool Function() current,
    required Future<bool> Function(ModelChange) confirm,
    DisplayRecipe? recipe,
    void Function()? onApplied,
  }) => _selectModel(
    beginEdit(),
    modelId: modelId,
    current: current,
    confirm: confirm,
    recipe: recipe,
    onApplied: onApplied,
  );

  Future<CreationEditResult> addLoraFromShowroom({
    required CanvasModelEdit baseline,
    required String modelId,
    required String loraId,
    required bool Function() current,
    required Future<bool> Function(ModelChange) confirm,
  }) async {
    if (!baseline.current ||
        !current() ||
        !baseline.computer.canPrepareForeground) {
      return const CreationEditResult(CreationEditStatus.stale);
    }
    final candidate = loraChoices(
      baseline,
      modelId: modelId,
    ).where((item) => item.id == loraId).singleOrNull;
    if (candidate == null || !candidate.canAdd) {
      if (candidate?.resourceChange case final change?) {
        return CreationEditResult.invalidConditions(change);
      }
      return CreationEditResult(
        CreationEditStatus.rejected,
        candidate?.reason ?? 'LoRA 不可用：$loraId',
      );
    }
    final option = candidate.option!;
    final previous = baseline.canvas.lorasFor(modelId);
    final retained = previous.where((item) => item.id == loraId).singleOrNull;
    final selections =
        <LoraSelection>[
          for (final item in previous)
            if (item.id == loraId) LoraSelection(item.configuration) else item,
          if (retained == null)
            LoraSelection(
              LocalLora(
                loraId,
                option.initial,
                option.clip ? option.initial : null,
              ),
            ),
        ].withPublishedResources(
          baseline._workflowsFor(modelId).singleOrNull?.composition,
        );
    if (baseline.selection == modelId) {
      if (retained?.enabled == true) {
        return const CreationEditResult(CreationEditStatus.applied);
      }
      return applyLoras(
        baseline: baseline,
        selections: selections,
        current: current,
      );
    }
    final result = await _selectModel(
      baseline,
      modelId: modelId,
      current: current,
      confirm: confirm,
      loras: selections,
    );
    return CreationEditResult(switch (result) {
      CanvasSelectionResult.applied => CreationEditStatus.applied,
      CanvasSelectionResult.abandoned => CreationEditStatus.stale,
      CanvasSelectionResult.locked => CreationEditStatus.locked,
      CanvasSelectionResult.unavailable => CreationEditStatus.rejected,
    });
  }

  Future<CanvasSelectionResult> _selectModel(
    CanvasModelEdit edit, {
    required String modelId,
    required bool Function() current,
    required Future<bool> Function(ModelChange) confirm,
    DisplayRecipe? recipe,
    void Function()? onApplied,
    List<LoraSelection>? loras,
  }) async {
    if (!current() ||
        !edit.current ||
        edit.computer.busy ||
        edit.computer.hasJob) {
      return CanvasSelectionResult.abandoned;
    }
    if ((recipe != null || loras != null) &&
        edit.selection != modelId &&
        edit.locks.contains('model')) {
      return CanvasSelectionResult.locked;
    }
    final choices = edit._workflowsFor(modelId);
    if (choices.length != 1 ||
        edit.flow.focusedInpaintEnabled ||
        edit.flow.isOutpaint) {
      return CanvasSelectionResult.unavailable;
    }
    final model = choices.single;
    if (loras != null &&
        edit.canvas.conditionConflict(
              model,
              loras.forConditions(edit.composition),
            ) !=
            null) {
      return CanvasSelectionResult.unavailable;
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
      loras: loras,
      onCommitted: onApplied,
    );
    return applied
        ? CanvasSelectionResult.applied
        : CanvasSelectionResult.abandoned;
  }

  CanvasAgentPreparation planCanvasAgentEdit({
    required CanvasModelEdit baseline,
    required ModelSwitchRequest request,
    String? positive,
    String? negative,
  }) => _planAgentEdit(
    edit: baseline,
    request: request,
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
        'This operation does not support text-to-image on the shared canvas.',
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
      return _reject(
        'invalid_input',
        'This operation does not support the selected outputs.',
      );
    }
    return _planAgentEdit(
      edit: baseline,
      request: ModelSwitchRequest(
        modelId: canvas.model,
        tier: tier as String?,
        patch: patch,
        explicitLocked: requestedLocked,
      ),
      capability: workflow,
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
    required String? positive,
    required String? negative,
    LocalImageModel? capability,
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
    final model =
        capability ??
        edit._workflowsFor(selection, operation: targetOperation).singleOrNull;
    final targetConditions =
        composition ?? edit.canvas.conditionsForModel(selection);
    final invalidSelection =
        model?.selectionError != null &&
        (targetConditions.isEmpty ||
            model?.composition?.combinations.isNotEmpty != true ||
            edit.canvas.conditionConflict(
                  model,
                  targetConditions,
                  agent: true,
                ) !=
                null);
    if (model == null ||
        (generate && invalidSelection) ||
        (model.canvas?.model ?? '#${model.id}') != selection ||
        (model.canvas?.operation ?? 'txt2img') != targetOperation ||
        (!selection.startsWith('#') && !model.agentRunnable) ||
        (generate && workflowDefinitionVersion(model) != expectedDefinition)) {
      return _reject(
        'model_unavailable',
        model?.selectionError ??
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
