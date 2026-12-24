import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:path/path.dart' as p;
import 'package:hive_ce/hive.dart' show HiveError;

import '../../../../core/services/file_export_service.dart';
import '../../../../core/storage/secure_storage_service.dart';
import '../../../prompt/utils/prompt_effective_params.dart';
import '../../data/datasources/remote/image_peer.dart';
import '../../data/datasources/remote/local_image_api.dart';
import '../../data/datasources/remote/local_model_resource.dart';
import '../../data/datasources/remote/local_composition.dart';
import '../../data/models/image/image_params.dart';
import '../image_generation_provider.dart';
import '../../../prompt/providers/alias_resolver_service.dart';
import '../../../prompt/providers/fixed_tags_provider.dart';
import '../../../prompt/providers/studio_presets.dart';
import 'image_workflow_controller.dart';
import '../../../gallery/data/services/metadata/unified_metadata_parser.dart';
import '../../../gallery/data/services/metadata/comfy_generation_metadata.dart';
import '../../../gallery/services/generation_history_storage_service.dart';
import 'computer_connection.dart';
import 'computer_job.dart';
import 'computer_delivery.dart';
import 'local_workflow_draft.dart';
import 'creation_parameters.dart';
import 'resolved_canvas_prompt_provider.dart';

// 面板关闭后仍由同一控制器收取图片，避免重新打开时再次提交。
final localGenerationProvider =
    ChangeNotifierProvider<LocalGenerationController>(
      LocalGenerationController.new,
    );

class ComputerProgress {
  final elapsed = Stopwatch()..start();
  String stage = 'pending';
  int? step;
  int? total;

  void update(Map<String, dynamic> result) {
    final data = result['progress'];
    stage = result['status'] as String;
    step = total = null;
    if (data case {'stage': final String name}) {
      stage = name;
      if (data case {
        'step': final int value,
        'total': final int max,
      } when value >= 0 && max > 0 && value <= max) {
        step = value;
        total = max;
      }
    }
  }
}

enum LocalPhase {
  idle,
  connecting,
  submitting,
  pending,
  running,
  saving,
  done,
  offline,
  failed,
}

typedef LocalVideoOutput = ({String resource, String filename});
typedef ComputerSettlement =
    Future<void> Function(String owner, GenerationOutcome outcome);

GenerationOutcome localGenerationFallbackOutcome({
  required String? jobId,
  required LocalPhase phase,
  required String? error,
}) {
  final offlineFallback = phase == LocalPhase.offline ? '电脑未上线' : null;
  if (jobId == null) {
    return GenerationRejected(
      error ?? offlineFallback ?? '未收到电脑任务编号，请先查看电脑队列',
    );
  }
  return GenerationRunFailed(
    error ?? offlineFallback ?? '电脑离线',
    recoverable: true,
  );
}

class LocalGenerationController extends ChangeNotifier {
  LocalGenerationController(this._ref);

  static const _selectionKey = 'theworld.canvasSelection';
  final Ref _ref;
  late final _connection = ComputerConnection(() => _storage);
  late final _job = ComputerJob(_storage);
  late final _delivery = ComputerDelivery(_ref, _connection);
  LocalImageApi? get _api => _connection.api;
  LocalPhase _phase = LocalPhase.idle;
  String? _error;
  ComputerProgress? progress;
  final _watching = <String, ComputerProgress>{};
  Map<String, ComputerProgress> get watching => Map.unmodifiable(_watching);
  bool get trackingAgent => _watching.isNotEmpty;
  Map<String, List<Object>> _results = const {};
  String? _selection;
  bool _restored = false;
  Future<void>? _restoring;
  final _drafts = <LocalImageModel, LocalWorkflowDraft>{};
  LocalConditions _conditions = const LocalConditions();
  LocalConditions get conditions => _conditions;
  String? _receiptOperation;
  String? get receiptOperation => _receiptOperation;
  final _variantByOperation = <String, String>{};
  final _pins = <String, Set<String>>{};
  Set<String> _canvasLocks = const {};
  Set<String> get canvasLocks => _canvasLocks;

