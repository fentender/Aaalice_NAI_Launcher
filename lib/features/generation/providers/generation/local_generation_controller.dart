import 'dart:async';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:path/path.dart' as p;
import 'package:hive_ce/hive.dart' show HiveError;

import '../../../../core/services/file_export_service.dart';
import '../../../../infrastructure/storage/secure_storage_service.dart';
import '../../../prompt/application/studio_library.dart';
import '../../../library/data/services/metadata/comfy_generation_metadata.dart';
import '../../../../infrastructure/gateway/image_peer.dart';
import '../../../../infrastructure/gateway/local_image_api.dart';
import '../../../../infrastructure/gateway/local_composition.dart';
import '../../../../infrastructure/gateway/local_model_resource.dart';
import '../../../library/services/generation_history_storage_service.dart';
import '../../data/models/image/image_params.dart';
import '../image_generation_provider.dart';
import '../../../prompt/providers/prompt_config_provider.dart';
import '../../../creation/application/image_workflow_controller.dart';
import '../../../library/data/services/metadata/unified_metadata_parser.dart';
import 'computer_connection.dart';
import 'computer_job.dart';
import 'computer_delivery.dart';
import 'local_workflow_draft.dart';
import '../../../creation/application/computer_canvas.dart';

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
  downloading,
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
    return GenerationRejected(error ?? offlineFallback ?? '未收到电脑任务编号，请先查看电脑队列');
  }
  return GenerationRunFailed(
    error ?? offlineFallback ?? '电脑离线',
    recoverable: true,
  );
}

class LocalGenerationController extends ChangeNotifier {
  LocalGenerationController(this._ref);

  final Ref _ref;
  late final canvas = ComputerCanvas(
    _ref,
    models: () => models,
    choices: () => canvasChoices,
    connected: () => connected,
    hasForegroundWork: () => busy || hasJob || restoringConnection,
    persistSelection: persistCanvasSelection,
    onChanged: notifyListeners,
  );
  late final _connection = ComputerConnection(() => _storage);
  late final _job = ComputerJob(_storage);
  late final _delivery = ComputerDelivery(
    _connection,
    (images, {source, batchId}) => _ref
        .read(imageGenerationNotifierProvider.notifier)
        .registerBatch(images, source: source, batchId: batchId),
  );
  LocalImageApi? get _api => _connection.api;
  LocalPhase _phase = LocalPhase.idle;
  bool _uploadingImage = false;
  bool get uploadingImage => _uploadingImage;
  String? _error;
  ComputerProgress? progress;
  final _watching = <String, ComputerProgress>{};
  Map<String, ComputerProgress> get watching => Map.unmodifiable(_watching);
  bool get trackingAgent => _watching.isNotEmpty;
  Map<String, List<Object>> _results = const {};
  bool _restored = false;
  Future<void>? _restoring;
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
  String? get pairingTarget => _connection.target;
  bool get canCancel =>
      _phase == LocalPhase.pending || _phase == LocalPhase.running;

  Map<String, String> get canvasChoices =>
      _connection.activeCatalog?.choices ?? const {};

