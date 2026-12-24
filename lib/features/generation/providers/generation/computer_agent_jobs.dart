import 'dart:convert';

import 'package:synchronized/synchronized.dart';

import '../../../../infrastructure/storage/secure_storage_service.dart';

/// 当前配对的助手任务索引只保存请求别名；来源信息和受理编号按任务独立写入。
final class ComputerAgentJobs {
  ComputerAgentJobs(this._storage);

  static const _directoryKey = 'theworld.agentJobDirectory';
  final SecureStorageService _storage;
  final _lock = Lock();
  ({String target, Set<String> ids})? _directory;
  bool _loaded = false;

  String _jobKey(String id) => 'theworld.agentJob.$id';
  String _receiptKey(String target, String id) =>
      'theworld.agentJobReceipt.$target.$id';

  Future<void> _loadDirectory() async {
    if (_loaded) return;
    final raw = await _storage.read(_directoryKey);
    if (raw != null) {
      final saved = jsonDecode(raw) as Map<String, dynamic>;
      _directory = (
        target: saved['target'] as String,
        ids: Set<String>.from(saved['jobs'] as List),
      );
    }
    _loaded = true;
  }

  Future<void> _writeDirectory(String target, Set<String> ids) async {
    if (ids.isEmpty) {
      await _storage.delete(_directoryKey);
      _directory = null;
      return;
    }
    await _storage.write(
      _directoryKey,
      jsonEncode({'target': target, 'jobs': ids.toList()}),
    );
    _directory = (target: target, ids: ids);
  }

  Future<void> useTarget(String target) =>
      _lock.synchronized(() => _useTarget(target));

  Future<void> _useTarget(String target) async {
    await _loadDirectory();
    final previous = _directory;
    if (previous == null || previous.target == target) return;

    // 配对改变后网关编号不再属于当前连接；同一配对重连不清理。
    for (final id in previous.ids) {
      await _deleteJob(previous.target, id);
    }
    await _storage.delete(_directoryKey);
    _directory = null;
  }

  Future<void> reserve(
    String target,
    String requestId,
    Map<String, dynamic>? source,
  ) => _lock.synchronized(() async {
    await _useTarget(target);
    final ids = _directory?.ids ?? const <String>{};
    // 独立记录写成功后才发布别名；预写失败的记录不参与查询或取消。
    await _writeJob(ComputerAgentJob(requestId: requestId, source: source));
    try {
      await _writeDirectory(target, {...ids, requestId});
    } on Exception {
      await _storage.delete(_jobKey(requestId));
      rethrow;
    }
  });

  Future<void> accept(String target, String requestId, String id) =>
      _lock.synchronized(() async {
        final job = (await _readJob(requestId))!;
        // 真实编号的反查写入失败时，仍可按已登记的别名查收和清理。
        await _writeJob(
          ComputerAgentJob(
            requestId: requestId,
            acceptedId: id,
            confirmed: true,
            source: job.source,
          ),
        );
        await _storage.write(_receiptKey(target, id), requestId);
      });

  Future<ComputerAgentJob?> find(String target, String id) =>
      _lock.synchronized(() async {
        await _loadDirectory();
        final directory = _directory;
        if (directory == null || directory.target != target) return null;
        final requestId = directory.ids.contains(id)
            ? id
            : await _storage.read(_receiptKey(target, id));
        if (requestId == null || !directory.ids.contains(requestId)) {
          return null;
        }
        return _readJob(requestId);
      });

  Future<void> observe(
    String target,
    String requestId, {
    required bool keepSource,
  }) => _lock.synchronized(() async {
    if (_directory?.target != target) return;
    final job = await _readJob(requestId);
    if (job == null || (job.confirmed && (keepSource || job.source == null))) {
      return;
    }
    await _writeJob(
      ComputerAgentJob(
        requestId: requestId,
        acceptedId: job.acceptedId,
        confirmed: true,
        source: keepSource ? job.source : null,
      ),
    );
  });

  Future<void> forget(String target, String requestId) =>
      _lock.synchronized(() async {
        final directory = _directory;
        if (directory == null ||
            directory.target != target ||
            !directory.ids.contains(requestId)) {
          return;
        }
        await _deleteJob(target, requestId);
        await _writeDirectory(target, directory.ids.difference({requestId}));
      });

  Future<void> _deleteJob(String target, String requestId) async {
    final job = await _readJob(requestId);
    if (job?.acceptedId case final id?) {
      await _storage.delete(_receiptKey(target, id));
    }
    await _storage.delete(_jobKey(requestId));
  }

  Future<ComputerAgentJob?> _readJob(String requestId) async {
    final value = await _storage.read(_jobKey(requestId));
    if (value == null) return null;
    final record = jsonDecode(value) as Map<String, dynamic>;
    return ComputerAgentJob(
      requestId: requestId,
      acceptedId: record['job'] as String?,
      confirmed: record['confirmed'] == true,
      source: record['source'] as Map<String, dynamic>?,
    );
  }

  Future<void> _writeJob(ComputerAgentJob job) => _storage.write(
    _jobKey(job.requestId),
    jsonEncode({
      if (job.acceptedId != null) 'job': job.acceptedId,
      if (job.confirmed) 'confirmed': true,
      if (job.source != null) 'source': job.source,
    }),
  );
}

final class ComputerAgentJob {
  const ComputerAgentJob({
    required this.requestId,
    this.acceptedId,
    this.confirmed = false,
    this.source,
  });

  final String requestId;
  final String? acceptedId;
  final bool confirmed;
  final Map<String, dynamic>? source;

  String get lookupId => acceptedId ?? requestId;
}
