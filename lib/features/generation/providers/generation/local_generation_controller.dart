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
import '../../../../core/utils/app_logger.dart';
import '../../../../infrastructure/storage/secure_storage_service.dart';
import '../../../../infrastructure/storage/secure_storage_unavailable_exception.dart';
import '../../../library/data/services/metadata/comfy_generation_metadata.dart';
import '../../../../infrastructure/gateway/image_peer.dart';
import '../../../../infrastructure/gateway/local_image_api.dart';
import '../../../../infrastructure/gateway/local_composition.dart';
import '../../../../infrastructure/gateway/local_model_resource.dart';
import '../../../library/services/generation_history_storage_service.dart';
import '../image_generation_provider.dart';
import '../../../model_catalog/model_catalog.dart';
import '../../../model_catalog/workflow_definition.dart';
import '../../../library/data/services/metadata/unified_metadata_parser.dart';
import 'computer_connection.dart';
import 'computer_agent_jobs.dart';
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

enum GenerationSource { canvas, artwork, queue }

/// 持久配对身份用于恢复，连接对象只验证本次尚未发送的操作。
final class ComputerWorkflowTarget {
  ComputerWorkflowTarget._(this.pairing, this._api, this.model)
    : revision = WorkflowDefinition.fromModel(model).revision;

  final String pairing;
  final LocalImageApi _api;
  final LocalImageModel model;
  final String revision;

  @visibleForTesting
  ComputerWorkflowTarget.forTesting(
    String pairing,
    LocalImageApi api,
    LocalImageModel model,
  ) : this._(pairing, api, model);
}

final class PreparedComputerGeneration {
  PreparedComputerGeneration._(
    this.workflow,
    this.source,
    this.request,
    this.origin,
    this._sourceResource,
  );

