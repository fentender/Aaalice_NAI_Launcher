import 'dart:convert';

import 'package:hive_ce_flutter/hive_ce_flutter.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/constants/storage_keys.dart';
import '../data/models/queue/replication_task.dart';

import '../data/models/queue/failure_handling_strategy.dart';
import '../../../infrastructure/storage/base_hive_storage.dart';
import 'replication_queue_startup_gate.dart';

part 'queue_state_storage.g.dart';

/// 队列执行状态数据
class QueueExecutionStateData {
  final int completedCount;
  final int failedCount;
  final int skippedCount;
  final bool autoExecuteEnabled;
  final double taskIntervalSeconds;
  final FailureHandlingStrategy failureStrategy;
  final bool isPaused;
  final String? currentTaskId;
  final List<String> failedTaskIds;

  const QueueExecutionStateData({
    this.completedCount = 0,
    this.failedCount = 0,
    this.skippedCount = 0,
    this.autoExecuteEnabled = false,
    this.taskIntervalSeconds = 0.0,
    this.failureStrategy = FailureHandlingStrategy.skip,
    this.isPaused = false,
    this.currentTaskId,
    this.failedTaskIds = const [],
  });

  Map<String, dynamic> toJson() => {
    'completedCount': completedCount,
    'failedCount': failedCount,
    'skippedCount': skippedCount,
    'autoExecuteEnabled': autoExecuteEnabled,
    'taskIntervalSeconds': taskIntervalSeconds,
    'failureStrategy': switch (failureStrategy) {
      FailureHandlingStrategy.skip => 1,
      FailureHandlingStrategy.pauseAndWait => 2,
    },
    'isPaused': isPaused,
    'currentTaskId': currentTaskId,
    'failedTaskIds': failedTaskIds,
  };

  factory QueueExecutionStateData.fromJson(Map<String, dynamic> json) {
    return QueueExecutionStateData(
      completedCount: json['completedCount'] as int? ?? 0,
      failedCount: json['failedCount'] as int? ?? 0,
      skippedCount: json['skippedCount'] as int? ?? 0,
      autoExecuteEnabled: json['autoExecuteEnabled'] as bool? ?? false,
      taskIntervalSeconds:
          (json['taskIntervalSeconds'] as num?)?.toDouble() ?? 0.0,
      // 沿用存储中的编号；曾保存为 0 的自动重试按原有实际行为跳过。
      failureStrategy: json['failureStrategy'] == 2
          ? FailureHandlingStrategy.pauseAndWait
          : FailureHandlingStrategy.skip,
      isPaused: json['isPaused'] as bool? ?? false,
      currentTaskId: json['currentTaskId'] as String?,
      failedTaskIds: List<String>.from(
        json['failedTaskIds'] as List? ?? const [],
      ),
    );
  }

  QueueExecutionStateData copyWith({
    int? completedCount,
    int? failedCount,
    int? skippedCount,
    bool? autoExecuteEnabled,
    double? taskIntervalSeconds,
    FailureHandlingStrategy? failureStrategy,
    bool? isPaused,
    String? currentTaskId,
    List<String>? failedTaskIds,
  }) {
    return QueueExecutionStateData(
      completedCount: completedCount ?? this.completedCount,
      failedCount: failedCount ?? this.failedCount,
      skippedCount: skippedCount ?? this.skippedCount,
      autoExecuteEnabled: autoExecuteEnabled ?? this.autoExecuteEnabled,
      taskIntervalSeconds: taskIntervalSeconds ?? this.taskIntervalSeconds,
      failureStrategy: failureStrategy ?? this.failureStrategy,
      isPaused: isPaused ?? this.isPaused,
      currentTaskId: currentTaskId ?? this.currentTaskId,
      failedTaskIds: failedTaskIds ?? this.failedTaskIds,
    );
  }
}

/// 队列执行状态存储服务
/// 注意: Box 在 main.dart 中已预先打开，此处直接同步获取
class QueueStateStorage extends BaseHiveStorage<void> {
  QueueStateStorage()
    : super(boxName: StorageKeys.queueExecutionStateBox, useLazyLoading: false);

  Box<String> get _queueStateBox =>
      Hive.box<String>(StorageKeys.queueExecutionStateBox);

  bool _lastExecutionStateLoadUnreadable = false;
  bool get lastExecutionStateLoadUnreadable =>
      _lastExecutionStateLoadUnreadable;

  /// 保存执行状态
  Future<void> saveExecutionState(QueueExecutionStateData state) async {
    if (_lastExecutionStateLoadUnreadable) {
      throw const FormatException('队列执行状态不可读');
    }
    final jsonString = jsonEncode(state.toJson());
    await _queueStateBox.put(StorageKeys.queueExecutionStateData, jsonString);
  }

  /// 加载执行状态（同步加载）
  QueueExecutionStateData loadExecutionState() {
    ReplicationQueueStartupGate.checkReadable(
      'QueueStateStorage.loadExecutionState',
    );
    _lastExecutionStateLoadUnreadable = false;
    try {
      final jsonString = _queueStateBox.get(
        StorageKeys.queueExecutionStateData,
      );
      if (jsonString == null) return const QueueExecutionStateData();
      final json = jsonDecode(jsonString) as Map<String, dynamic>;
      return QueueExecutionStateData.fromJson(json);
    } catch (e) {
      _lastExecutionStateLoadUnreadable = true;
      return const QueueExecutionStateData();
    }
  }

  /// 保存失败任务列表
  Future<void> saveFailedTasks(List<ReplicationTask> tasks) async {
    if (_lastFailedTasksLoadUnreadable) {
      throw const FormatException('队列失败池不可读');
    }
    final taskList = ReplicationTaskList(tasks: tasks);
    final jsonString = jsonEncode(taskList.toJson());
    await _queueStateBox.put(StorageKeys.queueFailedTasksData, jsonString);
  }

  bool _lastFailedTasksLoadUnreadable = false;

  /// 上一次 [loadFailedTasks] 读到了非空失败池却解析失败。
  bool get lastFailedTasksLoadUnreadable => _lastFailedTasksLoadUnreadable;

  /// 加载失败任务列表（同步加载）
  List<ReplicationTask> loadFailedTasks() {
    ReplicationQueueStartupGate.checkReadable(
      'QueueStateStorage.loadFailedTasks',
    );
    _lastFailedTasksLoadUnreadable = false;
    final jsonString = _queueStateBox.get(StorageKeys.queueFailedTasksData);
    if (jsonString == null) return [];
    try {
      final json = jsonDecode(jsonString) as Map<String, dynamic>;
      if (json['tasks'] is! List) throw const FormatException('Missing tasks');
      final taskList = ReplicationTaskList.fromJson(json);
      return taskList.tasks;
    } catch (e) {
      _lastFailedTasksLoadUnreadable = true;
      return [];
    }
  }
}

/// 队列状态存储服务 Provider
@riverpod
QueueStateStorage queueStateStorage(Ref ref) {
  return QueueStateStorage();
}
