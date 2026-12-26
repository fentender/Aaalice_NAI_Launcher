import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_ce/hive.dart' show HiveError;
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../infrastructure/gateway/local_composition.dart';
import '../../../infrastructure/platform/platform_capabilities.dart';
import '../storage/queue_state_storage.dart';
import '../storage/replication_queue_blob_store.dart';
import '../storage/replication_queue_blob_store_provider.dart';
import '../../../core/utils/app_logger.dart';
import '../data/models/queue/replication_task.dart';
import '../data/models/queue/replication_task_status.dart';
import '../data/models/queue/failure_handling_strategy.dart';
import '../../generation/providers/generation/local_generation_controller.dart';
import 'queue_retry_settings_provider.dart';
import '../data/computer_queue_snapshot.dart';
import '../../generation/providers/image_generation_provider.dart';
import '../../../desktop/presentation/providers/krita/krita_bridge_notifier.dart';
import '../../settings/providers/notification_settings_provider.dart';
import 'replication_queue_provider.dart';
import '../../../core/services/notification_service.dart';

part 'queue_execution_provider.g.dart';

/// 队列执行状态
enum QueueExecutionStatus {
  /// 空闲，等待用户触发
  idle,

  /// 已填充提示词，等待用户点击生成
  ready,

  /// 正在执行
  running,

  /// 已暂停
  paused,

  /// 已完成
  completed,
}

enum QueueStartResult {
  started,
  queueChanged,
  empty,
  busy,
  missingWorkflow,
  offline,
  wrongComputer,
  notIdle,
  notPaused,
  recoveryPending,
}

/// 队列被引擎自己停下的原因，只在本次运行期间提示，不持久化。
enum QueueStopNotice { storageWriteFailed }

/// 队列执行状态
class QueueExecutionState {
  final QueueExecutionStatus status;
  final int completedCount;
  final int failedCount;
  final int skippedCount;
  final String? currentTaskId;
  final int retryCount;
  final List<String> failedTaskIds;
  final bool autoExecuteEnabled;
  final double taskIntervalSeconds;
  final FailureHandlingStrategy failureStrategy;
  final int totalTasksInSession;
  final DateTime? sessionStartTime;
  final QueueStopNotice? stopNotice;
  final bool pausedForFailure;

  const QueueExecutionState({
    this.status = QueueExecutionStatus.idle,
    this.completedCount = 0,
    this.failedCount = 0,
    this.skippedCount = 0,
    this.currentTaskId,
    this.retryCount = 0,
    this.failedTaskIds = const [],
    this.autoExecuteEnabled = false,
    this.taskIntervalSeconds = 0.0,
    this.failureStrategy = FailureHandlingStrategy.skip,
    this.totalTasksInSession = 0,
    this.sessionStartTime,
    this.stopNotice,
    this.pausedForFailure = false,
  });

  QueueExecutionState copyWith({
    QueueExecutionStatus? status,
    int? completedCount,
    int? failedCount,
    int? skippedCount,
    String? currentTaskId,
    bool clearCurrentTaskId = false,
    int? retryCount,
    List<String>? failedTaskIds,
    bool? autoExecuteEnabled,
    double? taskIntervalSeconds,
    FailureHandlingStrategy? failureStrategy,
    int? totalTasksInSession,
    DateTime? sessionStartTime,
    QueueStopNotice? stopNotice,
    bool clearStopNotice = false,
    bool? pausedForFailure,
  }) {
    return QueueExecutionState(
      status: status ?? this.status,
      completedCount: completedCount ?? this.completedCount,
      failedCount: failedCount ?? this.failedCount,
      skippedCount: skippedCount ?? this.skippedCount,
      currentTaskId: clearCurrentTaskId
          ? null
          : (currentTaskId ?? this.currentTaskId),
      retryCount: retryCount ?? this.retryCount,
      failedTaskIds: failedTaskIds ?? this.failedTaskIds,
      autoExecuteEnabled: autoExecuteEnabled ?? this.autoExecuteEnabled,
      taskIntervalSeconds: taskIntervalSeconds ?? this.taskIntervalSeconds,
      failureStrategy: failureStrategy ?? this.failureStrategy,
      totalTasksInSession: totalTasksInSession ?? this.totalTasksInSession,
      sessionStartTime: sessionStartTime ?? this.sessionStartTime,
      stopNotice: clearStopNotice ? null : (stopNotice ?? this.stopNotice),
      pausedForFailure:
          pausedForFailure ??
          ((status == null || status == QueueExecutionStatus.paused) &&
              this.pausedForFailure),
    );
  }