  final id = LocalImageApi.newRequestId();
  final ComputerWorkflowTarget workflow;
  final GenerationSource source;
  final LocalWorkflowRequest request;
  final LocalImageOrigin? origin;
  final String? _sourceResource;
  bool _claimed = false;
}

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
  ComputerCanvas? _observedCanvas;
  ComputerCanvas get canvas {
    if (_observedCanvas case final current?) return current;
    final current = _ref.read(computerCanvasProvider);
    current.addListener(notifyListeners);
    return _observedCanvas = current;
  }

  late final _connection = ComputerConnection(() => _storage);
  late final _agentJobs = ComputerAgentJobs(_storage);
  late final _job = ComputerJob(_storage, _agentJobs, _localImage);
  late final _delivery = ComputerDelivery(
    _connection,
    (images, {source, batchId}) => _ref
        .read(imageGenerationNotifierProvider.notifier)
        .registerBatch(images, source: source, batchId: batchId),
    _localImage,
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

  Uint8List? loraSampleSync(
    LoraProfile profile,
    LoraSample sample, {
    required bool thumbnail,
  }) => _catalogForLoraSample(
    profile,
    sample,
  )?.loraSampleSync(profile, sample, thumbnail: thumbnail);

  Future<Uint8List> loraSample(
    LoraProfile profile,
    LoraSample sample, {
    required bool thumbnail,
  }) async {
    final catalog = _catalogForLoraSample(profile, sample);
    if (catalog == null) throw StateError('LoRA 样例已更新');
    final pairing = _connection.target;
    final bytes = await catalog.loraSample(
      profile,
      sample,
      thumbnail: thumbnail,
    );
    if (_connection.target != pairing ||
        _catalogForLoraSample(profile, sample) == null) {
      throw StateError('LoRA 样例已更新');
    }
    return bytes;
  }

  ModelCatalog? _catalogForLoraSample(LoraProfile profile, LoraSample sample) {
    final catalog = _connection.activeCatalog;
    final published = catalog?.registry
        .where((resource) => resource.id == profile.resourceId)
        .singleOrNull
        ?.loraProfile;
    if (published == null ||
        published.version != profile.version ||
        published.resourceVersion != profile.resourceVersion ||
        !published.samples.any(
          (current) =>
              current.id == sample.id &&
              current.resourceVersion == published.resourceVersion &&
              current.resourceVersion == sample.resourceVersion &&
              current.image == sample.image &&
              current.thumbnail == sample.thumbnail,
        )) {
      return null;
    }
    return catalog;
  }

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

  /// 保存编辑时的权重和展示版本，避免旧草稿或迟到响应覆盖已刷新的展厅。
  Future<LoraProfile?> syncLoraProfile(
    LoraProfile profile, {
    required List<LoraSampleEdit> samples,
  }) async {
    LoraProfile? published() => _connection.catalog?.registry
        .where((resource) => resource.id == profile.resourceId)
        .singleOrNull
        ?.loraProfile;

    final api = _api;
    final original = published();
    if (api == null ||
        original?.version != profile.version ||
        original?.resourceVersion != profile.resourceVersion) {
      return null;
    }
    final updated = await api.updateLoraProfile(profile, samples: samples);
    if (!_ref.mounted || api != _api) return null;

    final current = published();
    if (current?.resourceVersion != updated.resourceVersion) return null;
    if (current?.version == updated.version) return updated;
    if (current?.version != original!.version) return null;

    _connection.catalog = _connection.catalog!.withUpdatedLoraProfile(updated);
    notifyListeners();
    return updated;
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
  bool get needsConnection => !connected || phase == LocalPhase.offline;
  Object? get agentConnectionIdentity => _api;
  bool get restoringConnection => _restoring != null;
  bool get _foregroundBlocked =>
      busy || hasJob || restoringConnection || _job.submittingAgent;
  bool get canPrepareForeground => connected && !_foregroundBlocked;

  /// 已冻结的生成不占用编辑器；重新配对或等待恢复期间仍保护原目标。
  bool get canEditCanvas =>
      connected && !restoringConnection && (!hasJob || busy);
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
    _observedCanvas?.removeListener(notifyListeners);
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
    unawaited(_confirmDelivery(target, const []));
    _watching.clear();
    canvas.reconcileCatalog();
    _results = const {};
  }

  Future<void> connect(String address, String code) async {
    if (_restoring case final restoring?) await restoring;
    if (_foregroundBlocked) return;
    await _run(LocalPhase.connecting, () async {
      await canvas.restoreLoras();
      if (!_ref.mounted) return;
      await _connection.connect(address, code);
      _resetCatalog();
      _setPhase(LocalPhase.idle);
    });
  }

  Future<void> refresh() async {
    if (!canPrepareForeground) return;
    await _run(LocalPhase.connecting, () async {
      await _connection.refresh();
      canvas.reconcileCatalog();
      _setPhase(LocalPhase.idle);
    });
  }

  ComputerWorkflowTarget captureWorkflow(LocalImageModel model) {
    final api = _api;
    if (api == null) throw const FormatException('电脑未连接');
    return ComputerWorkflowTarget._(target, api, model);
  }

  ComputerWorkflowTarget captureQueuedWorkflow(
    String pairing,
    String workflow, {
    String? revision,
    LocalOperationVersion? version,
  }) {
    if (pairingTarget != pairing || !connected) {
      throw const FormatException('队列任务需要连接入队时使用的电脑');
    }
    final LocalImageModel? model;
    if (version != null) {
      model = models
          .where((candidate) => candidate.operationVersion == version)
          .singleOrNull;
      if (model == null) {
        throw const FormatException('队列任务对应的模型能力已更新或不可用，请刷新后重新入队');
      }
    } else {
      throw const FormatException('队列任务缺少新协议版本凭据，请刷新后重新入队');
    }
    final binding = captureWorkflow(model);
    if (revision != null && binding.revision != revision) {
      throw const FormatException('队列任务的模型能力约束已变更，请重新确认');
    }
    return binding;
  }

  void checkWorkflow(ComputerWorkflowTarget workflow) {
    _checkConnection(workflow);
    final current = _currentFor(workflow.model);
    if (current == null ||
        WorkflowDefinition.fromModel(current).revision != workflow.revision) {
      throw const FormatException('模型能力已变更，请刷新后重新确认');
    }
  }

  LocalImageModel? _currentFor(LocalImageModel model) {
    final version = model.operationVersion;
    if (version != null) {
      return _connection.activeCatalog?.definitions
          .where(
            (item) =>
                item.operationVersion?.model == version.model &&
                item.operationVersion?.operation == version.operation,
          )
          .singleOrNull;
    }
    return _connection.activeCatalog?.definitions
        .where((item) => item.id == model.id)
        .singleOrNull;
  }

  /// 创作业务可查询全量发布定义，手动列表仍使用 models 的投影。
  LocalImageModel? publishedWorkflow(String id) => _connection
      .activeCatalog
      ?.definitions
      .where((model) => model.id == id)
      .firstOrNull;

  List<LocalImageModel> get publishedWorkflows =>
      _connection.activeCatalog?.definitions ?? models;

  void _checkConnection(ComputerWorkflowTarget workflow) {
    if (pairingTarget != workflow.pairing || !identical(_api, workflow._api)) {
      throw const FormatException('已更换电脑连接');
    }
    _connection.checkCurrent(workflow._api);
  }

  LocalWorkflowRequest validateManualRequest(
    LocalWorkflowRequest request,
    ComputerWorkflowTarget workflow,
  ) {
    final definition = WorkflowDefinition.fromModel(workflow.model);
    final manual = request.forManual(workflow.model);
    for (final MapEntry(:key, :value) in manual.inputs.entries) {
      final field = definition.inputs[key]!;
      bool accepted(Object? input) {
        if (WorkflowDefinition.mediaTypes.contains(field['type']) &&
            input is Map &&
            input['resource'] is String) {
          return true;
        }
        return WorkflowDefinition.acceptsValue(field, input);
      }

      final count = field['count'] as int?;
      final valid = count == null
          ? accepted(value)
          : value is List && value.length == count && value.every(accepted);
      if (!valid) throw FormatException('当前模型操作不接受参数 $key 的值');
    }
    if (!manual.outputs.every(definition.outputs.containsKey)) {
      throw const FormatException('此模型操作已不支持选定的输出，请重新选择');
    }
    return manual;
  }

  Future<void> confirmPublishedWorkflow(
    ComputerWorkflowTarget workflow, {
    bool agent = false,
    LocalConditions conditions = const LocalConditions(),
  }) => confirmPublishedWorkflows([(workflow, conditions)], agent: agent);

  /// 同组方案共享这次连接的发布目录，各自复核操作和组合条件。
  Future<void> confirmPublishedWorkflows(
    List<(ComputerWorkflowTarget, LocalConditions)> requests, {
    required bool agent,
  }) async {
    final (first, _) = requests.first;
    for (final (workflow, _) in requests) {
      _checkConnection(workflow);
    }
    final List<LocalImageModel> catalog;
    try {
      catalog = await first._api.models();
    } on DioException {
      // 更换连接会关闭旧请求，即使没有收到目录也应返回明确的连接错误。
      _checkConnection(first);
      rethrow;
    }
    _checkConnection(first);
    for (final (workflow, conditions) in requests) {
      _validatePublishedWorkflow(workflow, conditions, catalog, agent: agent);
    }
  }

  void _validatePublishedWorkflow(
    ComputerWorkflowTarget workflow,
    LocalConditions conditions,
    List<LocalImageModel> catalog, {
    required bool agent,
  }) {
    final expected = workflow.model.operationVersion;
    final current = expected == null
        ? null
        : catalog
              .where(
                (model) =>
                    model.operationVersion?.model == expected.model &&
                    model.operationVersion?.operation == expected.operation,
              )
              .singleOrNull;
    if (current == null ||
        (agent && !current.agentRunnable) ||
        WorkflowDefinition.fromModel(current).revision != workflow.revision) {
      throw const FormatException('模型能力已变更，请刷新后重新确认');
    }
    if (current.selectionError case final error?
        when conditions.isEmpty ||
            current.composition?.combinations.isNotEmpty != true) {
      throw FormatException(error);
    }
    _validateComposition(current, expected, conditions, catalog, agent: agent);
  }

  void _validateComposition(
    LocalImageModel model,
    LocalOperationVersion? version,
    LocalConditions conditions,
    Iterable<LocalImageModel> catalog, {
    required bool agent,
  }) {
    if (version == null || model.operationVersion != version) {
      throw const FormatException('模型操作版本已更新或不可用，请刷新模型能力');
    }
    final conflict =
        conditions.conflict(model.composition, agent: agent) ??
        upscaleConflict(model, conditions, catalog, agent: agent);
    if (conflict != null) throw FormatException(conflict);
  }

  PreparedComputerGeneration prepareGeneration(
    LocalWorkflowRequest request, {
    required ComputerWorkflowTarget workflow,
    required GenerationSource source,
    LocalImageOrigin? origin,
  }) {
    checkWorkflow(workflow);
    if (request.version == null ||
        request.version != workflow.model.operationVersion) {
      throw const FormatException('生成请求与模型能力版本不一致');
    }
    final canvas = workflow.model.canvas;
    return PreparedComputerGeneration._(
      workflow,
      source,
      request,
      origin,
      request.publishedMedia(
        canvas?.bindings['image'],
        _connection.resourceFor,
      ),
    );
  }

  static Object? _freezeInput(Object? value) => switch (value) {
    final Uint8List bytes => Uint8List.fromList(bytes).asUnmodifiableView(),
    final List values => List.unmodifiable(values.map(_freezeInput)),
    final Map<String, dynamic> values => Map<String, dynamic>.unmodifiable(
      values.map((key, child) => MapEntry(key, _freezeInput(child))),
    ),
    _ => value,
  };

  static Iterable<String> _resourceIds(Object? value) sync* {
    switch (value) {
      case {'resource': final String id}:
        yield id;
      case Uint8List():
        return;
      case final List values:
        for (final child in values) {
          yield* _resourceIds(child);
        }
      case final Map values:
        for (final child in values.values) {
          yield* _resourceIds(child);
        }
    }
  }

  Future<GenerationOutcome> submitPrepared(
    PreparedComputerGeneration prepared, {
    GenerationTask? task,
    bool agent = false,
    bool Function()? stillCurrent,
    String? owner,
    ComputerSettlement? settle,
    ({int count, double interval})? statusRetry,
  }) async {
    final run = task ?? GenerationTask();
    if (_foregroundBlocked) {
      return run.finish(const GenerationBusy());
    }
    if (!connected) return run.finish(const GenerationRejected('电脑未连接'));
    if (prepared._claimed) {
      return run.finish(const GenerationRejected('生成请求已提交'));
    }
    final association = owner == null ? null : (id: owner, settle: settle!);
    final binding = prepared.workflow;
    void ensureCurrent() {
      checkWorkflow(binding);
      if (stillCurrent?.call() == false) throw const FormatException('创作目标已变更');
      if (prepared.origin case final origin? when owner != null) {
        final store = _ref
            .read(generationHistoryStorageServiceProvider)
            .creations;
        if (store.find(origin.id)?.token != origin.project) {
          throw const FormatException('原作品已删除或替换');
        }
      }
    }

    prepared._claimed = true;
    return _execute(run, association, () async {
      if (run.cancellationRequested) return false;
      ensureCurrent();
      _results = const {};
      final request = agent
          ? prepared.request.forAgent(binding.model)
          : validateManualRequest(prepared.request, binding);
      _validateComposition(
        binding.model,
        request.version,
        request.conditions,
        publishedWorkflows,
        agent: agent,
      );
      await _agentJobs.checkResources(
        binding.pairing,
        _resourceIds([request.inputs, request.conditions.toJson()]).toSet(),
      );
      await confirmPublishedWorkflow(
        binding,
        agent: agent,
        conditions: request.conditions,
      );
      ensureCurrent();
      if (run.cancellationRequested) return false;
      final canvas = binding.model.canvas;
      final source = canvas?.operation == 'upscale'
          ? request.inputs[canvas!.bindings['image']]
          : null;
      final uploadsImage = _hasInlineImageUpload(
        request,
        canvas,
        prepared._sourceResource,
      );
      if (_uploadingImage != uploadsImage) {
        _uploadingImage = uploadsImage;
        if (_ref.mounted) notifyListeners();
      }
      final origin = prepared.origin;
      final creations =
          origin?.project != null &&
              request.version != null &&
              canvas != null &&
              canvas.operation != 'upscale'
          ? _ref.read(generationHistoryStorageServiceProvider).creations
          : null;
      try {
        if (creations?.enabled == true) {
          await creations!.saveSubmission(origin!, request, canvas!);
          ensureCurrent();
        }
        return await _job.submit(
          binding._api,
          request,
          canvas,
          owner,
          origin,
          source is Uint8List ? _sourceInfo(source) : null,
          prepared._sourceResource,
          target: binding.pairing,
          requestId: prepared.id,
          agent: agent,
          task: run,
          ensureCurrent: ensureCurrent,
        );
      } finally {
        // 已发送或受理不明的组合须保留作品提交记录，供按原任务恢复。
        if (creations?.enabled == true && _job.id == null) {
          await creations!.clearSubmission();
        }
      }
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
    String? deliveryTarget;
    List<String> deliveredIds = const [];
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
              deliveryTarget = jobTarget;
              deliveredIds = _resourceIds(result['outputs']).toList();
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
      if (deliveryTarget != null) {
        await _confirmDelivery(deliveryTarget!, deliveredIds);
      }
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

  Future<({String target, Object connection, List<LocalImageModel> models})>
  agentCatalog() async {
    final api = await _agentConnection();
    final pairing = target;
    final discovered = await api.models();
    _connection.checkCurrent(api);
    return (
      target: pairing,
      connection: api,
      models: discovered.where((model) => model.agentRunnable).toList(),
    );
  }

  Future<List<LocalImageModel>> agentModels() async =>
      (await agentCatalog()).models;

  /// 审批或附件读取后核对发现阶段的连接，包括同一配对重新建立的连接。
  bool isAgentConnectionCurrent(
    String expectedTarget,
    Object expectedConnection,
  ) =>
      _ref.mounted &&
      pairingTarget == expectedTarget &&
      identical(_api, expectedConnection);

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
    required String expectedTarget,
    required Object expectedConnection,
    List<String>? outputs,
    LocalConditions conditions = const LocalConditions(),
    bool strictMask = false,
    String? sessionId,
    bool Function()? stillCurrent,
  }) {
    if (!isAgentConnectionCurrent(expectedTarget, expectedConnection)) {
      throw const FormatException('已更换电脑连接');
    }
    final api = _api!;
    final binding = ComputerWorkflowTarget._(expectedTarget, api, model);
    return _submitAgent(
      binding,
      inputs,
      outputs: outputs,
      conditions: conditions,
      strictMask: strictMask,
      sessionId: sessionId,
      stillCurrent: stillCurrent,
    );
  }

  Future<String> agentSubmitPrepared(
    PreparedComputerGeneration prepared, {
    String? sessionId,
    bool Function()? stillCurrent,
  }) {
    if (prepared._claimed) throw const FormatException('生成请求已提交');
    checkWorkflow(prepared.workflow);
    prepared._claimed = true;
    final request = prepared.request.forAgent(prepared.workflow.model);
    _validateComposition(
      prepared.workflow.model,
      request.version,
      request.conditions,
      publishedWorkflows,
      agent: true,
    );
    return _submitAgent(
      prepared.workflow,
      request.inputs,
      outputs: request.outputs,
      conditions: request.conditions,
      requestId: prepared.id,
      strictMask: request.strictMask,
      sessionId: sessionId,
      stillCurrent: stillCurrent,
      sourceResource: prepared._sourceResource,
    );
  }

  Future<String> _submitAgent(
    ComputerWorkflowTarget binding,
    Map<String, dynamic> inputs, {
    List<String>? outputs,
    String? sessionId,
    bool Function()? stillCurrent,
    String? requestId,
    bool strictMask = false,
    LocalConditions conditions = const LocalConditions(),
    String? sourceResource,
  }) async {
    final api = binding._api;
    final model = binding.model;
    void ensureCurrent() {
      _checkConnection(binding);
      if (stillCurrent?.call() == false) {
        throw const FormatException('创作目标已变更');
      }
    }

    ensureCurrent();
    if (busy || hasJob) {
      throw const FormatException('Finish the pending local generation first.');
    }
    final canvas = model.canvas;
    final data = inputs.map((key, value) => MapEntry(key, _freezeInput(value)));
    final composition = conditions.frozen();
    final selected = outputs == null
        ? null
        : List<String>.unmodifiable(outputs);
    await _agentJobs.checkResources(
      binding.pairing,
      _resourceIds([data, composition.toJson()]).toSet(),
    );
    ensureCurrent();
    Map<String, dynamic>? source;
    if (canvas?.operation == 'upscale') {
      final key = canvas!.bindings['image']!;
      final image = data[key];
      if (image is Uint8List) {
        source = _sourceInfo(image);
        if ((sourceResource ??
                _connection.resourceFor(inputs[key] as Uint8List))
            case final resource?) {
          data[key] = {'resource': resource};
        }
      } else if (image case {'resource': final String id}) {
        final receipt = (await _agentJobs.candidateReceipts(binding.pairing, [
          id,
        ]))[id];
        ensureCurrent();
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
    if ((canvas?.bindings['image'], sourceResource) case (
      final String key,
      final String resource,
    ) when canvas?.operation != 'upscale') {
      data[key] = {'resource': resource};
    }
    // 重新读取权限和实际工作流定义，附件准备期间的发布变更不能沿用旧定义。
    await confirmPublishedWorkflow(
      binding,
      agent: true,
      conditions: composition,
    );
    ensureCurrent();
    if (busy || hasJob) {
      throw const FormatException('Finish the pending local generation first.');
    }
    final submission = _job.submitAgent(
      api,
      target: binding.pairing,
      model: model.id,
      inputs: data,
      outputs: selected,
      version: model.operationVersion,
      conditions: composition,
      source: source,
      sessionId: sessionId,
      ensureCurrent: ensureCurrent,
      preparedId: requestId,
      strictMask: strictMask,
    );
    if (_ref.mounted) notifyListeners();
    try {
      final id = await submission;
      _connection.checkCurrent(api);
      return id;
    } finally {
      if (_ref.mounted) notifyListeners();
    }
  }

  Future<Map<String, dynamic>> agentStatus(String id) async {
    final api = await _agentConnection();
    return _agentStatus(api, target, id);
  }

  Future<Map<String, dynamic>> _agentStatus(
    LocalImageApi api,
    String jobTarget,
    String id,
  ) async {
    _connection.checkCurrent(api);
    final result = await _job.agentStatus(api, target: jobTarget, id: id);
    _connection.checkCurrent(api);
    return result;
  }

  Future<Map<String, dynamic>> waitAgent(
    String id,
    Duration wait, {
    required void Function() check,
    required void Function(ComputerProgress) update,
    String? expectedTarget,
  }) async {
    check();
    final api = await _agentConnection();
    final jobTarget = target;
    if (expectedTarget != null && expectedTarget != jobTarget) {
      throw const FormatException('已更换电脑连接');
    }
    final current = ComputerProgress();
    try {
      while (true) {
        check();
        final result = await _agentStatus(api, jobTarget, id);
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

  Future<void> agentCancel(String id, {String? expectedTarget}) async {
    final api = await _agentConnection();
    final jobTarget = target;
    if (expectedTarget != null && expectedTarget != jobTarget) {
      throw const FormatException('已更换电脑连接');
    }
    await _job.cancelAgent(api, target: jobTarget, id: id);
  }

  Future<Uint8List> agentResource(String resource) async {
    final api = await _agentConnection();
    final owner = target;
    await _agentJobs.checkResources(owner, {resource});
    _connection.checkCurrent(api);
    final bytes = await _localImage(resource) ?? await api.resource(resource);
    _connection.checkCurrent(api);
    return bytes;
  }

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
    final receipts = await _agentJobs.candidateReceipts(
      expectedTarget,
      resources,
    );
    _connection.checkCurrent(api);
    final images = await _delivery.deliverAgent(
      api,
      resources,
      deliveryId: deliveryId,
      source: source,
      receipts: receipts,
    );
    final links = {
      for (final (index, resource) in resources.indexed)
        if (resource.startsWith('fifo_')) resource: images[index].id,
    };
    if (links.isNotEmpty) await _agentJobs.linkImages(expectedTarget, links);
    return images;
  }

  Future<Uint8List?> _localImage(String resource) async {
    if (!resource.startsWith('fifo_')) return null;
    final history = _ref.read(generationHistoryStorageServiceProvider);
    final id = await _agentJobs.localImage(target, resource);
    if (id == null) return null;
    final image = await history.find(id);
    if (image != null) return image.bytes;
    if (history.creations.find(id) == null) return null;
    return (await history.creations.image(id)).bytes;
  }

  Future<void> _confirmDelivery(String owner, List<String> resources) async {
    if (!_ref.mounted) return;
    final history = _ref.read(generationHistoryStorageServiceProvider);
    final delivered = resources.where((id) => id.startsWith('fifo_')).toList();
    final ids = await history.pendingReceipts(owner, delivered);
    final api = _api;
    if (ids.isEmpty || api == null || pairingTarget != owner) return;
    try {
      await api.confirmDelivery(ids);
      await history.confirmReceipts(owner, ids);
    } on DioException catch (error) {
      // 本地结算已经完成，不能因回执中断重发生成请求。
      AppLogger.w('电脑未收到交付确认，继续保护临时图片：${error.type}', 'ComputerDelivery');
    }
  }

  Future<void> rememberAgentDelivery({
    required String sessionId,
    required String expectedTarget,
    required String deliveryId,
    required List<String> resources,
    Map<String, dynamic> metadata = const {},
  }) async {
    if (pairingTarget != expectedTarget) throw const FormatException('已更换电脑连接');
    final api = _api;
    if (api == null) throw const FormatException('电脑未连接');
    await _agentJobs.rememberDelivery(
      sessionId,
      expectedTarget,
      deliveryId,
      resources,
      metadata,
      ensureCurrent: () => _connection.checkCurrent(api),
    );
  }

  Future<StoredAgentDelivery?> findAgentDelivery({
    required String sessionId,
    required String expectedTarget,
    required String deliveryId,
  }) async {
    if (pairingTarget != expectedTarget) return null;
    return _agentJobs.findDelivery(sessionId, expectedTarget, deliveryId);
  }

  Future<void> finishAgentDelivery({
    required String sessionId,
    required String expectedTarget,
    required String deliveryId,
  }) async {
    final released = await _agentJobs.finishDelivery(
      sessionId,
      expectedTarget,
      deliveryId,
    );
    await _confirmDelivery(expectedTarget, released);
  }

  Future<void> forgetAgentSession(String sessionId) async {
    final released = await _agentJobs.forgetSession(sessionId);
    for (final entry in released.entries) {
      await _confirmDelivery(entry.key, entry.value);
    }
  }

  Future<void> invalidateAgentTarget(String expectedTarget) =>
      _agentJobs.forgetTarget(expectedTarget);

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
    } on SecureStorageUnavailableException catch (e) {
      _setPhase(LocalPhase.failed, e.toString());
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