  void toggleModelLock() {
    final next = {..._canvasLocks};
    if (!next.add('model')) next.remove('model');
    _canvasLocks = next;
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

  void applyParameters(LocalWorkflowDraft draft, CreationParameters parameters) {
    draft.applyParameters(parameters);
    _canvasLocks = parameters.locks;
    notifyListeners();
  }

  Map<String, dynamic>? showcase(String id) =>
      _connection.activeCatalog?.showcase[id] ?? _api?.showcase[id];

  Uint8List? sampleSync(String resource) =>
      _connection.activeCatalog?.sampleSync(resource);

  Future<Uint8List> sample(String resource) =>
      _connection.activeCatalog!.sample(resource);

  /// 只写打开编辑器时看到的那台电脑和那个版本。重新配对或刷新后旧草稿不得转投。
  Future<bool> syncDisplay(
    Map<String, dynamic> card,
    List<Map<String, Object>?> slots,
  ) async {
    final api = _api;
    final model = card['id'] as String;
    if (api == null || !identical(showcase(model), card)) return false;
    final updated = await api.updateDisplay(
      model,
      card['version'] as String,
      slots,
    );
    if (!_ref.mounted || api != _api) return false;
    _connection.patchCard(updated);
    notifyListeners();
    return true;
  }

  SecureStorageService get _storage => _ref.read(secureStorageServiceProvider);
  String get address => _connection.address;
  bool get paired => _connection.address.startsWith('theworld://');
  bool? get relayed => _api?.relayed;
  String get code => _connection.code;
  LocalPhase get phase => _phase;
  String? get error => _error;
  List<LocalImageModel> get models =>
      _connection.activeCatalog?.models ?? const [];
  List<LocalModelResource> get registry =>
      _connection.activeCatalog?.registry ?? const [];
  bool get connected => _api != null;
  bool get restoringConnection => _restoring != null;
  Map<String, List<Object>> get results => _results;
  bool get hasJob => _job.pending;
  String? get creationTask => _job.origin?.project;
  String? get queueTask => _job.owner;
  String get target => _connection.target!;
  bool get canCancel =>
      _phase == LocalPhase.pending || _phase == LocalPhase.running;

  /// 选择保存在本机。
  String? get selection => _selection;

  Set<String> get pinnedTerms =>
      Set.unmodifiable(_pins[selection] ?? const <String>{});

  void toggleTerm(String value) {
    final terms = _pins.putIfAbsent(selection!, () => <String>{});
    if (!terms.add(value)) terms.remove(value);
    notifyListeners();
  }

  Map<String, String> get canvasChoices =>
      _connection.activeCatalog?.choices ?? const {};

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
            operation != 'upscale' &&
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
    notifyListeners();
  }

  String? conditionConflict(
    LocalImageModel? model,
    LocalConditions conditions,
  ) =>
      conditions.conflict(model?.composition) ??
      (model == null ? null : upscaleConflict(model, conditions, models));

  void selectWorkflow(String operation, String id) {
    _variantByOperation[_operationSelection(operation)] = id;
    notifyListeners();
  }

  String _operationSelection(String operation) =>
      operation == 'upscale' && _dedicatedOperation(selection) != 'upscale'
      ? operation
      : '$selection/$operation';

  void clearReceiptOperation() {
    if (_receiptOperation == null) return;
    _receiptOperation = null;
    notifyListeners();
  }