  bool get isRunning => status == QueueExecutionStatus.running;
  bool get isReady => status == QueueExecutionStatus.ready;
  bool get isPaused => status == QueueExecutionStatus.paused;
  bool get isIdle => status == QueueExecutionStatus.idle;
  bool get isCompleted => status == QueueExecutionStatus.completed;

  /// 获取进度百分比 (0.0 - 1.0)
  double get progress {
    if (totalTasksInSession <= 0) return 0.0;
    return (completedCount + failedCount + skippedCount) / totalTasksInSession;
  }

  /// 是否有失败任务
  bool get hasFailedTasks => failedTaskIds.isNotEmpty;
}

/// 队列设置
class QueueSettings {
  final bool autoExecuteEnabled;
  final double taskIntervalSeconds;
  final FailureHandlingStrategy failureStrategy;

  const QueueSettings({
    this.autoExecuteEnabled = false,
    this.taskIntervalSeconds = 0.0,
    this.failureStrategy = FailureHandlingStrategy.skip,
  });

  Duration get taskInterval =>
      Duration(milliseconds: (taskIntervalSeconds * 1000).toInt());

  QueueSettings copyWith({
    bool? autoExecuteEnabled,
    double? taskIntervalSeconds,
    FailureHandlingStrategy? failureStrategy,
  }) {
    return QueueSettings(
      autoExecuteEnabled: autoExecuteEnabled ?? this.autoExecuteEnabled,
      taskIntervalSeconds: taskIntervalSeconds ?? this.taskIntervalSeconds,
      failureStrategy: failureStrategy ?? this.failureStrategy,
    );
  }
}

/// 队列执行引擎 Provider
///
/// 管理复刻队列的自动执行，包括：
/// - 填充提示词到主界面
/// - 按本次生成的执行结果结算
/// - 自动处理下一项
/// - 失败任务的手动重试
/// - 暂停/恢复功能
/// - 失败处理策略
@Riverpod(keepAlive: true)
class QueueExecutionNotifier extends _$QueueExecutionNotifier {
  late final QueueStateStorage _stateStorage;
  bool _generationTriggerPending = false;
  ProviderSubscription<bool>? _kritaBridgeIdleWatch;
  bool _isDisposed = false;
  Future<void> _pendingStateWrite = Future.value();
  int _executionRevision = 0;
  // 仅限本次获批的任务实例。后加的任务和同 ID 编辑后的副本不属于本批。
  Set<ReplicationTask>? _approvedBatch;

  @override
  QueueExecutionState build() {
    _stateStorage = ref.read(queueStateStorageProvider);
    ref.onDispose(() => _isDisposed = true);
    ref.listen(localGenerationProvider, (_, computer) {
      if (state.isReady && !computer.busy && !computer.hasJob) {
        _triggerAutoGenerate();
      }
    });
    // 当前任务的锁放在队列里，界面、智能体与 MCP 的删改入口都经过同一处判断
    listenSelf((previous, next) {
      if (previous?.currentTaskId == next.currentTaskId) return;
      ref
          .read(replicationQueueNotifierProvider.notifier)
          .setExecutionLock(next.currentTaskId);
    });

    // 同步加载持久化状态（Hive Box 已在 main.dart 中预先打开）
    return _loadFromStorageSync();
  }

  /// 同步加载状态
  QueueExecutionState _loadFromStorageSync() {
    final data = _stateStorage.loadExecutionState();
    final queueState = ref.read(replicationQueueNotifierProvider);
    final restoredTaskId = queueState.executionLockedTaskId;
    final shouldRecoverPaused =
        queueState.tasks.isNotEmpty &&
        (data.isPaused || restoredTaskId != null);
    return QueueExecutionState(
      status: shouldRecoverPaused
          ? QueueExecutionStatus.paused
          : QueueExecutionStatus.idle,
      completedCount: data.completedCount,
      failedCount: data.failedCount,
      skippedCount: data.skippedCount,
      currentTaskId: restoredTaskId,
      failedTaskIds: data.failedTaskIds,
      autoExecuteEnabled: data.autoExecuteEnabled,
      taskIntervalSeconds: data.taskIntervalSeconds,
      failureStrategy: data.failureStrategy,
      pausedForFailure:
          shouldRecoverPaused &&
          queueState.tasks.any(
            (task) =>
                task.id == restoredTaskId &&
                task.status == ReplicationTaskStatus.failed,
          ),
      totalTasksInSession:
          data.completedCount +
          data.failedCount +
          data.skippedCount +
          queueState.count,
    );
  }