  @protected
  Future<void> persistCanvasSelection(String selection) =>
      _storage.write(ComputerCanvas.selectionStorageKey, selection);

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
        await canvas.restoreSelection();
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
    canvas.reconcileCatalog();
    _results = const {};
  }

  Future<void> connect(String address, String code) async {
    if (_restoring case final restoring?) await restoring;
    if (busy || hasJob || _job.submittingAgent) return;
    await _run(LocalPhase.connecting, () async {
      final changed = await _connection.connect(address, code);
      _resetCatalog();
      if (changed) {
        canvas.resetWorkflowPreferences();
        await _job.useAgentTarget(target);
      }
      _setPhase(LocalPhase.idle);
    });
  }

  Future<void> refresh() async {
    if (busy || hasJob || _job.submittingAgent || !connected) return;
    await _run(LocalPhase.connecting, () async {
      await _connection.refresh();
      canvas.reconcileCatalog();
      _setPhase(LocalPhase.idle);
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
      final operation = canvas.canvasOperation(workflow, params);
      final draft = canvas.canvasDraft(operation);
      if (draft == null) throw FormatException(operation);
      if (!agent &&
          draft.model.canvas?.bindings.containsKey('prompt') == true &&
          _ref.read(randomPromptModeProvider)) {
        final initialWorkflow = _ref.read(imageWorkflowControllerProvider);
        final initialParams = _ref.read(generationParamsNotifierProvider);
        final initialSelection = canvas.selection;
        final initialValues = draft.parameters.encode();
        final String prompt;
        try {
          prompt = await _ref
              .read(imageGenerationNotifierProvider.notifier)
              .generateAndApplyRandomPrompt(
                model: params.model,
                current: () =>
                    task?.cancellationRequested != true &&
                    _ref.read(imageWorkflowControllerProvider) ==
                        initialWorkflow &&
                    identical(
                      _ref.read(generationParamsNotifierProvider),
                      initialParams,
                    ) &&
                    canvas.selection == initialSelection &&
                    identical(canvas.canvasDraft(operation), draft) &&
                    const DeepCollectionEquality().equals(
                      draft.parameters.encode(),
                      initialValues,
                    ) &&
                    _ref.read(randomPromptModeProvider),
              );
        } on LibraryUnavailable {
          throw const FormatException('当前随机词库不可用');
        } on UnsupportedRandomPromptModelException {
          throw const FormatException('当前模型没有匹配的随机词库');
        }
        if (prompt.isEmpty) {
          throw const FormatException('抽词没有应用新的提示词');
        }
        params = _ref.read(generationParamsNotifierProvider);
      }
      return canvas.prepareCanvas(workflow, params);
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
    required ({int count, double interval}) statusRetry,
    GenerationTask? task,
  }) => _submit(
    () => request,
    association: (id: owner, settle: settle),
    statusRetry: statusRetry,
    task: task,
  );

  Future<GenerationOutcome> _submit(
    FutureOr<LocalWorkflowRequest> Function() prepare, {
    ({String id, ComputerSettlement settle})? association,
    ({int count, double interval})? statusRetry,
    LocalImageOrigin? origin,
    GenerationTask? task,
    bool agent = false,
  }) async {
    final run = task ?? GenerationTask();
    if (busy || hasJob || _job.submittingAgent) {
      return run.finish(const GenerationBusy());
    }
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
      final submission = agent ? request.forAgent(model) : request;
      final canvas = model.canvas;
      final source = canvas?.operation == 'upscale'
          ? request.inputs[canvas!.bindings['image']] as Uint8List?
          : null;
      final resource = source == null
          ? null
          : request.publishedMedia(
              canvas!.bindings['image'],
              _connection.resourceFor,
            );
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
      final uploadsImage = _hasInlineImageUpload(request, canvas, resource);
      if (_uploadingImage != uploadsImage) {
        _uploadingImage = uploadsImage;
        if (_ref.mounted) notifyListeners();
      }
      return _job.submit(
        _api!,
        submission,
        canvas,
        association?.id,
        origin,
        source == null ? null : _sourceInfo(source),
        resource,
        target: target,
        agent: agent,
        task: run,
      );
    }, statusRetry: statusRetry);
  }

  Future<GenerationOutcome> resume({
    required ComputerSettlement settle,
    ({int count, double interval})? statusRetry,
    GenerationTask? task,
  }) async {
    final run = task ?? GenerationTask();
    if (busy) return run.finish(const GenerationBusy());
    return _execute(
      run,
      _association(settle),
      () async {
        if (!connected && _job.id != null) {
          await _connectSaved((await _connection.saved())!);
        }
        return true;
      },
      resuming: true,
      statusRetry: statusRetry,
    );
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
    ({int count, double interval})? statusRetry,
  }) async {
    GenerationOutcome? terminal;
    await _run(
      resuming ? LocalPhase.connecting : LocalPhase.submitting,
      () async {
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
        final api = _api!;
        final jobTarget = target;
        progress = ComputerProgress();
        _setPhase(LocalPhase.pending);
        await run.bindCancel(() async {
          if (_job.id == id && canCancel) await cancel();
        });
        final updates = _job.track(
          api,
          target: jobTarget,
          retry: association == null ? null : statusRetry,
          canRetry: () => _ref.mounted && !run.cancellationRequested,
          task: run,
        );
        await for (final result in updates) {
          if (!_ref.mounted) return;
          _connection.checkCurrent(api);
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
              _setPhase(LocalPhase.downloading);
              final delivered = await _delivery.collect(
                api,
                result['outputs'] as Map<String, dynamic>,
                result['output_names'] as Map<String, dynamic>,
                _job.receiptFor(result),
                _job.comparison,
                _job.batchId(jobTarget),
                onSaving: () {
                  run.stage = GenerationStage.saving;
                  _setPhase(LocalPhase.saving);
                },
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
      },
    );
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
      await _job.cancel(_api!, expectedId: id);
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
        if (_connection.resourceFor(image) case final resource?) {
          data[key] = {'resource': resource};
        }
      } else if (image case {'resource': final String id}) {
        final receipt = _connection.receiptFor(id);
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
    final id = await _job.submitAgent(
      api,
      target: target,
      model: model.id,
      inputs: data,
      version: model.operationVersion,
      conditions: conditions,
      strictMask: strictMask,
      outputs: outputs,
      source: source,
    );
    _connection.checkCurrent(api);
    return id;
  }

  Future<Map<String, dynamic>> agentStatus(String id) async {
    final api = await _agentConnection();
    final jobTarget = target;
    final (:result, :source) = await _job.agentStatus(
      api,
      target: jobTarget,
      id: id,
    );
    _connection.rememberAgentOutputs(api, result, source: source);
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
    await _job.cancelAgent(api, target: target, id: id);
  }

  Future<Uint8List> agentResource(String resource) async =>
      (await _agentConnection()).resource(resource);

  Future<List<GeneratedImage>> deliverAgentImages(
    List<String> resources, {
    required String deliveryId,
    required String expectedTarget,
    Uint8List? source,
  }) async {
    final api = await _agentConnection();
    if (pairingTarget != expectedTarget) {
      throw const FormatException('已更换电脑连接');
    }
    return _delivery.deliverAgent(
      api,
      resources,
      deliveryId: deliveryId,
      source: source,
    );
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
    } on UnconfirmedImageSubmission {
      _setPhase(LocalPhase.failed, '未确认电脑是否已受理，请继续获取结果，勿重复提交');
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
    if (phase != LocalPhase.submitting) {
      _uploadingImage = false;
    }
    _phase = phase;
    _error = error;
    notifyListeners();
  }

  static bool _containsInlineBytes(Object? value) => switch (value) {
    Uint8List() => true,
    final List items => items.any(_containsInlineBytes),
    _ => false,
  };

  static bool _hasInlineImageUpload(
    LocalWorkflowRequest request,
    LocalCanvasOperation? canvas,
    String? resource,
  ) {
    final reusedKey = resource == null ? null : canvas?.bindings['image'];
    return request.conditions.references.any(
          (reference) => _containsInlineBytes(reference.image),
        ) ||
        request.inputs.entries.any(
          (entry) =>
              entry.key != reusedKey && _containsInlineBytes(entry.value),
        );
  }
}