  Future<void> selectCanvas(String selection) async {
    _selection = selection;
    notifyListeners();
    await _storage.write(_selectionKey, selection);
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

  bool acceptsSchemePrompt(String? workflow, {
    required bool needsNegative,
  }) {
    final model = workflow == null
        ? canvasDraft('txt2img')?.model
        : models.where((model) => model.id == workflow).firstOrNull;
    final canvas = model?.canvas;
    return canvas?.operation == 'txt2img' &&
        canvas!.bindings.containsKey('prompt') &&
        (!needsNegative || canvas.bindings.containsKey('negative_prompt'));
  }

  LocalWorkflowParameters? get canvasTextParameters {
    final draft = canvasDraft('txt2img');
    if (draft == null || draft.model.canvas == null) return null;
    final model = draft.model;
    final values = draft.parameters.values;
    final seeds = draft.parameters.fields.entries.where(
      (entry) => entry.value['random_seed'] == true || entry.key == 'seed',
    );
    final seed = values[seeds.singleOrNull?.key];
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

  /// 从方案恢复当前可编辑的文生图参数，媒体输入仍由画布单独管理。
  Future<void> restoreSchemeParameters(
    LocalWorkflowParameters snapshot, {
    required int? seed,
  }) async {
    if (busy || hasJob) throw const FormatException('电脑任务仍在进行');
    final model = models.firstWhere((model) => model.id == snapshot.id);
    final canvas = model.canvas!;
    final draft = LocalWorkflowDraft(model);
    final parameters = draft.parameters;
    final seedFields = parameters.fields.entries
        .where(
          (entry) => entry.value['random_seed'] == true || entry.key == 'seed',
        )
        .map((entry) => entry.key)
        .toList();
    if (seed != null && seedFields.length != 1) {
      throw const FormatException('seed');
    }
    final values = <String, Object>{
      for (final entry in snapshot.values.entries)
        if (parameters.fields.containsKey(entry.key) &&
            !seedFields.contains(entry.key) &&
            entry.key != 'batch_size' &&
            entry.value != null)
          entry.key: entry.value as Object,
      for (final field in seedFields) field: seed ?? -1,
    };
    final next = parameters.change(values);
    draft.applyParameters(next);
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
    _drafts[model] = draft;
    await selectCanvas(canvas.model);
    selectWorkflow(canvas.operation, model.id);
  }

  Future<void> restoreReceipt(LocalGenerationReceipt receipt) async {
    if (busy || hasJob) throw const FormatException('电脑任务仍在进行');
    if (_api == null && models.isEmpty) await restore();
    final model = receiptWorkflow(receipt);
    if (model == null) throw FormatException(receipt.workflow);
    final canvas = model.canvas;
    final draft = LocalWorkflowDraft(model)..restore(receipt);
    if (canvas?.operation != 'upscale') _conditions = draft.conditions;
    if (receipt.composition != null) {
      _ref.read(imageWorkflowControllerProvider.notifier).clearSourceImage();
      _receiptOperation = switch (canvas!.operation) {
        'img2img' || 'inpaint' => canvas.operation,
        _ => null,
      };
    }
    _drafts[model] = draft;
    if (canvas != null) {
      final editor = _ref.read(generationParamsNotifierProvider.notifier);
      if (receipt.inputs[canvas.bindings['prompt']] case final String prompt) {
        editor.updatePrompt(prompt);
      }
      if (receipt.inputs[canvas.bindings['negative_prompt']]
          case final String prompt) {
        editor.updateNegativePrompt(prompt);
      }
      _ref
          .read(resolvedCanvasPromptProvider.notifier)
          .useResolved(_ref.read(generationParamsNotifierProvider));
    }
    if (canvas?.operation == 'upscale') {
      selectWorkflow(canvas!.operation, model.id);
    } else {
      await selectCanvas(canvas?.model ?? '#${model.id}');
      if (canvas != null) selectWorkflow(canvas.operation, model.id);
    }
  }

  bool get busy => switch (_phase) {
    LocalPhase.idle ||
    LocalPhase.done ||
    LocalPhase.offline ||
    LocalPhase.failed => false,
    _ => true,
  };

  @override
  void dispose() {
    _connection.close();
    super.dispose();
  }

  Future<void> restore() => _restoring ??= _restore().whenComplete(() {
    _restoring = null;
    // 未配对也会完成恢复，此时没有连接阶段来通知画布结束加载。
    if (_ref.mounted) notifyListeners();
  });

  Future<void> _restore() async {
    if (busy || _api != null) return;
    await _run(LocalPhase.idle, () async {
      if (!_restored) {
        _selection = await _storage.read(_selectionKey);
        if (!_ref.mounted) return;
        _restored = true;
      }
      final saved = await _connection.saved();
      if (!_ref.mounted || saved == null) return;
      _setPhase(LocalPhase.connecting);
      await _job.restore();
      if (!_ref.mounted) return;
      await _connectSaved(saved);
      _setPhase(LocalPhase.idle);
    });
  }

  Future<void> _connectSaved(String saved) async {
    await _connection.reconnect(
      saved,
      onCached: () {
        if (_ref.mounted) notifyListeners();
      },
    );
    _resetCatalog();
  }

  void _resetCatalog() {
    _watching.clear();
    _drafts.clear();
    if (_selection == null || _selection!.isEmpty) {
      _selection = canvasChoices.keys.firstOrNull;
    }
    _results = const {};
  }

  Future<void> connect(String address, String code) async {
    if (_restoring case final restoring?) await restoring;
    if (busy || hasJob) return;
    await _run(LocalPhase.connecting, () async {
      final changed = await _connection.connect(address, code);
      _resetCatalog();
      if (changed) {
        _canvasLocks = const {};
        _pins.clear();
      }
      _setPhase(LocalPhase.idle);
    });
  }

  Future<void> refresh() async {
    if (busy || hasJob) return;
    final previousVersion = _connection.catalog?.version;
    await _run(LocalPhase.connecting, () async {
      await _connection.refresh();
      final nextVersion = _connection.catalog?.version;
      if (previousVersion == null ||
          previousVersion.isEmpty ||
          nextVersion != previousVersion) {
        _drafts.clear();
      }
      if (_selection == null || _selection!.isEmpty) {
        _selection = canvasChoices.keys.firstOrNull;
      }
      _setPhase(LocalPhase.idle);
    });
  }

  ({String positive, String negative}) canvasPrompts(
    ImageParams params, {
    LocalImageModel? workflow,
  }) {
    final resolved = _ref.read(resolvedCanvasPromptProvider);
    if (resolved != null && resolved == ResolvedCanvasPrompt.textOf(params)) {
      return resolved;
    }
    final effective = effectivePromptParams(params);
    final current =
        workflow ??
        canvasDraft(
          canvasOperation(_ref.read(imageWorkflowControllerProvider), params),
        )?.model;
    final fixedTags = CanvasPresets(
      _ref.read(studioShelfProvider),
      _ref.read(fixedTagsNotifierProvider).entries,
      studioModel(current?.canvas?.model, workflow: current?.id),
    );
    final aliases = _ref.read(aliasResolverServiceProvider.notifier);
    String expand(List<String> parts) => parts
        .where((part) => part.trim().isNotEmpty)
        .map(aliases.resolveAliases)
        .join(', ');
    final positive = expand([
      effective.prompt,
      ...pinnedTerms.where(
        (term) =>
            !effective.prompt.split(',').map((s) => s.trim()).contains(term),
      ),
    ]);
    final negative = expand([
      effective.negativePrompt,
    ]);
    return (
      positive: fixedTags.expand(positive, 0),
      negative: fixedTags.expand(negative, 1),
    );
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
    if (workflow.focusedInpaintEnabled || workflow.isOutpaint) {
      throw const FormatException('电脑工作流仅支持整张原图与等尺寸蒙版');
    }
    final prompts = canvasPrompts(params, workflow: draft.model);
    return draft.snapshot({
      'prompt': prompts.positive,
      'negative_prompt': prompts.negative,
      'image': params.sourceImage,
      'mask': params.maskImage,
    });
  }

  // 电脑任务独立于页面生命周期，以网关返回的终态结束。
  Future<GenerationOutcome> generateCanvas(
    ImageWorkflowState workflow,
    ImageParams params, {
    GenerationTask? task,
    bool agent = false,
  }) => _submit(
    () async {
      final draft = canvasDraft(canvasOperation(workflow, params));
      if (draft == null) throw const FormatException('当前模型不支持该操作');
      if (!agent &&
          draft.model.canvas?.bindings.containsKey('prompt') == true &&
          _ref.read(randomPromptModeProvider)) {
        final prompt = await _ref
            .read(imageGenerationNotifierProvider.notifier)
            .generateAndApplyRandomPrompt();
        if (prompt.isNotEmpty) params = params.copyWith(prompt: prompt);
      }
      return prepareCanvas(workflow, params);
    },
    task: task,
    agent: agent,
  );

  Future<GenerationOutcome> generateFromArtwork(
    LocalWorkflowRequest Function() prepare, {
    required LocalImageOrigin origin,
    GenerationTask? task,
    bool agent = false,
  }) => _submit(prepare, origin: origin, task: task, agent: agent);

  Future<GenerationOutcome> submitWorkflow(
    LocalWorkflowRequest request, {
    required String owner,
    required ComputerSettlement settle,
    GenerationTask? task,
  }) => _submit(
    () => request,
    association: (id: owner, settle: settle),
    task: task,
  );

  Future<GenerationOutcome> _submit(
    FutureOr<LocalWorkflowRequest> Function() prepare, {
    ({String id, ComputerSettlement settle})? association,
    LocalImageOrigin? origin,
    GenerationTask? task,
    bool agent = false,
  }) async {
    final run = task ?? GenerationTask();
    if (busy || hasJob) return run.finish(const GenerationBusy());
    if (!connected) return run.finish(const GenerationRejected('电脑未连接'));
    return _execute(run, association, () async {
      if (run.cancellationRequested) return false;
      _results = const {};
      final request = await prepare();
      if (run.cancellationRequested) return false;
      final model = models.where((m) => m.id == request.workflow).firstOrNull;
      if (model == null ||
          (request.version != null &&
              model.operationVersion != request.version)) {
        throw const FormatException('模型操作版本已更新或不可用，请刷新模型能力');
      }
      final conflict =
          request.conditions.conflict(model.composition, agent: agent) ??
          upscaleConflict(model, request.conditions, models, agent: agent);
      if (conflict != null) throw FormatException(conflict);
      final canvas = model.canvas;
      final source = canvas?.operation == 'upscale'
          ? request.inputs[canvas!.bindings['image']] as Uint8List?
          : null;
      if (origin?.project != null &&
          request.version != null &&
          canvas!.operation != 'upscale') {
        final creations = _ref
            .read(generationHistoryStorageServiceProvider)
            .creations;
        if (creations.enabled) {
          await creations.saveSubmission(origin!, request, canvas);
        }
      }
      await _job.submit(
        _api!,
        request,
        canvas,
        association?.id,
        origin,
        source == null ? null : _sourceInfo(source),
        source == null
            ? null
            : request.publishedMedia(
                canvas!.bindings['image'],
                _connection.resources,
              ),
        connectionTarget: target,
        agent: agent,
      );
      return true;
    });
  }

  Future<GenerationOutcome> resume({
    required ComputerSettlement settle,
    GenerationTask? task,
  }) async {
    final run = task ?? GenerationTask();
    if (busy) return run.finish(const GenerationBusy());
    return _execute(run, _association(settle), () async {
      if (!connected && _job.id != null) {
        await _connectSaved((await _connection.saved())!);
      }
      if (_job.id != null &&
          _job.target != null &&
          _job.target != _connection.target) {
        throw const FormatException('请连接受理该任务的电脑');
      }
      return true;
    }, resuming: true);
  }

  ({String id, ComputerSettlement settle})? _association(
    ComputerSettlement settle,
  ) {
    final id = _job.owner;
    return id == null ? null : (id: id, settle: settle);
  }

  Future<GenerationOutcome> _execute(
    GenerationTask run,
    ({String id, ComputerSettlement settle})? association,
    Future<bool> Function() begin, {
    bool resuming = false,
  }) async {
    GenerationOutcome? terminal;
    await _run(resuming ? LocalPhase.pending : LocalPhase.submitting, () async {
      final submitted = await begin();
      if (!_ref.mounted) return;
      if (!submitted) {
        terminal = const GenerationCancelledBeforeStart();
        return;
      }
      final id = _job.id;
      if (id == null) {
        terminal = const GenerationRejected('未收到电脑任务编号，请先查看电脑队列');
        return;
      }
      progress = ComputerProgress();
      _setPhase(LocalPhase.pending);
      final cancellation = run.bindCancel(() async {
        if (_job.id == id && canCancel) await cancel();
      });
      try {
        if (!resuming) await _job.persistAccepted();
      } finally {
        await cancellation;
      }
      run.start(id: id);
      await for (final result in _job.track(_api!)) {
        if (!_ref.mounted) return;
        final status = result['status'] as String;
        progress!.update(result);
        switch (status) {
          case 'pending':
          case 'in_progress':
            run.stage = status == 'pending'
                ? GenerationStage.queued
                : GenerationStage.running;
            _setPhase(
              status == 'pending' ? LocalPhase.pending : LocalPhase.running,
            );
          case 'completed':
            run.stage = GenerationStage.collecting;
            _setPhase(LocalPhase.saving);
            final delivered = await _delivery.collect(
              result['outputs'] as Map<String, dynamic>,
              result['output_names'] as Map<String, dynamic>,
              result.containsKey('workflow') &&
                      (result['canvas'] as Map?)?['operation'] != 'img2video'
                  ? LocalGenerationReceipt.fromJson({
                      ...result,
                      if (_job.sourceInfo != null)
                        'upscaleSource': _job.sourceInfo,
                      if (_job.origin case final origin?)
                        'studioOrigin': origin.toJson(),
                    })
                  : null,
              _job.comparison,
              '$target/job/$id',
            );
            _results = delivered.outputs;
            terminal = delivered;
            return;
          case 'cancelled':
            terminal = const GenerationRunCancelled();
            return;
          case 'failed':
            terminal = GenerationRunFailed(result['error'] as String);
            return;
          default:
            throw FormatException(status);
        }
      }
    });
    if (!_ref.mounted) return run.finish(const GenerationDisposed());
    final outcome =
        terminal ??
        localGenerationFallbackOutcome(
          jobId: _job.id,
          phase: _phase,
          error: _error,
        );
    // 离线或收取失败保留编号，下次只收取，不重新提交。
    if (terminal != null || _job.id == null) {
      await _finish(outcome, association);
    }
    return run.finish(outcome);
  }

  Future<void> cancel() async {
    final id = _job.id;
    if (id == null || !canCancel) return;
    try {
      await _api!.cancel(id);
    } on DioException catch (e) {
      if (_job.id == id && canCancel) _setPhase(_phase, e.message);
    }
  }

  Future<void> forget({required ComputerSettlement settle}) async {
    if (busy || !hasJob) return;
    _setPhase(LocalPhase.saving);
    await _finish(const GenerationRunCancelled(), _association(settle));
  }

  Future<void> _finish(
    GenerationOutcome outcome,
    ({String id, ComputerSettlement settle})? association,
  ) async {
    // 队列写入或清理失败时保留任务，允许按原编号继续收取。
    var cleared = false;
    try {
      if (association != null) {
        await association.settle(association.id, outcome);
      }
      if (_job.origin?.project != null) {
        final creations = _ref
            .read(generationHistoryStorageServiceProvider)
            .creations;
        if (creations.enabled) await creations.clearSubmission();
      }
      await _job.clear();
      cleared = true;
    } finally {
      if (!cleared) _setPhase(LocalPhase.failed);
    }
    switch (outcome) {
      case GenerationRunCompleted():
        _setPhase(LocalPhase.done);
      case GenerationRunFailed(:final errorMessage):
        _setPhase(LocalPhase.failed, errorMessage);
      case GenerationRejected(:final errorCode):
        if (_phase != LocalPhase.offline) {
          _setPhase(LocalPhase.failed, errorCode);
        }
      default:
        _setPhase(LocalPhase.idle);
    }
  }

  // 智能体自行选择中间结果，显式交付时才写入历史。
  Future<LocalImageApi> _agentConnection() async {
    if (_api == null) await restore();
    final api = _api;
    if (api == null) {
      throw const FormatException(
        'Connect to the computer in Local Generation first.',
      );
    }
    return api;
  }

  Future<List<LocalImageModel>> agentModels() async {
    final api = await _agentConnection();
    final models = await api.models();
    if (api != _api) throw const FormatException('已更换电脑连接');
    return models.where((model) => model.agentRunnable).toList();
  }

  Map<String, dynamic>? _sourceInfo(Uint8List bytes) {
    final meta = UnifiedMetadataParser.parseFromImage(bytes).metadata;
    return meta == null
        ? null
        : {
            'prompt': meta.prompt,
            'negative_prompt': meta.negativePrompt,
            'model': meta.model,
            'seed': meta.seed,
            'steps': meta.steps,
            'cfg': meta.scale,
            'sampler': meta.sampler,
            'scheduler': meta.noiseSchedule,
            'workflow': meta.source,
          };
  }

  Future<String> agentSubmit(
    LocalImageModel model,
    Map<String, dynamic> inputs, {
    List<String>? outputs,
    LocalConditions conditions = const LocalConditions(),
    bool strictMask = false,
    String? expectedTarget,
  }) async {
    final api = await _agentConnection();
    if (expectedTarget != null && expectedTarget != target) {
      throw const FormatException('已更换电脑连接');
    }
    if (busy || hasJob) {
      throw const FormatException('Finish the pending local generation first.');
    }
    final canvas = model.canvas;
    final data = {...inputs};
    Map<String, dynamic>? source;
    if (canvas?.operation == 'upscale') {
      final key = canvas!.bindings['image']!;
      final image = data[key];
      if (image is Uint8List) {
        source = _sourceInfo(image);
        if (_connection.resources[image] case final resource?) {
          data[key] = {'resource': resource};
        }
      } else if (image case {'resource': final String id}) {
        final receipt = _connection.receipts[id];
        if (receipt != null) {
          final meta = ComfyGenerationMetadata.fromReceipt(receipt);
          source =
              receipt.source ??
              {
                'model': meta.model,
                'prompt': meta.prompt,
                'negative_prompt': meta.negativePrompt,
                'seed': meta.seed,
                'workflow': meta.source,
                'steps': meta.steps,
                'cfg': meta.scale,
                'sampler': meta.sampler,
                'scheduler': meta.noiseSchedule,
              };
        }
      }
    }
    final id = await api.submit(
      model: model.id,
      mode: 'agent',
      inputs: data,
      version: model.operationVersion,
      conditions: conditions,
      strictMask: strictMask,
      outputs: outputs,
    );
    if (api != _api) throw const FormatException('已更换电脑连接');
    _connection.agentJobs[id] = source;
    return id;
  }

  Future<Map<String, dynamic>> agentStatus(String id) async {
    final api = await _agentConnection();
    if (!_connection.agentJobs.containsKey(id)) {
      throw const FormatException('未知助手任务');
    }
    final result = await api.status(id);
    if (api != _api) throw const FormatException('已更换电脑连接');
    // Agent 可以从多个任务中挑选结果，资源 ID 只在当前连接内有效。
    if (result['status'] == 'completed' &&
        result.containsKey('workflow') &&
        (result['canvas'] as Map?)?['operation'] != 'img2video') {
      final receipt = LocalGenerationReceipt.fromJson({
        ...result,
        if (_connection.agentJobs[id] != null)
          'upscaleSource': _connection.agentJobs[id],
      });
      for (final group in (result['outputs'] as Map).values) {
        for (final item in group as List) {
          if (item case {
            'resource': final String key,
            'type': 'image' || 'mask',
          }) {
            _connection.receipts[key] = receipt;
          }
        }
      }
    }
    return result;
  }

  Future<Map<String, dynamic>> waitAgent(
    String id,
    Duration wait, {
    required void Function() check,
    required void Function(ComputerProgress) update,
  }) async {
    final current = ComputerProgress();
    try {
      while (true) {
        check();
        final result = await agentStatus(id);
        check();
        if (result['status'] != 'pending' &&
            result['status'] != 'in_progress') {
          return result;
        }
        if (current.elapsed.elapsed >= wait) return result;
        current.update(result);
        _watching[id] = current;
        notifyListeners();
        update(current);
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    } finally {
      if (_watching[id] == current) {
        _watching.remove(id);
        if (_ref.mounted) notifyListeners();
      }
    }
  }

  Future<void> agentCancel(String id) async {
    final api = await _agentConnection();
    if (!_connection.agentJobs.containsKey(id)) {
      throw const FormatException('未知助手任务');
    }
    await api.cancel(id);
  }

  Future<Uint8List> agentResource(String resource) async =>
      (await _agentConnection()).resource(resource);

  Future<List<GeneratedImage>> deliverAgentImages(
    List<String> resources, {
    Uint8List? source,
  }) async {
    final api = await _agentConnection();
    return _delivery.deliverAgent(api, resources, source: source);
  }

  Future<void> saveVideo(LocalVideoOutput video, String dialogTitle) =>
      _run(LocalPhase.saving, () async {
        final bytes = await _api!.resource(video.resource);
        final ext = p.extension(video.filename).substring(1);
        await FileExportService.saveBytes(
          bytes: bytes,
          fileName: video.filename,
          dialogTitle: dialogTitle,
          mimeType: 'video/$ext',
          allowedExtensions: [ext],
        );
        _setPhase(LocalPhase.idle);
      });

  Future<void> _run(LocalPhase phase, Future<void> Function() action) async {
    _setPhase(phase);
    try {
      await action();
    } on DioException catch (e) {
      if (e.error is ComputerOffline) {
        _setPhase(LocalPhase.offline);
        return;
      }
      final detail = e.response?.data;
      _setPhase(LocalPhase.failed, detail is String ? detail : e.message);
    } on PlatformException catch (e) {
      _setPhase(LocalPhase.failed, e.message);
    } on HiveError catch (e) {
      _setPhase(LocalPhase.failed, e.message);
    } on FileSystemException catch (e) {
      _setPhase(LocalPhase.failed, e.message);
    } on FormatException catch (e) {
      _setPhase(LocalPhase.failed, e.message);
    }
  }

  void _setPhase(LocalPhase phase, [String? error]) {
    if (!_ref.mounted) return;
    if (phase != LocalPhase.pending && phase != LocalPhase.running) {
      progress = null;
    }
    _phase = phase;
    _error = error;
    notifyListeners();
  }
}
