import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../../../core/storage/secure_storage_service.dart';
import '../../data/datasources/remote/local_image_api.dart';
import 'local_workflow_draft.dart';

/// 提交前持久化请求别名，收到回执后换成网关编号。两者均可用于收取和取消。
final class ComputerJob {
  ComputerJob(this.storage);
  final SecureStorageService storage;
  static const _key = 'theworld.pendingJob';
  String? id;
  String? owner;
  Uint8List? comparison;
  LocalImageOrigin? origin;
  Map<String, dynamic>? sourceInfo;
  bool get pending => id != null || owner != null;

  Future<void> restore() async {
    final saved = await storage.read(_key);
    if (saved != null && saved.startsWith('{')) {
      final record = jsonDecode(saved) as Map<String, dynamic>;
      sourceInfo = record['upscaleSource'] as Map<String, dynamic>?;
      id = record['job'] as String?;
      owner = record['queue'] as String?;
      if (record['origin'] case final Map data) {
        origin = LocalImageOrigin.fromJson(data);
      }
    } else {
      id = saved;
    }
  }

  Future<void> _save(String lookupId) => storage.write(
    _key,
    jsonEncode({
      'job': lookupId,
      if (sourceInfo != null) 'upscaleSource': sourceInfo,
      'queue': owner,
      if (origin != null) 'origin': origin!.toJson(),
    }),
  );

  Future<void> submit(
    LocalImageApi api,
    LocalWorkflowRequest request,
    LocalCanvasOperation? canvas,
    String? association,
    LocalImageOrigin? parent,
    Map<String, dynamic>? source,
    String? resource, {
    bool agent = false,
  }) async {
    owner = association;
    origin = parent;
    sourceInfo = source;
    comparison = null;
    if (canvas?.operation == 'inpaint' ||
        canvas?.operation == 'img2img' ||
        canvas?.operation == 'upscale') {
      comparison = request.inputs[canvas!.bindings['image']] as Uint8List?;
    }
    final requestId = LocalImageApi.newRequestId();
    await _save(requestId);
    try {
      id = await api.submit(
        requestId: requestId,
        model: request.workflow,
        strictMask: request.strictMask,
        mode: agent ? 'agent' : 'manual',
        inputs: resource == null
            ? request.inputs
            : {
                ...request.inputs,
                canvas!.bindings['image']!: {'resource': resource},
              },
        outputs: request.outputs,
      );
    } on UnconfirmedImageSubmission catch (pending) {
      id = pending.requestId;
      rethrow;
    }
  }

  Future<void> persistAccepted() => _save(id!);

  Stream<Map<String, dynamic>> track(
    LocalImageApi api, {
    required ({int count, double interval})? retry,
    required bool Function() canRetry,
  }) async* {
    final remote = id!;
    var retries = 0;
    while (id == remote) {
      final Map<String, dynamic> result;
      try {
        result = await api.status(remote);
      } on DioException catch (error) {
        // 只重复查询原编号。权限拒绝、任务已丢失等需要用户处理。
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
      retries = 0;
      yield result;
      if (result['status'] != 'pending' && result['status'] != 'in_progress') {
        return;
      }
      await Future<void>.delayed(const Duration(seconds: 1));
    }
  }

  Future<void> clear() async {
    await storage.delete(_key);
    id = null;
    owner = null;
    origin = null;
    sourceInfo = null;
    comparison = null;
  }
}
