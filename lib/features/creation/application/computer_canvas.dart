import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../infrastructure/gateway/local_image_api.dart';
import '../../../infrastructure/gateway/local_composition.dart';
import '../../../infrastructure/storage/secure_storage_service.dart';
import '../../generation/data/models/image/image_params.dart';
import '../../generation/providers/generation/generation_params_notifier.dart';
import '../../generation/providers/generation/local_workflow_draft.dart';
import '../../library/data/services/metadata/comfy_generation_metadata.dart';
import '../../prompt/domain/studio_draft.dart';
import '../domain/creation_parameters.dart';
import 'canvas_prompt_state.dart';
import 'image_workflow_controller.dart';

class CanvasParameterLockException extends FormatException {
  const CanvasParameterLockException(super.message);
}

/// 持有电脑画布的模型、工作流草稿和锁，生成任务只消费其请求快照。
final class ComputerCanvas {
  ComputerCanvas(
    this._ref, {
    required List<LocalImageModel> Function() models,
    required Map<String, String> Function() choices,
    required bool Function() connected,
    required bool Function() hasForegroundWork,
    required Future<void> Function(String) persistSelection,
    required void Function() onChanged,
  }) : _models = models,
       _choices = choices,
       _connected = connected,
       _hasForegroundWork = hasForegroundWork,
       _writeSelection = persistSelection,
       _onChanged = onChanged;

  static const selectionStorageKey = 'theworld.canvasSelection';

  final Ref _ref;
  final List<LocalImageModel> Function() _models;
  final Map<String, String> Function() _choices;
  final bool Function() _connected;
  final bool Function() _hasForegroundWork;
  final Future<void> Function(String) _writeSelection;
  final void Function() _onChanged;

  String? _selection;
  LocalConditions _conditions = const LocalConditions();
  LocalConditions get conditions => _conditions;
  String? _receiptOperation;
  String? get receiptOperation => _receiptOperation;
  Future<void> _selectionWrites = Future.value();
  final _drafts = <LocalImageModel, LocalWorkflowDraft>{};
  final _variantByOperation = <String, String>{};
  final _pins = <String, Set<String>>{};
  Set<String> _canvasLocks = const {};
  Set<String> get canvasLocks => _canvasLocks;

  List<LocalImageModel> get models => _models();

  Future<void> restoreSelection() async {
    final saved = await _ref
        .read(secureStorageServiceProvider)
        .read(selectionStorageKey);
    if (_ref.mounted) _selection ??= saved;
  }

  void resetWorkflowPreferences() {
    _variantByOperation.clear();
    _conditions = const LocalConditions();
    _receiptOperation = null;
    _canvasLocks = const {};
    _pins.clear();
  }

  Future<void> _persistSelection(String selection) {
    final operation = _selectionWrites.then((_) => _writeSelection(selection));
    // 其后的选择继续持久化，本次调用仍收到原始写入错误。
    _selectionWrites = operation.catchError((_) {});
    return operation;
  }

  void toggleModelLock() {
    final next = {..._canvasLocks};
    if (!next.add('model')) next.remove('model');
    _canvasLocks = Set.unmodifiable(next);
    _onChanged();
  }

  CreationParameters? canvasParameters(
    ImageWorkflowState workflow,
    ImageParams params,
  ) {
    final draft = canvasDraft(canvasOperation(workflow, params));
    if (draft == null ||
        draft.model.canvas == null ||
        draft.model.canvas!.operation == 'img2video') {
      return null;
    }
    return draft.parameters.withLocks(_canvasLocks);
  }

  void applyParameters(
    LocalWorkflowDraft draft,
    CreationParameters parameters,
  ) {
    draft.applyParameters(parameters);
    _canvasLocks = parameters.locks;
    _onChanged();
  }

  /// 选择保存在本机。
  String? get selection => _selection;

  Set<String> get pinnedTerms =>
      Set.unmodifiable(_pins[selection] ?? const <String>{});

  Set<String> pinnedTermsFor(String model) => model == selection
      ? pinnedTerms
      : Set.unmodifiable(_pins[model] ?? const <String>{});

  void toggleTerm(String value) {
    final terms = _pins.putIfAbsent(selection!, () => <String>{});
    if (!terms.add(value)) terms.remove(value);
    _onChanged();
  }

  String canvasOperation(
    ImageWorkflowState workflow,
    ImageParams params, {
    String? model,
  }) => switch (workflow.mode) {
    ImageWorkflowMode.upscale => 'upscale',
    ImageWorkflowMode.inpaint => 'inpaint',
    ImageWorkflowMode.enhance => 'enhance',
    ImageWorkflowMode.base =>
      _dedicatedOperation(model ?? selection) ??
          (model == null ? _receiptOperation : null) ??
          (params.sourceImage == null ? 'txt2img' : 'img2img'),
  };