  /// 序列化执行状态写入，确保停止或清空后的状态不会被旧任务覆盖。
  Future<void> _saveToStorage() {
    final snapshot = QueueExecutionStateData(
      completedCount: state.completedCount,
      failedCount: state.failedCount,
      skippedCount: state.skippedCount,
      autoExecuteEnabled: state.autoExecuteEnabled,
      taskIntervalSeconds: state.taskIntervalSeconds,
      failureStrategy: state.failureStrategy,
      isPaused: state.isPaused,
      currentTaskId: state.currentTaskId,
      failedTaskIds: List<String>.unmodifiable(state.failedTaskIds),
    );
    final operation = _pendingStateWrite.then(
      (_) => _stateStorage.saveExecutionState(snapshot),
    );
    _pendingStateWrite = operation.catchError((_) {});
    return operation;
  }

  /// 设置自动执行模式
  Future<void> setAutoExecute(bool enabled) async {
    state = state.copyWith(autoExecuteEnabled: enabled);
    await _saveToStorage();
  }

  /// 设置任务间隔
  Future<void> setTaskInterval(double seconds) async {
    state = state.copyWith(taskIntervalSeconds: seconds.clamp(0.0, 10.0));
    await _saveToStorage();
  }

  /// 设置失败处理策略
  Future<void> setFailureStrategy(FailureHandlingStrategy strategy) async {
    state = state.copyWith(failureStrategy: strategy);
    await _saveToStorage();
  }

  /// 暂停执行
  ///
  /// 已经提交给电脑的当前任务会继续运行；结算后暂停推进。
  Future<void> pause() async {
    if (state.status != QueueExecutionStatus.running &&
        state.status != QueueExecutionStatus.ready) {
      return;
    }
    state = state.copyWith(status: QueueExecutionStatus.paused);
    await _saveToStorage();
  }

  /// 恢复队列。已受理的任务沿用原编号。
  Future<QueueStartResult> resume({bool Function()? stillConfirmed}) async {
    if (_queueStorageUnreadable) return QueueStartResult.recoveryPending;
    if (!state.isPaused) return QueueStartResult.notPaused;
    final computer = ref.read(localGenerationProvider);
    final queued =
        _currentQueueTask() ??
        ref.read(replicationQueueNotifierProvider).tasks.firstOrNull;
    if (queuedComputerSnapshot(queued?.generationSnapshot) != null &&
        !computer.connected &&
        !computer.busy &&
        !computer.hasJob) {
      await computer.restore();
      if (_isDisposed || !state.isPaused) return QueueStartResult.notPaused;
    }
    if (stillConfirmed?.call() == false) return QueueStartResult.queueChanged;
    final tasks = ref.read(replicationQueueNotifierProvider).tasks;
    final ownedTask = tasks
        .where((task) => task.id == computer.queueTask)
        .firstOrNull;
    final firstTask = ownedTask ?? _currentQueueTask() ?? tasks.firstOrNull;
    if (firstTask == null) {
      state = state.copyWith(
        status: QueueExecutionStatus.idle,
        clearCurrentTaskId: true,
      );
      await _saveToStorage();
      return QueueStartResult.empty;
    }
    final snapshot = queuedComputerSnapshot(firstTask.generationSnapshot);
    if (snapshot == null) return QueueStartResult.missingWorkflow;

    final ownsComputerJob = computer.queueTask == firstTask.id;
    if (!ownsComputerJob) {
      final blocked = _checkComputer(snapshot, computer);
      if (blocked != null) return blocked;
    }

    // 显式恢复确认的是当前队列，不延用先前的一批授权。
    _approvedBatch = null;
    if (ownsComputerJob) {
      state = state.copyWith(
        status: QueueExecutionStatus.running,
        currentTaskId: firstTask.id,
      );
      if (!computer.busy) {
        await resumeComputer();
        if (state.isPaused) return QueueStartResult.recoveryPending;
      }
    } else if (state.currentTaskId != firstTask.id) {
      _processNextTask();
    } else {
      state = state.copyWith(status: QueueExecutionStatus.ready);
      _fillPrompt(firstTask);
    }
    await _saveToStorage();
    if (state.isReady) _triggerAutoGenerate();
    return QueueStartResult.started;
  }

