import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flutter/foundation.dart';

import '../../../infrastructure/gateway/local_image_api.dart';
import '../../../infrastructure/gateway/local_composition.dart';
import '../../../infrastructure/storage/secure_storage_service.dart';
import '../../generation/data/models/image/image_params.dart';
import '../../generation/providers/generation/generation_params_notifier.dart';
import '../../generation/providers/generation/local_generation_controller.dart';
import '../../generation/providers/generation/local_workflow_draft.dart';
import '../../library/data/services/metadata/comfy_generation_metadata.dart';
import '../../prompt/domain/studio_draft.dart';
import '../../prompt/providers/pending_prompt_provider.dart';
import 'gallery_settings.dart';
import '../domain/creation_parameters.dart';
import '../domain/creation_lora_choices.dart';
import '../domain/lora_selection.dart';
import 'canvas_prompt_state.dart';
import 'image_workflow_controller.dart';
import 'model_edit_locks.dart';

class CanvasParameterLockException extends FormatException {
  const CanvasParameterLockException(super.message);
}

final computerCanvasProvider = ChangeNotifierProvider<ComputerCanvas>((ref) {
  final computer = ref.read(localGenerationProvider);
  return ComputerCanvas(
    ref,
    models: () => computer.models,
    definitions: () => computer.publishedWorkflows,
    publishedWorkflow: computer.publishedWorkflow,
    choices: () => computer.canvasChoices,
    pairing: () => computer.pairingTarget,
    connected: () => computer.connected,
    hasForegroundWork: () =>
        computer.busy || computer.hasJob || computer.restoringConnection,
    persistSelection: computer.persistCanvasSelection,
  );
});

class _CanvasPreferences {
  String? selection;
  final pins = <String, Set<String>>{};
  Set<String> locks = const {};
  LocalConditions conditions = const LocalConditions();
  String? receiptOperation;
}

/// 持有电脑画布的模型、工作流草稿和锁，生成任务只消费其请求快照。
final class ComputerCanvas extends ChangeNotifier {
  ComputerCanvas(
    this._ref, {
    required List<LocalImageModel> Function() models,
    required List<LocalImageModel> Function() definitions,
    required LocalImageModel? Function(String id) publishedWorkflow,
    required Map<String, String> Function() choices,
    required String? Function() pairing,
    required bool Function() connected,
    required bool Function() hasForegroundWork,
    required Future<void> Function(String) persistSelection,
  }) : _models = models,
       _definitions = definitions,
       _publishedWorkflow = publishedWorkflow,
       _choices = choices,
       _pairing = pairing,
       _connected = connected,
       _hasForegroundWork = hasForegroundWork,
       _writeSelection = persistSelection;

  static const selectionStorageKey = 'theworld.canvasSelection';
  static const _loraStorageKey = 'theworld.canvasLoras';

  final Ref _ref;
  final List<LocalImageModel> Function() _models;
  final List<LocalImageModel> Function() _definitions;
  final LocalImageModel? Function(String id) _publishedWorkflow;
  final Map<String, String> Function() _choices;
  final String? Function() _pairing;
  final bool Function() _connected;
  final bool Function() _hasForegroundWork;
  final Future<void> Function(String) _writeSelection;
  final _preferences = <String?, _CanvasPreferences>{};
  _CanvasPreferences get _current =>
      _preferences.putIfAbsent(_pairing(), _CanvasPreferences.new);
  String? _savedSelection;
  bool _hasActivatedPairing = false;
  Future<void> _selectionWrites = Future.value();
  Future<void> _loraWrites = Future.value();
  Future<void>? _loadingLoras;
  bool _lorasRestored = false;
  LoraMemory _loras = const LoraMemory();
  final _drafts = WorkflowDraftStore();
  // 迁移旧配对记录时允许浏览缓存目录，不能以该身份提交任务。
  String get _draftPairing => _pairing() ?? 'unpaired-cache';
  static const _canvasTarget = 'canvas';

  String? get _selection => _current.selection;
  set _selection(String? value) => _current.selection = value;
  Map<String, Set<String>> get _pins => _current.pins;
  Set<String> get _canvasLocks => _current.locks;
  set _canvasLocks(Set<String> value) => _current.locks = value;
  Set<String> get canvasLocks => _canvasLocks;
  LocalConditions get conditions => _current.conditions;
  List<LoraSelection> get selectedLoras => lorasFor(selection);
  LoraMemory get loraMemory => _loras;
  List<LoraSelection> lorasFor(String? model) =>
      model == null ? const [] : _loras.selections(_draftPairing, model);