  String? _dedicatedOperation(String? model) {
    final operations = models
        .map((item) => item.canvas)
        .whereType<LocalCanvasOperation>()
        .where((canvas) => canvas.model == model)
        .map((canvas) => canvas.operation)
        .toSet();
    final only = operations.singleOrNull;
    return only == 'img2video' || only == 'upscale' ? only : null;
  }

  List<LocalImageModel> canvasWorkflows(String operation) {
    final anyUpscaler =
        operation == 'upscale' && _dedicatedOperation(selection) != 'upscale';
    return [
      for (final model in models)
        if (model.canvas case final canvas?
            when canvas.operation == operation &&
                (canvas.model == selection || anyUpscaler))
          model
        else if (model.canvas == null &&
            operation == 'txt2img' &&
            selection == '#${model.id}')
          model,
    ];
  }

  LocalWorkflowDraft? canvasDraft(String operation) {
    final workflows = canvasWorkflows(operation);
    final selected = _variantByOperation[_operationSelection(operation)];
    final model = selected == null
        ? workflows.singleOrNull
        : workflows.where((m) => m.id == selected).firstOrNull;
    if (model == null) return null;
    return _drafts.putIfAbsent(model, () => LocalWorkflowDraft(model))
      ..conditions = operation == 'upscale'
          ? const LocalConditions()
          : conditions;
  }

  void editConditions(LocalConditions value) {
    _conditions = value;
    _onChanged();
  }

  String? conditionConflict(
    LocalImageModel? model,
    LocalConditions conditions,
  ) =>
      conditions.conflict(model?.composition) ??
      (model == null ? null : upscaleConflict(model, conditions, models));

  void selectWorkflow(String operation, String id) {
    _variantByOperation[_operationSelection(operation)] = id;
    _onChanged();
  }

  String _operationSelection(String operation) =>
      operation == 'upscale' && _dedicatedOperation(selection) != 'upscale'
      ? operation
      : '$selection/$operation';

  void clearReceiptOperation() {
    if (_receiptOperation == null) return;
    _receiptOperation = null;
    _onChanged();
  }

  Future<void> selectCanvas(String selection) {
    _selection = selection;
    _onChanged();
    return _persistSelection(selection);
  }

  /// 已校验的模型、工作流和参数在同一轮事件中提交，之后才等待持久化。
  Future<void> commitCanvasModel({
    required String selection,
    required LocalImageModel model,
    required CreationParameters parameters,
    StudioDraft? prompt,
  }) {
    final draft = _drafts.putIfAbsent(model, () => LocalWorkflowDraft(model));
    draft.applyParameters(parameters);
    _canvasLocks = Set.unmodifiable(parameters.locks);
    _selection = selection;
    _receiptOperation = null;
    _variantByOperation[_operationSelection(
          model.canvas?.operation ?? 'txt2img',
        )] =
        model.id;
    if (prompt != null) {
      _ref.read(canvasPromptProvider.notifier).commit(prompt);
    }
    _onChanged();
    return _persistSelection(selection);
  }

  LocalImageModel? receiptWorkflow(LocalGenerationReceipt receipt) {
    if (receipt.operationVersion case final version?) {
      return models
          .where((model) => model.operationVersion == version)
          .firstOrNull;
    }
    return models.where((model) => model.id == receipt.workflow).firstOrNull;
  }

  bool hasReceiptWorkflow(LocalGenerationReceipt receipt) =>
      receiptWorkflow(receipt) != null;

  bool acceptsSchemePrompt(String? workflow, {required bool needsNegative}) {
    final model = workflow == null
        ? canvasDraft('txt2img')?.model
        : models.where((model) => model.id == workflow).firstOrNull;
    final canvas = model?.canvas;
    return canvas?.operation == 'txt2img' &&
        canvas!.bindings.containsKey('prompt') &&
        (!needsNegative || canvas.bindings.containsKey('negative_prompt'));
  }

  String? _seedField(LocalWorkflowDraft draft, CreationParameters parameters) {
    final marked = draft.model.inputs
        .where((field) => field['random_seed'] == true)
        .firstOrNull;
    final id = marked == null ? 'seed' : marked['id'] as String;
    return parameters.fields.containsKey(id) ? id : null;
  }