  /// 从任意页面启动队列。
  Future<QueueStartResult> startQueue({
    bool Function()? stillConfirmed,
    bool currentBatchOnly = false,
  }) async {
    if (_queueStorageUnreadable) return QueueStartResult.recoveryPending;
    if (state.isPaused) return QueueStartResult.notIdle;
    if (state.isRunning) return QueueStartResult.busy;
    final queued = ref.read(replicationQueueNotifierProvider).tasks.firstOrNull;
    if (queued == null) return QueueStartResult.empty;
    if (queuedComputerSnapshot(queued.generationSnapshot) == null) {
      return QueueStartResult.missingWorkflow;
    }
    final computer = ref.read(localGenerationProvider);
    if (!computer.connected && !computer.busy) {
      await computer.restore();
      if (_isDisposed || state.isRunning) return QueueStartResult.busy;
      if (state.isPaused) return QueueStartResult.notIdle;
    }
    if (stillConfirmed?.call() == false) return QueueStartResult.queueChanged;

    final firstTask = ref
        .read(replicationQueueNotifierProvider)
        .tasks
        .firstOrNull;
    if (firstTask == null) return QueueStartResult.empty;
    final snapshot = queuedComputerSnapshot(firstTask.generationSnapshot);
    if (snapshot == null) return QueueStartResult.missingWorkflow;
    final blocked = _checkComputer(snapshot, computer);
    if (blocked != null) return blocked;

    _approvedBatch = currentBatchOnly
        ? (Set<ReplicationTask>.identity()
            ..addAll(ref.read(replicationQueueNotifierProvider).tasks))
        : null;
    prepareNextTask();
    _triggerAutoGenerate();
    return QueueStartResult.started;
  }

  QueueStartResult? _checkComputer(
    Map snapshot,
    LocalGenerationController computer,
  ) {
    if (_isKritaBridgeGenerating || computer.busy || computer.hasJob) {
      return QueueStartResult.busy;
    }
    if (!computer.connected) return QueueStartResult.offline;
    if (snapshot['target'] != computer.target) {
      return QueueStartResult.wrongComputer;
    }
    return null;
  }

  /// 准备执行队列（填充第一项提示词）
  ///
  /// 当用户进入主界面且队列非空时调用
  void prepareNextTask() {
    if (_queueStorageUnreadable ||
        state.status == QueueExecutionStatus.running ||
        state.status == QueueExecutionStatus.paused) {
      return;
    }

    final queueState = ref.read(replicationQueueNotifierProvider);
    if (queueState.isEmpty) {
      state = state.copyWith(status: QueueExecutionStatus.idle);
      return;
    }

    final nextTask = queueState.tasks.first;

    // 记录会话开始，先更新状态为 ready。完成后的新一轮队列必须重置
    // 统计，否则进度会继续沿用上一轮结果。
    final isNewSession = state.isIdle || state.isCompleted;
    state = state.copyWith(
      status: QueueExecutionStatus.ready,
      currentTaskId: nextTask.id,
      retryCount: 0,
      completedCount: isNewSession ? 0 : state.completedCount,
      failedCount: isNewSession ? 0 : state.failedCount,
      skippedCount: isNewSession ? 0 : state.skippedCount,
      failedTaskIds: isNewSession ? const [] : state.failedTaskIds,
      totalTasksInSession: isNewSession
          ? queueState.count
          : state.totalTasksInSession,
      sessionStartTime: isNewSession ? DateTime.now() : state.sessionStartTime,
      clearStopNotice: true,
    );

    // 填充提示词（此时状态已是 ready，prompt_input 不会同步）
    _fillPrompt(nextTask);

    // 注意：这里不更新任务状态，任务保持 pending 状态
    // 提交前才将任务持久化为 running。
  }

  /// 填充提示词到主界面
  void _fillPrompt(ReplicationTask task) {
    // 连续创作使用获批快照，不把旧提示词反复写回用户正在调整的画板。
    if (_approvedBatch != null) return;
    // 队列任务只回填用户基础提示词；固定词、质量词和 UC 预设仍由生成链路统一组装。
    final paramsNotifier = ref.read(generationParamsNotifierProvider.notifier);
    paramsNotifier.updatePrompt(task.prompt);
    if (task.applyNegativePrompt) {
      paramsNotifier.updateNegativePrompt(task.negativePrompt);
    }
  }

  /// 触发队列当前任务生成。
  ///
  /// 执行入口必须由队列引擎持有，不能依赖生成页 Widget 是否挂载。
  void _triggerAutoGenerate() {
    if (_generationTriggerPending || _queueStorageUnreadable) return;
    _generationTriggerPending = true;
    _runSettlement(_generateReadyTask);
  }

  Future<void> _generateReadyTask() async {
    final task = _currentQueueTask();
    try {
      if (task == null || !state.isReady) return;
      final snapshot = queuedComputerSnapshot(task.generationSnapshot);
      if (snapshot == null) {
        await pause();
        return;
      }
      await _submitComputerTask(task, snapshot);
    } finally {
      _generationTriggerPending = false;
      if (!_isDisposed &&
          state.isReady &&
          !identical(_currentQueueTask(), task)) {
        _triggerAutoGenerate();
      }
    }
  }

