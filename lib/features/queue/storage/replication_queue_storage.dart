import 'dart:convert';

import 'package:hive_ce_flutter/hive_ce_flutter.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/constants/storage_keys.dart';
import '../../../core/utils/app_logger.dart';
import '../data/models/queue/replication_task.dart';

import '../../../infrastructure/storage/base_hive_storage.dart';
import 'replication_queue_startup_gate.dart';

part 'replication_queue_storage.g.dart';

/// 复刻队列存储服务
///
/// 使用独立的 Hive Box 存储队列数据，以 JSON 字符串形式保存
/// 注意: Box 在 main.dart 中已预先打开，此处直接同步获取
class ReplicationQueueStorage extends BaseHiveStorage<void> {
  ReplicationQueueStorage()
    : super(boxName: StorageKeys.replicationQueueBox, useLazyLoading: false);

  Box<String> get _queueBox =>
      Hive.box<String>(StorageKeys.replicationQueueBox);

  bool _lastLoadUnreadable = false;

  /// 上一次 [load] 读到了非空索引却解析失败。
  bool get lastLoadUnreadable => _lastLoadUnreadable;

  /// 保存队列到本地存储
  Future<void> save(List<ReplicationTask> tasks) async {
    _requireReadableIndex();
    final taskList = ReplicationTaskList(tasks: tasks);
    final jsonString = jsonEncode(taskList.toJson());
    await _queueBox.put(StorageKeys.replicationQueueData, jsonString);
  }

  /// 从本地存储加载队列（同步加载）
  List<ReplicationTask> load() {
    ReplicationQueueStartupGate.checkReadable('ReplicationQueueStorage.load');
    _lastLoadUnreadable = false;
    final jsonString = _queueBox.get(StorageKeys.replicationQueueData);
    if (jsonString == null) return [];
    try {
      final json = jsonDecode(jsonString) as Map<String, dynamic>;
      if (json['tasks'] is! List) throw const FormatException('Missing tasks');
      final taskList = ReplicationTaskList.fromJson(json);
      return taskList.tasks;
    } catch (error, stackTrace) {
      _lastLoadUnreadable = true;
      AppLogger.e(
        'Failed to restore replication queue',
        '${error.runtimeType}',
        stackTrace,
      );
      return [];
    }
  }

  /// 清空存储
  @override
  Future<void> clear() async {
    _requireReadableIndex();
    await _queueBox.delete(StorageKeys.replicationQueueData);
  }

  void _requireReadableIndex() {
    if (_lastLoadUnreadable) {
      throw const FormatException('队列索引不可读');
    }
  }
}

/// 复刻队列存储服务 Provider
@riverpod
ReplicationQueueStorage replicationQueueStorage(Ref ref) {
  return ReplicationQueueStorage();
}