  bool applyCanvasSeed(int seed) {
    if (seed < 0) throw const FormatException('seed');
    if (_canvasLocks.contains('seed')) {
      throw const CanvasParameterLockException('seed');
    }
    // 未选择电脑模型时，预览对应的是生成页自身的参数。
    if (selection == null && !_connected() && models.isEmpty) {
      final notifier = _ref.read(generationParamsNotifierProvider.notifier);
      if (notifier.isSeedLocked) {
        throw const CanvasParameterLockException('seed');
      }
      notifier.updateSeed(seed);
      return true;
    }
    final params = _ref.read(generationParamsNotifierProvider);
    final flow = _ref.read(imageWorkflowControllerProvider);
    final draft = canvasDraft(canvasOperation(flow, params));
    if (draft == null) return false;
    final current = draft.parameters.withLocks(_canvasLocks);
    final field = _seedField(draft, current);
    if (field == null) return false;
    if (_canvasLocks.contains(field)) {
      throw CanvasParameterLockException(field);
    }
    applyParameters(draft, current.change({field: seed}));
    return true;
  }

  LocalWorkflowParameters? get canvasTextParameters {
    final draft = canvasDraft('txt2img');
    if (draft == null || draft.model.canvas == null) return null;
    final model = draft.model;
    final parameters = draft.parameters;
    final values = parameters.workflowValues;
    final seed = values[_seedField(draft, parameters)];
    return (
      id: model.id,
      name: model.canvas!.name,
      values: Map.unmodifiable(values),
      outputs: [
        for (final output in model.outputs)
          if (draft.includesOutput(output['id'] as String))
            output['id'] as String,
      ],
      seed: seed is int && seed >= 0 ? seed : null,
    );
  }

  /// 先检查提示词和参数，再将方案一起应用到文生图画布。
  Future<void> applyPromptScheme({
    required String positive,
    required String negative,
    required LocalWorkflowParameters? snapshot,
    required int? seed,
  }) async {
    if (_hasForegroundWork()) throw const FormatException('电脑任务仍在进行');
    final prompts = _ref.read(canvasPromptProvider.notifier);
    final nextPrompt = prompts.requireReplacement(
      positive: positive,
      negative: negative,
    );
    final draft = snapshot == null ? null : _prepareSchemeDraft(snapshot, seed);
    final destination = draft ?? canvasDraft('txt2img');
    if (destination != null) _checkRestoredParameters(destination);

    _ref.read(imageWorkflowControllerProvider.notifier).clearSourceImage();
    prompts.commit(
      nextPrompt,
      resolvedPositive: positive,
      resolvedNegative: negative,
      persist: false,
    );
    if (draft != null) {
      final model = draft.model;
      final canvas = model.canvas!;
      _drafts[model] = draft;
      _receiptOperation = null;
      _selection = canvas.model;
      _variantByOperation[_operationSelection(canvas.operation)] = model.id;
      _onChanged();
      await _persistSelection(canvas.model);
    }
  }

  LocalWorkflowDraft _prepareSchemeDraft(
    LocalWorkflowParameters snapshot,
    int? seed,
  ) {
    final model = models.firstWhere((model) => model.id == snapshot.id);
    final draft = LocalWorkflowDraft(model);
    final parameters = draft.parameters;
    final seedField = _seedField(draft, parameters);
    if (seed != null && (seedField == null || seed < 0)) {
      throw const FormatException('seed');
    }
    final savedSeed = seed ?? _drafts[model]?.parameters.values[seedField];
    final values = <String, Object>{
      for (final entry in snapshot.values.entries)
        if (parameters.fields.containsKey(entry.key) &&
            entry.key != seedField &&
            entry.key != 'batch_size' &&
            entry.value != null)
          entry.key: entry.value as Object,
      if (seedField != null && savedSeed != null) seedField: savedSeed,
    };
    final tier = snapshot.values['creation_mode'];
    draft.applyParameters(
      parameters.change(
        values,
        tier: parameters.modes.containsKey(tier) ? tier as String : null,
      ),
    );
    final outputs = snapshot.outputs.toSet();
    if (outputs.isEmpty ||
        !outputs.every(
          (id) => model.outputs.any((output) => output['id'] == id),
        )) {
      throw const FormatException('outputs');
    }
    for (final output in model.outputs) {
      final id = output['id'] as String;
      draft.selectOutput(id, outputs.contains(id));
    }
    return draft;
  }