  Future<void> _submitComputerTask(ReplicationTask task, Map snapshot) async {
    final revision = _executionRevision;
    final computer = ref.read(localGenerationProvider);
    if (computer.busy) return;
    if (computer.queueTask == task.id) {
      if (!await _startExecution(task.id)) return;
      await resumeComputer();
      return;
    }
    if (computer.hasJob || !_canGenerateReadyTask()) return;
    final blobs = ref.read(replicationQueueBlobStoreProvider);
    await computer.restore();
    if (_isDisposed ||
        !identical(_currentQueueTask(), task) ||
        !_canGenerateReadyTask()) {
      return;
    }
    if (computer.queueTask == task.id) {
      if (!await _startExecution(task.id)) return;
      await resumeComputer();
      return;
    }
    if (computer.hasJob) return;
    if (!computer.connected || snapshot['target'] != computer.target) {
      await _handleFailedTask(
        revision: revision,
        errorMessage: '队列任务需要连接入队时使用的电脑',
      );
      return;
    }
    try {
      final rawVersion = snapshot['version'] as Map?;
      final LocalOperationVersion? version = rawVersion == null
          ? null
          : (
              model: rawVersion['model'] as String,
              operation: rawVersion['operation'] as String,
              revision: rawVersion['revision'] as String,
            );
      final workflow = computer.captureQueuedWorkflow(
        snapshot['target'] as String,
        snapshot['workflow'] as String? ?? '',
        revision: snapshot['definitionRevision'] as String?,
        version: version,
      );
      final request = await decodeComputerQueueSnapshot(
        task.generationSnapshot!,
        blobs,
      );
      if (_isDisposed ||
          !identical(_currentQueueTask(), task) ||
          !_canGenerateReadyTask() ||
          computer.busy ||
          computer.hasJob) {
        return;
      }
      final prepared = computer.prepareGeneration(
        request,
        workflow: workflow,
        source: GenerationSource.queue,
      );
      if (!await _startExecution(task.id)) return;
      if (computer.busy || computer.hasJob) {
        await pause();
        return;
      }
      final outcome = await computer.submitPrepared(
        prepared,
        owner: task.id,
        settle: _settleComputerTask,
        statusRetry: ref.read(queueStatusRetrySettingsProvider),
        stillCurrent: () =>
            !_isDisposed &&
            _executionRevision == revision &&
            state.currentTaskId == task.id,
      );
      if (_isDisposed ||
          revision != _executionRevision ||
          state.currentTaskId != task.id ||
          !state.isRunning) {
        return;
      }
      if (computer.queueTask == task.id || outcome is GenerationBusy) {
        await pause();
      } else if (outcome case GenerationRejected(
        :final errorCode,
      ) when _currentQueueTask()?.status == ReplicationTaskStatus.running) {
        await _handleFailedTask(revision: revision, errorMessage: errorCode);
      }
    } on FormatException catch (error, stackTrace) {
      if (_canAdvanceFrom(task.id, revision)) {
        await _settleInvalidSnapshot(task.id, revision, error, stackTrace);
      }
    } on QueueBlobReadFailedException catch (error, stackTrace) {
      AppLogger.e(
        'Could not read queued image',
        error,
        stackTrace,
        'QueueExecution',
      );
      if (_canAdvanceFrom(task.id, revision)) await pause();
    }
  }

  /// 网关任务可跨应用重启。以已持久化的任务 ID 结算原队列项。
  Future<void> resumeComputer({bool forget = false}) async {
    final computer = ref.read(localGenerationProvider);
    final owner = computer.queueTask;
    if (owner != null && !computer.busy) {
      final queue = ref.read(replicationQueueNotifierProvider.notifier);
      final task = ref
          .read(replicationQueueNotifierProvider)
          .tasks
          .where((task) => task.id == owner)
          .firstOrNull;
      if (task?.status == ReplicationTaskStatus.pending) {
        // 旧版可能只保存了电脑侧关联。恢复时先锁定对应队列项。
        await queue.updateTaskStatus(owner, ReplicationTaskStatus.running);
        if (_isDisposed || computer.queueTask != owner) return;
      }
    }
    if (forget) {
      await computer.forget(settle: _settleComputerTask);
      return;
    }
    await computer.resume(
      settle: _settleComputerTask,
      statusRetry: owner == null
          ? null
          : ref.read(queueStatusRetrySettingsProvider),
    );
    if (computer.queueTask != null && state.isRunning) await pause();
  }

