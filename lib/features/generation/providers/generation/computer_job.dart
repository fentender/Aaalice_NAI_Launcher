import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:hive_ce/hive.dart' show HiveError;

import '../../../../infrastructure/storage/secure_storage_service.dart';
import '../../../../infrastructure/storage/secure_storage_unavailable_exception.dart';
import '../../../../infrastructure/gateway/local_image_api.dart';
import '../../../../infrastructure/gateway/local_composition.dart';
import 'computer_agent_jobs.dart';
import 'generation_outcome.dart';
import 'local_workflow_draft.dart';

/// 持有当前自动交付任务和显式交付的助手任务。提交后只能通过已登记的身份查收或取消。
final class ComputerJob {
  ComputerJob(this.storage, this._agentJobs, this._localImage);

  static const _key = 'theworld.pendingJob';
  final SecureStorageService storage;
  final ComputerAgentJobs _agentJobs;
  final Future<Uint8List?> Function(String) _localImage;
  _JobRecord? _foreground;
  Uint8List? _comparison;
  int _agentSubmitting = 0;

  String? get id => _foreground?.lookupId;
  String? get owner => _foreground?.owner;
  LocalImageOrigin? get origin => _foreground?.origin;
  Uint8List? get comparison => _comparison;
  bool get pending => _foreground != null;
  bool get submittingAgent => _agentSubmitting != 0;

  Future<void> restore() async {
    final saved = await storage.read(_key);
    if (saved == null || saved.isEmpty) return;
    _foreground = _JobRecord.restore(saved);
  }

  Future<bool> submit(
    LocalImageApi api,
    LocalWorkflowRequest request,
    LocalCanvasOperation? canvas,
    String? association,
    LocalImageOrigin? parent,
    Map<String, dynamic>? source,
    String? resource, {
    required String target,
    required String requestId,
    required void Function() ensureCurrent,
    bool agent = false,
    GenerationTask? task,
  }) async {
    if (_foreground != null || submittingAgent) {
      throw const FormatException('电脑任务仍在提交或等待完成');
    }
    final record = _JobRecord(
      requestId: requestId,
      target: target,
      owner: association,
      origin: parent,
      source: source,
    );
    final imageField = canvas?.bindings['image'];
    if (imageField != null &&
        const {'inpaint', 'img2img', 'upscale'}.contains(canvas!.operation)) {
      final image = request.inputs[imageField];
      _comparison = image is Uint8List ? image : null;
    }
    _foreground = record;
    final id = await _submit(
      api,
      record,
      model: request.workflow,
      mode: agent ? 'agent' : 'manual',
      strictMask: request.strictMask,
      version: request.version,
      conditions: request.conditions,
      inputs: resource == null
          ? request.inputs
          : {
              ...request.inputs,
              imageField!: {'resource': resource},
            },
      outputs: request.outputs,
      save: () => storage.write(_key, jsonEncode(record.toJson())),
      discard: clear,
      ensureCurrent: ensureCurrent,
      task: task,
    );
    if (id != null) return true;
    await clear();
    return false;
  }

  Future<String> submitAgent(
    LocalImageApi api, {
    required String target,
    required String model,
    required Map<String, dynamic> inputs,
    List<String>? outputs,
    LocalOperationVersion? version,
    LocalConditions conditions = const LocalConditions(),
    bool strictMask = false,
    Map<String, dynamic>? source,
    String? sessionId,
    required void Function() ensureCurrent,
    String? preparedId,
  }) async {
    if (pending) {
      throw const FormatException('Finish the pending local generation first.');
    }
    _agentSubmitting++;
    final record = _JobRecord(
      requestId: preparedId ?? LocalImageApi.newRequestId(),
    );
    final requestId = record.requestId!;
    try {
      return (await _submit(
        api,
        record,
        model: model,
        mode: 'agent',
        version: version,
        conditions: conditions,
        strictMask: strictMask,
        inputs: inputs,
        outputs: outputs,
        save: () {
          final accepted = record.acceptedId;
          return accepted == null
              ? _agentJobs.reserve(
                  target,
                  requestId,
                  source,
                  sessionId: sessionId,
                )
              : _agentJobs.accept(target, requestId, accepted);
        },
        discard: () => _agentJobs.forget(target, requestId),
        ensureCurrent: ensureCurrent,
      ))!;
    } on Exception catch (error, stackTrace) {
      if (record.acceptedId != null &&
          (error is PlatformException ||
              error is SecureStorageUnavailableException)) {
        // 网关已受理但本机未能保留回执，仍可按预写的别名查询。
        Error.throwWithStackTrace(
          UnconfirmedImageSubmission(requestId),
          stackTrace,
        );
      }
      rethrow;
    } on HiveError catch (_, stackTrace) {
      if (record.acceptedId == null) rethrow;
      Error.throwWithStackTrace(
        UnconfirmedImageSubmission(requestId),
        stackTrace,
      );
    } finally {
      _agentSubmitting--;
    }
  }