  Future<void> restoreReceipt(LocalGenerationReceipt receipt) async {
    if (_hasForegroundWork()) {
      throw const FormatException('电脑任务仍在进行');
    }
    final model = receiptWorkflow(receipt);
    if (model == null) throw FormatException(receipt.workflow);
    final canvas = model.canvas;
    final draft = LocalWorkflowDraft(model)..restore(receipt);
    if (!model.outputs.any(
      (output) => draft.includesOutput(output['id'] as String),
    )) {
      // 目录更新移除了旧输出时，使用该工作流现在声明的默认输出。
      for (final output in model.outputs) {
        if (output['default'] == true) {
          draft.selectOutput(output['id'] as String, true);
        }
      }
    }
    final parameters = draft.parameters;
    if (receipt.seed case final seed? when seed >= 0) {
      if (_seedField(draft, parameters) case final field?) {
        draft.applyParameters(parameters.change({field: seed}));
      }
    }
    final texts = ComfyGenerationMetadata.boundPrompts(receipt);
    final prompts = _ref.read(canvasPromptProvider.notifier);
    final nextPrompt = texts.positive == null && texts.negative == null
        ? null
        : prompts.requireReplacement(
            positive: texts.positive,
            negative: texts.negative,
          );
    _checkRestoredParameters(draft);

    _drafts[model] = draft;
    if (canvas?.operation != 'upscale') {
      _conditions = draft.conditions;
      _selection = canvas?.model ?? '#${model.id}';
    }
    _receiptOperation = null;
    if (receipt.composition != null) {
      _ref.read(imageWorkflowControllerProvider.notifier).clearSourceImage();
      _receiptOperation = switch (canvas!.operation) {
        'img2img' || 'inpaint' => canvas.operation,
        _ => null,
      };
    }
    if (canvas != null) {
      _variantByOperation[_operationSelection(canvas.operation)] = model.id;
    }
    if (nextPrompt != null) {
      prompts.commit(
        nextPrompt,
        resolvedPositive: texts.positive,
        resolvedNegative: texts.negative,
        persist: false,
      );
    }
    _onChanged();
    if (canvas?.operation != 'upscale') await _persistSelection(_selection!);
  }

  void _checkRestoredParameters(LocalWorkflowDraft draft) {
    final model = draft.model;
    final canvas = model.canvas;
    final params = _ref.read(generationParamsNotifierProvider);
    final flow = _ref.read(imageWorkflowControllerProvider);
    final selectsModel = canvas?.operation != 'upscale';
    final operation = !selectsModel ? 'upscale' : canvasOperation(flow, params);
    final currentDraft = canvasDraft(operation);
    final current = currentDraft?.parameters;
    final next = draft.parameters;
    final currentSeed = current == null
        ? null
        : current.values[_seedField(currentDraft!, current)];
    for (final lock in _canvasLocks) {
      final changed = switch (lock) {
        'model' =>
          selectsModel && selection != (canvas?.model ?? '#${model.id}'),
        'mode' => current?.mode != next.mode,
        'ratio' =>
          current?.width != next.width || current?.height != next.height,
        'seed' => currentSeed != next.values[_seedField(draft, next)],
        _ => current?.values[lock] != next.values[lock],
      };
      if (changed) throw CanvasParameterLockException(lock);
    }
  }

  void reconcileCatalog() {
    final current = models.toSet();
    _drafts.removeWhere((model, _) => !current.contains(model));
    if (_selection == null || _selection!.isEmpty) {
      _selection = _choices().keys.firstOrNull;
    }
  }

  LocalWorkflowRequest prepareCanvas(
    ImageWorkflowState workflow,
    ImageParams params,
  ) {
    final operation = canvasOperation(workflow, params);
    final draft = canvasDraft(operation);
    if (draft == null) throw FormatException(operation);
    if (conditionConflict(draft.model, draft.conditions) case final conflict?) {
      throw FormatException(conflict);
    }
    return _snapshotCanvas(workflow, params, draft);
  }

  LocalWorkflowRequest previewCanvasGeneration({
    required ImageWorkflowState workflow,
    required ImageParams params,
    required LocalImageModel model,
    required String selection,
    required CreationParameters parameters,
    StudioDraft? prompt,
  }) {
    final draft = _drafts[model] ?? LocalWorkflowDraft(model);
    final fields = prompt?.presetFields;
    return _snapshotCanvas(
      workflow,
      fields == null
          ? params
          : params.copyWith(prompt: fields[0], negativePrompt: fields[1]),
      draft,
      selection: selection,
      parameters: parameters,
    );
  }

  LocalWorkflowRequest _snapshotCanvas(
    ImageWorkflowState workflow,
    ImageParams params,
    LocalWorkflowDraft draft, {
    String? selection,
    CreationParameters? parameters,
  }) {
    if (workflow.focusedInpaintEnabled || workflow.isOutpaint) {
      throw const FormatException('电脑工作流仅支持整张原图与等尺寸蒙版');
    }
    final prompts = _ref
        .read(canvasPromptProvider.notifier)
        .expandedForGeneration(
          params,
          workflow: draft.model,
          modelSelection: selection,
        );
    return draft.snapshot({
      'prompt': prompts.positive,
      'negative_prompt': prompts.negative,
      'image': params.sourceImage,
      'mask': params.maskImage,
    }, parameters: parameters);
  }
}