  Future<void> _settleComputerTask(
    String taskId,
    GenerationOutcome outcome,
  ) async {
    final completed = outcome is GenerationRunCompleted;
    final error = switch (outcome) {
      GenerationRunFailed(:final errorMessage) => errorMessage,
      GenerationRejected(:final errorCode) => errorCode,
      _ => null,
    };
    final queue = ref.read(replicationQueueNotifierProvider.notifier);
    final task = ref
        .read(replicationQueueNotifierProvider)
        .tasks
        .where((task) => task.id == taskId)
        .firstOrNull;
    if (task?.status != ReplicationTaskStatus.running) {
      await queue.confirmSettled(taskId);
      return;
    }
    if (state.currentTaskId != taskId) {
      if (completed) {
        await queue.markCompleted(taskId);
      } else {
        await queue.moveToFailedPool(taskId, errorMessage: error);
      }
      if (!_isDisposed && state.currentTaskId != taskId) {
        queue.setExecutionLock(state.currentTaskId);
      }
      return;
    }
    if (completed) {
      await _completeTask(taskId, _executionRevision);
    } else {
      await _handleFailedTask(
        revision: _executionRevision,
        errorMessage: error,
      );
    }
  }

  Future<void> _settleInvalidSnapshot(
    String taskId,
    int revision,
    FormatException error,
    StackTrace stackTrace,
  ) async {
    AppLogger.e(
      'Queued generation snapshot is invalid (${error.runtimeType})',
      null,
      stackTrace,
      'QueueExecution',
    );
    if (!_canAdvanceFrom(taskId, revision)) return;
    await _handleFailedTask(
      revision: revision,
      errorMessage: 'Invalid generation snapshot: ${error.message}',
    );
  }

  /// 就绪且没有别的生成占着时才能提交；被占用而放弃的提交在占用结束后补一次。
  bool _canGenerateReadyTask() {
    if (!state.isReady) {
      return false;
    }
    if (!_isKritaBridgeGenerating) return true;
    _resubmitWhenKritaBridgeIdle();
    return false;
  }

  bool get _isKritaBridgeGenerating =>
      PlatformCapabilities.current.supportsKritaBridge &&
      ref.read(kritaBridgeNotifierProvider).isBridgeGenerating;

  bool get _queueStorageUnreadable {
    final queue = ref.read(replicationQueueNotifierProvider);
    return queue.queueUnreadable ||
        queue.failedTasksUnreadable ||
        queue.executionUnreadable;
  }

  // Krita 桥的生成不经过生成通知器的忙碌状态，生成监听收不到它结束
  void _resubmitWhenKritaBridgeIdle() {
    if (_kritaBridgeIdleWatch != null) return;
    _kritaBridgeIdleWatch = ref.listen<bool>(
      kritaBridgeNotifierProvider.select((bridge) => bridge.isBridgeGenerating),
      (_, generating) {
        if (generating) return;
        _kritaBridgeIdleWatch?.close();
        _kritaBridgeIdleWatch = null;
        if (state.isReady) _triggerAutoGenerate();
      },
    );
  }

  ReplicationTask? _currentQueueTask() {
    final currentTaskId = state.currentTaskId;
    for (final candidate in ref.read(replicationQueueNotifierProvider).tasks) {
      if (candidate.id == currentTaskId) return candidate;
    }
    return null;
  }

  /// 提交前写入当前执行关联和原任务快照，避免重启后误编辑仍在电脑上运行的任务。
  Future<bool> _startExecution(String taskId) async {
    if (!state.isReady || state.currentTaskId != taskId) return false;
    final revision = _executionRevision;
    state = state.copyWith(status: QueueExecutionStatus.running);
    final updated = await ref
        .read(replicationQueueNotifierProvider.notifier)
        .updateTaskStatus(taskId, ReplicationTaskStatus.running);
    if (_isDisposed || !updated || revision != _executionRevision) return false;
    await _saveToStorage();
    return !_isDisposed &&
        revision == _executionRevision &&
        state.isRunning &&
        state.currentTaskId == taskId;
  }

  /// 停止执行队列。已提交的生成请求继续完成，但不再推进队列。
  Future<void> stopExecution() async {
    _approvedBatch = null;
    _executionRevision++;
    final currentTaskId = state.currentTaskId;
    state = state.copyWith(
      status: QueueExecutionStatus.idle,
      clearCurrentTaskId: true,
    );
    if (currentTaskId != null) {
      final queue = ref.read(replicationQueueNotifierProvider.notifier);
      if (ref.read(localGenerationProvider).queueTask != currentTaskId) {
        await queue.resetRunningTask(currentTaskId);
      }
    }
    if (_isDisposed) return;
    await _saveToStorage();
  }