  static bool _hasTemporaryResource(Object? value) => switch (value) {
    {'resource': final String id} => id.startsWith('fifo_'),
    Uint8List() => false,
    final List items => items.any(_hasTemporaryResource),
    final Map fields => fields.values.any(_hasTemporaryResource),
    _ => false,
  };

  // 助手也可显式引用已交付的候选。提交前一次性解析，不能在受理不明时重发。
  Future<Object?> _resolveMedia(Object? value) async {
    switch (value) {
      case {'resource': final String id} when id.startsWith('fifo_'):
        return await _localImage(id) ?? value;
      case Uint8List():
        return value;
      case final List items:
        return [for (final item in items) await _resolveMedia(item)];
      case final Map fields:
        return <String, dynamic>{
          for (final key in fields.keys)
            key as String: await _resolveMedia(fields[key]),
        };
      default:
        return value;
    }
  }

  Future<String?> _submit(
    LocalImageApi api,
    _JobRecord record, {
    required String model,
    required String mode,
    required Map<String, dynamic> inputs,
    required List<String>? outputs,
    required Future<void> Function() save,
    Future<void> Function()? discard,
    required void Function() ensureCurrent,
    bool strictMask = false,
    LocalOperationVersion? version,
    LocalConditions conditions = const LocalConditions(),
    GenerationTask? task,
  }) async {
    final resolved = _hasTemporaryResource(inputs)
        ? await _resolveMedia(inputs) as Map<String, dynamic>
        : inputs;
    final data = conditions.toJson();
    final composition = _hasTemporaryResource(data)
        ? LocalConditions.fromJson(await _resolveMedia(data) as Map)
        : conditions;
    // 先落盘请求别名；传输中断只继续查询这个别名。
    await save();
    if (task?.cancellationRequested == true) return null;
    final String id;
    try {
      ensureCurrent();
      record.mayExist = true;
      task?.submitToComputer(record.requestId!);
      id = await api.submit(
        requestId: record.requestId!,
        version: version,
        conditions: composition,
        strictMask: strictMask,
        mode: mode,
        inputs: resolved,
        outputs: outputs,
      );
    } on UnconfirmedImageSubmission {
      task?.markUnconfirmed();
      rethrow;
    } on DioException {
      record.mayExist = false;
      await discard?.call();
      rethrow;
    } on FormatException {
      record.mayExist = false;
      await discard?.call();
      rethrow;
    }
    record.acceptedId = id;
    task?.confirmComputer(id: id);
    await save();
    return id;
  }

  Future<ComputerAgentJob> _requireAgent(String target, String id) async {
    final record = await _agentJobs.find(target, id);
    if (record == null) {
      throw const FormatException('未知助手任务');
    }
    return record;
  }

  Future<Map<String, dynamic>> agentStatus(
    LocalImageApi api, {
    required String target,
    required String id,
  }) async {
    final job = await _requireAgent(target, id);
    final Map<String, dynamic> result;
    try {
      result = await _fetchStatus(api, job.lookupId);
    } on DioException catch (error) {
      await _forgetMissingAgentJob(target, job, error);
      rethrow;
    }
    await _agentJobs.observe(target, job.requestId, result);
    return result;
  }

  Future<void> cancelAgent(
    LocalImageApi api, {
    required String target,
    required String id,
  }) async {
    final job = await _requireAgent(target, id);
    try {
      await api.cancel(job.lookupId);
    } on DioException catch (error) {
      await _forgetMissingAgentJob(target, job, error);
      rethrow;
    }
  }

  Future<void> _forgetMissingAgentJob(
    String target,
    ComputerAgentJob job,
    DioException error,
  ) async {
    final response = error.response;
    final missingAcceptedJob =
        job.confirmed &&
        response?.statusCode == 404 &&
        response?.data == '任务不存在或服务已重启';
    // 提交中的别名也返回 409；只有明确无任务的回执才可丢弃。
    final rejectedAlias =
        response?.statusCode == 409 && response?.data == '没有可恢复的电脑任务编号，请检查电脑队列';
    if (missingAcceptedJob || rejectedAlias) {
      await _agentJobs.forget(target, job.requestId);
    }
  }

  Future<void> cancel(LocalImageApi api, {required String expectedId}) async {
    if (id != expectedId) return;
    await api.cancel(expectedId);
  }

