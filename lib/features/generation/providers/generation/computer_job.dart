import 'dart:convert';
import 'dart:typed_data';

import '../../../../core/storage/secure_storage_service.dart';
import '../../data/datasources/remote/local_image_api.dart';
import 'local_workflow_draft.dart';

/// 关联和网关编号分别写入。缺少编号时只能放弃，不能重发可能已受理的请求。
final class ComputerJob {
  ComputerJob(this.storage);
  final SecureStorageService storage;
  static const _key = 'theworld.pendingJob';
  String? id;
  String? owner;
  String? target;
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
      target = record['target'] as String?;
      if (record['origin'] case final Map data) {
        origin = LocalImageOrigin.fromJson(data);
      }
    } else {
      id = saved;
    }
  }

  Future<void> _save() => storage.write(
    _key,
    jsonEncode({
      'job': id,
      if (sourceInfo != null) 'upscaleSource': sourceInfo,
      'queue': owner,
      if (target != null) 'target': target,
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
    required String connectionTarget,
    bool agent = false,
  }) async {
    owner = association;
    target = connectionTarget;
    origin = parent;
    sourceInfo = source;
    comparison = null;
    if (owner != null) await _save();
    if (canvas?.operation == 'inpaint' ||
        canvas?.operation == 'img2img' ||
        canvas?.operation == 'upscale') {
      comparison = request.inputs[canvas!.bindings['image']] as Uint8List?;
    }
    id = await api.submit(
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
      version: request.version,
      conditions: request.conditions,
    );
  }

  Future<void> persistAccepted() => _save();

  Stream<Map<String, dynamic>> track(LocalImageApi api) async* {
    final remote = id!;
    while (id == remote) {
      final result = await api.status(remote);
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
    target = null;
    origin = null;
    sourceInfo = null;
    comparison = null;
  }
}