  void dismissStopNotice() {
    if (state.stopNotice == null) return;
    state = state.copyWith(clearStopNotice: true);
  }

  /// 原子停止执行状态后再清空待处理任务，避免运行中的回调复活旧队列。
  Future<void> clearQueue() async {
    await stopExecution();
    await ref.read(replicationQueueNotifierProvider.notifier).clear();
  }

  // 结算里的队列写入失败时不能停在运行中；只记异常类型，异常文本可能带着任务内容
  void _runSettlement(Future<void> Function() settlement) {
    final revision = _executionRevision;
    unawaited(
      settlement().then<void>(
        (_) {},
        onError: (Object error, StackTrace stackTrace) async {
          AppLogger.e(
            'Queue settlement failed with ${error.runtimeType}',
            null,
            stackTrace,
            'QueueExecution',
          );
          final storageFailure = _isQueueStorageWriteFailure(error);
          // 期间已被停止或重新开始时，旧结算的失败不能停掉用户的新会话
          if (!_isDisposed && revision == _executionRevision) {
            await _stopAfterSettlementFailure(
              storageFailure ? QueueStopNotice.storageWriteFailed : null,
            );
          }
          if (!storageFailure) Error.throwWithStackTrace(error, stackTrace);
        },
      ),
    );
  }

  Future<void> _stopAfterSettlementFailure(QueueStopNotice? notice) async {
    if (notice != null) state = state.copyWith(stopNotice: notice);
    try {
      await stopExecution();
    } catch (stopError, stopStackTrace) {
      AppLogger.e(
        'Stopping the queue failed with ${stopError.runtimeType}',
        null,
        stopStackTrace,
        'QueueExecution',
      );
    }
  }

  /// 触发生成完成音效
  void _triggerGenerationNotification() {
    final settings = ref.read(notificationSettingsNotifierProvider);
    if (!settings.soundEnabled) return;

    Future.microtask(() async {
      await NotificationService.instance.notifyGenerationComplete(
        playSound: settings.soundEnabled,
        customSoundPath: settings.customSoundPath,
      );
    });
  }

  Future<void> _completeTask(String currentTaskId, int revision) async {
    final completed = await ref
        .read(replicationQueueNotifierProvider.notifier)
        .markCompleted(currentTaskId);
    if (_isDisposed || revision != _executionRevision) return;
    if (!completed) {
      AppLogger.e(
        'Queue completion target no longer exists: $currentTaskId',
        null,
        null,
        'QueueExecution',
      );
      await stopExecution();
      return;
    }

    state = state.copyWith(
      completedCount: state.completedCount + 1,
      retryCount: 0,
      clearCurrentTaskId: state.isPaused,
    );
    await _saveToStorage();

    // 运行中点击暂停表示“当前任务完成后暂停”。
    if (_isDisposed || state.isPaused) return;

    // 等待任务间隔
    if (state.taskIntervalSeconds > 0) {
      await Future.delayed(
        Duration(milliseconds: (state.taskIntervalSeconds * 1000).toInt()),
      );
    }
    if (!_canAdvanceFrom(currentTaskId, revision)) return;

    _processNextTask();
  }

  // 等待期间可能被暂停、停止，或已由 resume 推进到下一条，这些情况都不能再由原流程推进
  bool _canAdvanceFrom(String settledTaskId, int revision) =>
      !_isDisposed &&
      revision == _executionRevision &&
      (state.isRunning || state.isReady) &&
      state.currentTaskId == settledTaskId;