  static Future<Map<String, dynamic>> _fetchStatus(
    LocalImageApi api,
    String id,
  ) async {
    final status = await api.status(id);
    switch (status['status']) {
      case 'pending' || 'in_progress' || 'completed' || 'cancelled' || 'failed':
        return status;
      default:
        throw FormatException('未知电脑任务状态 ${status['status']}');
    }
  }

  String batchId(String target) {
    final record = _foreground!;
    record.checkTarget(target);
    // 已有任务的批次身份须与历史一致，重试继续覆盖同一组记录。
    return '$target/job/${record.requestId ?? record.acceptedId}';
  }

  LocalGenerationReceipt? receiptFor(Map<String, dynamic> result) {
    final hasIdentity =
        (result['model_id'] is String && result['operation'] is String) ||
        result.containsKey('workflow');
    final operation =
        result['operation'] ?? (result['canvas'] as Map?)?['operation'];
    if (!hasIdentity || operation == 'img2video') {
      return null;
    }
    final record = _foreground!;
    return LocalGenerationReceipt.fromJson({
      ...result,
      if (record.source != null) 'upscaleSource': record.source,
      if (record.origin case final origin?) 'studioOrigin': origin.toJson(),
    });
  }

  Stream<Map<String, dynamic>> track(
    LocalImageApi api, {
    required String target,
    required ({int count, double interval})? retry,
    required bool Function() canRetry,
    GenerationTask? task,
  }) async* {
    final record = _foreground!;
    record.checkTarget(target);
    final remote = record.lookupId!;
    if (task != null && !task.started) {
      if (record.requestId case final request?) task.submitToComputer(request);
      if (record.acceptedId case final id?) {
        task.confirmComputer(id: id);
      } else {
        task.markUnconfirmed();
      }
    }
    var retries = 0;
    while (identical(_foreground, record)) {
      final Map<String, dynamic> result;
      try {
        result = await _fetchStatus(api, remote);
      } on DioException catch (error) {
        // 重试只查询已登记的编号。权限拒绝、任务丢失交给用户处理。
        final transient = switch (error.type) {
          DioExceptionType.connectionTimeout ||
          DioExceptionType.receiveTimeout ||
          DioExceptionType.sendTimeout ||
          DioExceptionType.connectionError => true,
          DioExceptionType.badResponse => const {
            408,
            429,
            502,
            503,
            504,
          }.contains(error.response?.statusCode),
          _ => false,
        };
        if (retry == null ||
            !transient ||
            retries >= retry.count ||
            !canRetry()) {
          rethrow;
        }
        retries++;
        await Future<void>.delayed(
          Duration(milliseconds: (retry.interval * 1000).round()),
        );
        if (!canRetry()) rethrow;
        continue;
      }
      if (!identical(_foreground, record)) return;
      if (task != null && !task.started) task.confirmComputer();
      retries = 0;
      yield result;
      if (result['status'] != 'pending' && result['status'] != 'in_progress') {
        return;
      }
      await Future<void>.delayed(const Duration(seconds: 1));
    }
  }

  Future<void> clear() async {
    if (_foreground == null) return;
    await storage.delete(_key);
    _foreground = null;
    _comparison = null;
  }
}

final class _JobRecord {
  _JobRecord({
    this.requestId,
    this.acceptedId,
    this.target,
    this.owner,
    this.origin,
    this.source,
  });

  final String? requestId;
  String? acceptedId;
  final String? target;
  final String? owner;
  final LocalImageOrigin? origin;
  final Map<String, dynamic>? source;
  bool mayExist = false;

  String? get lookupId => mayExist ? acceptedId ?? requestId : null;

  factory _JobRecord.restore(String saved) => saved.startsWith('{')
      ? _JobRecord.fromJson(jsonDecode(saved) as Map<String, dynamic>)
      : _JobRecord.fromJson({'job': saved});

  factory _JobRecord.fromJson(Map<String, dynamic> saved) {
    final id = saved['job'] as String?;
    final alias = id?.startsWith('req-') == true;
    return _JobRecord(
      requestId: saved['request'] as String? ?? (alias ? id : null),
      acceptedId: alias ? null : id,
      target: saved['target'] as String?,
      owner: saved['queue'] as String?,
      origin: switch (saved['origin']) {
        final Map data => LocalImageOrigin.fromJson(data),
        _ => null,
      },
      source: saved['upscaleSource'] as Map<String, dynamic>?,
    )..mayExist = true;
  }

  Map<String, dynamic> toJson() => {
    'job': acceptedId ?? requestId,
    if (requestId != null) 'request': requestId,
    if (target != null) 'target': target,
    if (owner != null) 'queue': owner,
    if (origin != null) 'origin': origin!.toJson(),
    if (source != null) 'upscaleSource': source,
  };

  void checkTarget(String current) {
    if (target != null && target != current) {
      throw const FormatException('已更换电脑连接');
    }
  }
}