  LocalConditions conditionsForModel(String? model) => model == selection
      ? conditions
      : lorasFor(model).forConditions(conditions);
  String? get receiptOperation => _current.receiptOperation;

  List<LocalImageModel> get models => _models();

  LocalImageModel? publishedWorkflow(String id) =>
      _publishedWorkflow(id) ??
      models.where((model) => model.id == id).firstOrNull;

  Future<void> restoreSelection() async {
    await restoreLoras();
    final saved = await _ref
        .read(secureStorageServiceProvider)
        .read(selectionStorageKey);
    if (_ref.mounted) {
      _savedSelection = saved;
      if (_pairing() == null) _selection ??= saved;
      reconcileCatalog();
    }
  }

  Future<void> restoreLoras() => _lorasRestored
      ? Future.value()
      : _loadingLoras ??= _readLoras().whenComplete(() => _loadingLoras = null);

  Future<void> _readLoras() async {
    final value = await _ref
        .read(secureStorageServiceProvider)
        .read(_loraStorageKey);
    if (!_ref.mounted) return;
    if (value != null) {
      _loras = LoraMemory.fromJson(jsonDecode(value) as Map);
      _refreshLoras();
      notifyListeners();
    }
    _lorasRestored = true;
  }

  Future<void> _persistLoras() {
    if (_pairing() == null) return Future.value();
    final payload = jsonEncode(_loras.toJson());
    final storage = _ref.read(secureStorageServiceProvider);
    final operation = _loraWrites.then(
      (_) => storage.write(_loraStorageKey, payload),
    );
    _loraWrites = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  void _refreshLoras() {
    _current.conditions = selectedLoras.forConditions(conditions);
  }

  Future<void> _rememberLoras(String? model, List<LoraSelection>? selections) {
    if (model == null || selections == null) return Future.value();
    _loras = _loras.remember(_draftPairing, model, selections);
    return _persistLoras();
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
    notifyListeners();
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

  // 超出原生能力的总张数只属于本次画板，不写入工作流参数或历史回执。
  (LocalWorkflowDraft, int)? _quantity;
  int? requestedCount(LocalWorkflowDraft? draft) =>
      draft != null &&
          identical(_quantity?.$1, draft) &&
          !_canvasLocks.contains('batch_size')
      ? _quantity?.$2
      : null;

  void setRequestedCount(LocalWorkflowDraft draft, int? count) {
    _quantity = count == null ? null : (draft, count);
    notifyListeners();
  }

  void applyParameters(
    LocalWorkflowDraft draft,
    CreationParameters parameters,
  ) {
    if (parameters.locks.contains('batch_size') ||
        draft.parameters.values['batch_size'] !=
            parameters.values['batch_size']) {
      _quantity = null;
    }
    draft.applyParameters(parameters);
    _canvasLocks = parameters.locks;
    notifyListeners();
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
    notifyListeners();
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
          (workflow.sourceSuspended
              ? 'txt2img'
              : (model == null ? receiptOperation : null) ??
                    (params.sourceImage == null ? 'txt2img' : 'img2img')),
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
    final manual = [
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
    if (manual.isNotEmpty) return manual;
    // 助手提交过仅限助手的能力后，保留其业务能力以便刷新展示并让手动/入队给出明确拒绝。
    return [
      for (final model in _definitions())
        if (model.canvas case final canvas?
            when canvas.operation == operation && canvas.model == selection)
          model,
    ];
  }

  LocalWorkflowDraft? canvasDraft(String operation) {
    final model = canvasWorkflows(operation).singleOrNull;
    return model == null
        ? null
        : _drafts.resolve(
            pairing: _draftPairing,
            target: _canvasTarget,
            model: model,
          );
  }

  Future<void> editConditions(
    LocalConditions value, {
    List<LoraSelection>? loras,
    bool replaceActiveLoras = true,
    LocalWorkflowDraft? draft,
    CreationParameters? parameters,
    StudioDraft? prompt,
  }) {
    final selections =
        loras ??
        (replaceActiveLoras && !listEquals(value.loras, conditions.loras)
            ? selectedLoras.replaceEnabled(value.loras)
            : null);
    final persistence = _rememberLoras(selection, selections);
    _current.conditions = (selections ?? selectedLoras)
        .forConditions(value)
        .frozen();
    if (parameters != null) {
      draft!.applyParameters(parameters);
      _canvasLocks = parameters.locks;
    }
    if (prompt != null) _ref.read(canvasPromptProvider.notifier).commit(prompt);
    notifyListeners();
    return persistence;
  }

  FormatException? conditionConflict(
    LocalImageModel? model,
    LocalConditions conditions, {
    bool agent = false,
  }) {
    for (final item in conditions.loras) {
      if (LoraResourceChanged.check(item, model?.composition?.loras[item.id])
          case final conflict?) {
        return conflict;
      }
    }
    final message =
        conditions.conflict(model?.composition, agent: agent) ??
        (model == null
            ? null
            : upscaleConflict(
                model,
                conditions,
                agent ? _definitions() : models,
                agent: agent,
              ));
    return message == null ? null : FormatException(message);
  }

  LocalWorkflowDraft previewDraft(LocalImageModel model) => _drafts.preview(
    pairing: _draftPairing,
    target: _canvasTarget,
    model: model,
  );

  void clearReceiptOperation() {
    if (receiptOperation == null) return;
    _current.receiptOperation = null;
    notifyListeners();
  }

  Future<void> selectCanvas(String selection) {
    if (_selection != selection) _current.receiptOperation = null;
    _selection = selection;
    _refreshLoras();
    notifyListeners();
    return _persistSelection(selection);
  }

  /// 已校验的模型、工作流和参数在同一轮事件中提交，之后才等待持久化。
  Future<void> commitCanvasModel({
    required String selection,
    required LocalImageModel model,
    required CreationParameters parameters,
    StudioDraft? prompt,
    bool suspendSource = false,
    List<String>? outputs,
    LocalConditions? conditions,
    List<LoraSelection>? loras,
    LoraMemory? restoreMemory,
    String? receiptOperation,
  }) async {
    final draft = _drafts.resolve(
      pairing: _draftPairing,
      target: _canvasTarget,
      model: model,
    );
    draft.applyParameters(parameters);
    if (outputs != null) {
      for (final output in model.outputs) {
        final id = output['id'] as String;
        draft.selectOutput(id, outputs.contains(id));
      }
    }
    _canvasLocks = Set.unmodifiable(parameters.locks);
    final selections =
        loras ??
        (conditions == null
            ? null
            : lorasFor(selection).replaceEnabled(conditions.loras));
    if (restoreMemory != null) _loras = restoreMemory;
    final persistence = restoreMemory == null
        ? _rememberLoras(selection, selections)
        : _persistLoras();
    _selection = selection;
    _current.receiptOperation = receiptOperation;
    if (conditions != null) _current.conditions = conditions.frozen();
    _refreshLoras();
    if (suspendSource) {
      _ref
          .read(imageWorkflowControllerProvider.notifier)
          .suspendSourceForTextGeneration();
    }
    if (prompt != null) {
      _ref.read(canvasPromptProvider.notifier).commit(prompt);
    }
    notifyListeners();
    await Future.wait([persistence, _persistSelection(selection)]);
  }

  LocalImageModel? receiptWorkflow(LocalGenerationReceipt receipt) {
    if (receipt.operationVersion case final version?) {
      return models
          .where((model) => model.operationVersion == version)
          .singleOrNull;
    }
    if (receipt.canvas case final operation?) {
      return models
          .where(
            (model) =>
                model.canvas?.model == operation.model &&
                model.canvas?.operation == operation.operation,
          )
          .singleOrNull;
    }
    return null;
  }

  bool hasReceiptWorkflow(LocalGenerationReceipt receipt) =>
      receiptWorkflow(receipt) != null;

  bool acceptsSchemePrompt(String? modelId, {required bool needsNegative}) {
    final model = modelId == null
        ? canvasDraft('txt2img')?.model
        : models
              .where(
                (item) =>
                    item.canvas?.operation == 'txt2img' &&
                    (item.canvas?.model == modelId || '#${item.id}' == modelId),
              )
              .singleOrNull;
    final canvas = model?.canvas;
    return canvas?.operation == 'txt2img' &&
        canvas!.bindings.containsKey('prompt') &&
        (!needsNegative || canvas.bindings.containsKey('negative_prompt'));
  }

  String? _editableSeedField(CreationParameters parameters) {
    final id = parameters.definition.seedField;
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
    final field = _editableSeedField(current);
    if (field == null) return false;
    applyParameters(draft, current.change({field: seed}));
    return true;
  }

  LocalWorkflowParameters? get canvasTextParameters {
    final draft = canvasDraft('txt2img');
    if (draft == null || draft.model.canvas == null) return null;
    final model = draft.model;
    final parameters = draft.parameters;
    final values = parameters.workflowValues;
    final seed = values[parameters.definition.seedField];
    final version = model.operationVersion;
    return (
      id: model.canvas!.model,
      name: model.canvas!.name,
      values: Map.unmodifiable(values),
      outputs: [
        for (final output in model.outputs)
          if (draft.includesOutput(output['id'] as String))
            output['id'] as String,
      ],
      seed: seed is int && seed >= 0 ? seed : null,
      modelId: version?.model ?? model.canvas!.model,
      operation: version?.operation ?? model.canvas!.operation,
      revision: version?.revision,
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

    _current.receiptOperation = null;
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
      draft.updateLocks(_canvasLocks);
      _drafts.replace(
        pairing: _draftPairing,
        target: _canvasTarget,
        draft: draft,
      );
      await selectCanvas(canvas.model);
    }
  }

  LocalWorkflowDraft _prepareSchemeDraft(
    LocalWorkflowParameters snapshot,
    int? seed,
  ) {
    final modelKey = snapshot.modelId ?? snapshot.id;
    final operation = snapshot.operation ?? 'txt2img';
    final model = models.firstWhere(
      (model) =>
          model.canvas?.model == modelKey &&
          model.canvas?.operation == operation,
    );
    final draft = LocalWorkflowDraft(model);
    final parameters = draft.parameters;
    final seedField = _editableSeedField(parameters);
    if (seed != null && (seedField == null || seed < 0)) {
      throw const FormatException('seed');
    }
    final savedSeed = seed ?? previewDraft(model).parameters.values[seedField];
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
    if (model == null) {
      throw FormatException(receipt.modelId ?? receipt.operation ?? '模型能力不可用');
    }
    final texts = ComfyGenerationMetadata.boundPrompts(receipt);
    await _restoreDraft(
      GallerySettings.receiptDraft(model, receipt),
      texts,
      resetSource: receipt.composition != null,
    );
  }

  Future<int> restoreGallerySettings(GallerySettings settings) {
    if (!_connected() || !models.contains(settings.draft.model)) {
      throw const FormatException('模型能力不可用');
    }
    return _restoreDraft(
      settings.draft,
      (positive: settings.positive, negative: settings.negative),
      resetSource: true,
      fromGallery: true,
    );
  }

  Future<int> _restoreDraft(
    LocalWorkflowDraft draft,
    ({String? positive, String? negative}) texts, {
    required bool resetSource,
    bool fromGallery = false,
  }) async {
    if (_hasForegroundWork()) throw const FormatException('电脑任务仍在进行');
    final model = draft.model;
    final canvas = model.canvas;
    final prompts = _ref.read(canvasPromptProvider.notifier);
    final hasText = texts.positive != null || texts.negative != null;
    final merged = fromGallery && hasText
        ? prompts.prepareImagePrompts(
            positive: texts.positive,
            negative: texts.negative,
          )
        : null;
    final nextPrompt = !hasText
        ? null
        : merged?.draft ??
              prompts.requireReplacement(
                positive: texts.positive,
                negative: texts.negative,
              );
    _checkRestoredParameters(draft);
    draft.updateLocks(_canvasLocks);

    _drafts.replace(
      pairing: _draftPairing,
      target: _canvasTarget,
      draft: draft,
    );
    _current.receiptOperation = null;
    Future<void>? loraPersistence;
    if (canvas?.operation != 'upscale') {
      _current.conditions = draft.conditions;
      _selection = canvas?.model ?? '#${model.id}';
      loraPersistence = _rememberLoras(
        _selection,
        lorasFor(_selection).replaceEnabled(draft.conditions.loras),
      );
    }
    if (resetSource && canvas != null) {
      _ref.read(imageWorkflowControllerProvider.notifier).clearSourceImage();
      if (canvas.operation == 'img2img' || canvas.operation == 'inpaint') {
        _current.receiptOperation = canvas.operation;
      }
    }
    if (nextPrompt != null) {
      if (fromGallery) {
        _ref.read(pendingPromptNotifierProvider.notifier).clear();
      }
      prompts.commit(
        nextPrompt,
        resolvedPositive: texts.positive == null ? null : nextPrompt.fields[0],
        resolvedNegative: texts.negative == null ? null : nextPrompt.fields[1],
        persist: false,
      );
    }
    if (canvas?.operation == 'upscale') {
      notifyListeners();
    } else {
      await Future.wait([
        loraPersistence!,
        selectCanvas(canvas?.model ?? '#${model.id}'),
      ]);
    }
    return merged?.kept ?? 0;
  }

  void _checkRestoredParameters(LocalWorkflowDraft draft) {
    final model = draft.model;
    final canvas = model.canvas;
    final params = _ref.read(generationParamsNotifierProvider);
    final flow = _ref.read(imageWorkflowControllerProvider);
    final selectsModel = canvas?.operation != 'upscale';
    final operation = !selectsModel ? 'upscale' : canvasOperation(flow, params);
    final changes = changedModelEditLocks(
      _canvasLocks,
      previousModel: selection,
      nextModel: selectsModel ? canvas?.model ?? '#${model.id}' : selection,
      previous: canvasDraft(operation)?.parameters,
      next: draft.parameters,
    );
    if (changes.isNotEmpty) {
      throw CanvasParameterLockException(changes.keys.first);
    }
  }

  void reconcileCatalog() {
    final choices = _choices();
    _drafts.reconcile(pairing: _draftPairing, models: _definitions());
    if (choices.isEmpty) return;
    if (_pairing() != null && !_hasActivatedPairing) {
      _hasActivatedPairing = true;
      final saved = _savedSelection;
      if (saved != null && choices.containsKey(saved)) _selection ??= saved;
    }
    if (_selection == null || _selection!.isEmpty) {
      _selection = choices.keys.first;
    }
    _refreshLoras();
    notifyListeners();
  }

  LocalWorkflowRequest prepareCanvas(
    ImageWorkflowState workflow,
    ImageParams params, {
    bool agent = false,
  }) {
    final operation = canvasOperation(workflow, params);
    final draft = canvasDraft(operation);
    if (draft == null) throw FormatException(operation);
    return _snapshotCanvas(workflow, params, draft, agent: agent);
  }

  LocalWorkflowRequest previewCanvasGeneration({
    required ImageWorkflowState workflow,
    required ImageParams params,
    required LocalImageModel model,
    required String selection,
    required CreationParameters parameters,
    StudioDraft? prompt,
    List<String>? outputs,
    LocalConditions? composition,
  }) {
    final draft = previewDraft(model);
    if (outputs != null) {
      for (final output in model.outputs) {
        final id = output['id'] as String;
        draft.selectOutput(id, outputs.contains(id));
      }
    }
    final fields = prompt?.presetFields;
    return _snapshotCanvas(
      workflow,
      fields == null
          ? params
          : params.copyWith(prompt: fields[0], negativePrompt: fields[1]),
      draft,
      selection: selection,
      parameters: parameters,
      composition: composition,
      agent: true,
    );
  }

  LocalWorkflowRequest _snapshotCanvas(
    ImageWorkflowState workflow,
    ImageParams params,
    LocalWorkflowDraft draft, {
    String? selection,
    CreationParameters? parameters,
    LocalConditions? composition,
    required bool agent,
  }) {
    if (workflow.focusedInpaintEnabled || workflow.isOutpaint) {
      throw const FormatException('电脑重绘仅支持整张原图与等尺寸蒙版');
    }
    final prompts = _ref
        .read(canvasPromptProvider.notifier)
        .expandedForGeneration(
          params,
          workflow: draft.model,
          modelSelection: selection,
        );
    final usesSource =
        workflow.mode != ImageWorkflowMode.base || !workflow.sourceSuspended;
    final chosenConditions =
        composition ??
        (draft.model.canvas?.operation == 'upscale'
            ? const LocalConditions()
            : conditionsForModel(selection ?? this.selection));
    final appliedConditions = chosenConditions.loras
        .map(LoraSelection.new)
        .withPublishedResources(draft.model.composition)
        .forConditions(chosenConditions);
    if (draft.model.selectionError case final error?
        when appliedConditions.isEmpty ||
            draft.model.composition?.combinations.isNotEmpty != true) {
      throw FormatException(error);
    }
    if (conditionConflict(draft.model, appliedConditions, agent: agent)
        case final conflict?) {
      throw conflict;
    }
    return draft.snapshot(
      {
        'prompt': prompts.positive,
        'negative_prompt': prompts.negative,
        'image': usesSource ? params.sourceImage : null,
        'mask': usesSource ? params.maskImage : null,
      },
      parameters: parameters,
      conditions: appliedConditions,
      agent: agent,
    );
  }
}