  /// 处理失败任务
  Future<void> _handleFailedTask({
    required int revision,
    String? errorMessage,
  }) async {
    // 结算前已被停止时任务已改回待执行，当前任务也可能属于重新开始的新会话
    if (revision != _executionRevision) return;
    final currentTaskId = state.currentTaskId;
    if (currentTaskId == null) {
      _processNextTask();
      return;
    }

    final queueNotifier = ref.read(replicationQueueNotifierProvider.notifier);
    switch (state.failureStrategy) {
      case FailureHandlingStrategy.skip:
        if (_currentQueueTask()?.status == ReplicationTaskStatus.pending) {
          // 提交前的错误也先记在原索引，保证跨两份索引恢复时能识别目的地。
          await queueNotifier.updateTaskStatus(
            currentTaskId,
            ReplicationTaskStatus.failed,
            errorMessage: errorMessage,
          );
          if (_isDisposed ||
              revision != _executionRevision ||
              state.currentTaskId != currentTaskId) {
            return;
          }
        }
        await queueNotifier.moveToFailedPool(
          currentTaskId,
          errorMessage: errorMessage,
        );
        break;

      case FailureHandlingStrategy.pauseAndWait:
        // 写盘期间窗口也可能恢复，先由失败策略接管暂停原因。
        state = state.copyWith(pausedForFailure: true);
        await queueNotifier.updateTaskStatus(
          currentTaskId,
          ReplicationTaskStatus.failed,
          errorMessage: errorMessage,
        );
        if (revision != _executionRevision) return;
        state = state.copyWith(
          status: QueueExecutionStatus.paused,
          failedCount: state.failedCount + 1,
          failedTaskIds: [...state.failedTaskIds, currentTaskId],
          retryCount: 0,
        );
        await _saveToStorage();
        return;
    }
    if (revision != _executionRevision) return;

    state = state.copyWith(
      failedCount: state.failedCount + 1,
      failedTaskIds: [...state.failedTaskIds, currentTaskId],
      retryCount: 0,
    );

    await _saveToStorage();
    if (!_canAdvanceFrom(currentTaskId, revision)) return;

    // 处理下一个任务
    _processNextTask();
  }

  /// 处理下一个任务
  void _processNextTask() {
    final queueState = ref.read(replicationQueueNotifierProvider);

    if (queueState.isEmpty ||
        _approvedBatch?.contains(queueState.tasks.first) == false) {
      // 队列清空或下一项不在本次批准范围内。
      _approvedBatch = null;
      state = state.copyWith(
        status: QueueExecutionStatus.completed,
        clearCurrentTaskId: true,
      );
      _runSettlement(_saveToStorage);

      // 触发队列完成通知
      _triggerGenerationNotification();
      return;
    }

    // 先更新状态为 ready
    // 重要：必须在 _fillPrompt 之前更新状态，
    // 这样 prompt_input 才能检测到队列正在执行，从而跳过同步
    final nextTask = queueState.tasks.first;
    state = state.copyWith(
      status: QueueExecutionStatus.ready,
      currentTaskId: nextTask.id,
      retryCount: 0,
    );

    // 填充下一个任务的提示词（此时状态已是 ready）
    _fillPrompt(nextTask);

    // 提交前才将任务持久化为 running。
    _triggerAutoGenerate();
  }

  /// 手动重试指定的失败任务
  Future<bool> retryFailedTask(String taskId) async {
    final queueNotifier = ref.read(replicationQueueNotifierProvider.notifier);
    final requeued = await queueNotifier.retryFailedTask(taskId);
    if (!requeued) return false;

    state = state.copyWith(
      failedTaskIds: state.failedTaskIds.where((id) => id != taskId).toList(),
    );
    await _saveToStorage();
    return true;
  }

  /// 将失败任务重新入队
  Future<bool> requeueFailedTask(String taskId) async {
    final queueNotifier = ref.read(replicationQueueNotifierProvider.notifier);
    final requeued = await queueNotifier.requeueFailedTask(taskId);
    if (!requeued) return false;

    state = state.copyWith(
      failedTaskIds: state.failedTaskIds.where((id) => id != taskId).toList(),
    );
    await _saveToStorage();
    return true;
  }

  /// 清除所有失败任务
  Future<void> clearFailedTasks() async {
    final queueNotifier = ref.read(replicationQueueNotifierProvider.notifier);
    await queueNotifier.clearFailedTasks();

    state = state.copyWith(failedTaskIds: []);
    await _saveToStorage();
  }

  /// 重置执行状态
  void reset() {
    state = const QueueExecutionState();
    _saveToStorage();
  }

  /// 开始新的执行会话
  void startNewSession() {
    final queueState = ref.read(replicationQueueNotifierProvider);
    state = state.copyWith(
      completedCount: 0,
      failedCount: 0,
      skippedCount: 0,
      failedTaskIds: [],
      totalTasksInSession: queueState.count,
      sessionStartTime: DateTime.now(),
    );
    _saveToStorage();
  }
}

/// 队列设置 Provider（从本地存储读取）
@riverpod
QueueSettings queueSettings(Ref ref) {
  final executionState = ref.watch(queueExecutionNotifierProvider);

  return QueueSettings(
    autoExecuteEnabled: executionState.autoExecuteEnabled,
    taskIntervalSeconds: executionState.taskIntervalSeconds,
    failureStrategy: executionState.failureStrategy,
  );
}

// 队列索引写入失败由持久化层包装，执行状态仍由 Hive 直接写入。
bool _isQueueStorageWriteFailure(Object error) =>
    error is ReplicationQueueWriteException ||
    error is HiveError ||
    error is FileSystemException;
