import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_ce/hive.dart' show HiveError;
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/constants/storage_keys.dart';
import '../../../core/platform/platform_capabilities.dart';
import '../../../core/storage/local_storage_service.dart';
import '../storage/queue_state_storage.dart';
import '../storage/replication_queue_blob_store.dart';
import '../storage/replication_queue_blob_store_provider.dart';
import '../../../core/utils/app_logger.dart';
import '../../generation/data/models/image/image_params.dart';
import '../data/models/queue/replication_task.dart';
import '../data/models/queue/replication_task_generation_snapshot.dart';
import '../data/models/queue/replication_task_status.dart';
import '../data/models/queue/failure_handling_strategy.dart';
import '../../character/providers/character_prompt_provider.dart';
import '../../generation/providers/generation/generation_error_classifier.dart';
import '../../generation/providers/generation/local_generation_controller.dart';
import '../data/computer_queue_snapshot.dart';
import '../../generation/providers/image_generation_provider.dart';
import '../../settings/data/services/auth_provider.dart';
import '../../../desktop/presentation/providers/krita/krita_bridge_notifier.dart';
import '../../settings/providers/notification_settings_provider.dart';
import 'queued_generation_request.dart';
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

enum QueueStartResult { started, empty, busy, authRequired, channelMismatch }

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
  final int retryCount;
  final double retryIntervalSeconds;
  final bool autoExecuteEnabled;
  final double taskIntervalSeconds;
  final FailureHandlingStrategy failureStrategy;

  const QueueSettings({
    this.retryCount = 10,
    this.retryIntervalSeconds = 1.0,
    this.autoExecuteEnabled = false,
    this.taskIntervalSeconds = 0.0,
    this.failureStrategy = FailureHandlingStrategy.skip,
  });

  Duration get retryInterval =>
      Duration(milliseconds: (retryIntervalSeconds * 1000).toInt());

  Duration get taskInterval =>
      Duration(milliseconds: (taskIntervalSeconds * 1000).toInt());

  QueueSettings copyWith({
    int? retryCount,
    double? retryIntervalSeconds,
    bool? autoExecuteEnabled,
    double? taskIntervalSeconds,
    FailureHandlingStrategy? failureStrategy,
  }) {
    return QueueSettings(
      retryCount: retryCount ?? this.retryCount,
      retryIntervalSeconds: retryIntervalSeconds ?? this.retryIntervalSeconds,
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
/// - 错误重试机制
/// - 暂停/恢复功能
/// - 失败处理策略
@Riverpod(keepAlive: true)
class QueueExecutionNotifier extends _$QueueExecutionNotifier {
  late final QueueStateStorage _stateStorage;
  bool _generationTriggerPending = false;
  GenerationTask? _submission;
  ProviderSubscription<bool>? _kritaBridgeIdleWatch;
  bool _isDisposed = false;
  Future<void> _pendingStateWrite = Future.value();
  int _executionRevision = 0;

  @override
  QueueExecutionState build() {
    _stateStorage = ref.read(queueStateStorageProvider);
    ref.onDispose(() => _isDisposed = true);
    // 只观察共享资源何时空闲，任务结算来自提交时绑定的回调。
    ref.listen<ImageGenerationState>(imageGenerationNotifierProvider, (
      previous,
      next,
    ) {
      if (_submission != null) return;
      if (previous?.isGenerating == true &&
          next.status == GenerationStatus.completed) {
        _triggerGenerationNotification();
      }
      if (previous?.isBusy == true && !next.isBusy && state.isReady) {
        _triggerAutoGenerate();
      }
    });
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
    try {
      final data = _stateStorage.loadExecutionState();
      final queueState = ref.read(replicationQueueNotifierProvider);
      final currentTaskStillExists =
          data.currentTaskId != null &&
          queueState.tasks.any((task) => task.id == data.currentTaskId);
      final shouldRecoverPaused =
          queueState.tasks.isNotEmpty &&
          (data.isPaused || currentTaskStillExists);
      return QueueExecutionState(
        status: shouldRecoverPaused
            ? QueueExecutionStatus.paused
            : QueueExecutionStatus.idle,
        completedCount: data.completedCount,
        failedCount: data.failedCount,
        skippedCount: data.skippedCount,
        currentTaskId: currentTaskStillExists ? data.currentTaskId : null,
        failedTaskIds: data.failedTaskIds,
        autoExecuteEnabled: data.autoExecuteEnabled,
        taskIntervalSeconds: data.taskIntervalSeconds,
        failureStrategy: data.failureStrategy,
        totalTasksInSession:
            data.completedCount +
            data.failedCount +
            data.skippedCount +
            queueState.count,
      );
    } catch (e) {
      return const QueueExecutionState();
    }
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

  /// 获取队列设置
  QueueSettings _getSettings() {
    final storage = ref.read(localStorageServiceProvider);
    final retryCount =
        storage.getSetting<int>(
          StorageKeys.queueRetryCount,
          defaultValue: 10,
        ) ??
        10;
    final retryInterval =
        storage.getSetting<double>(
          StorageKeys.queueRetryInterval,
          defaultValue: 1.0,
        ) ??
        1.0;
    return QueueSettings(
      retryCount: retryCount,
      retryIntervalSeconds: retryInterval,
      autoExecuteEnabled: state.autoExecuteEnabled,
      taskIntervalSeconds: state.taskIntervalSeconds,
      failureStrategy: state.failureStrategy,
    );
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
  /// 已经提交给 NovelAI 的当前任务不会被取消；暂停会在该任务完成后生效。
  Future<void> pause() async {
    if (state.status != QueueExecutionStatus.running &&
        state.status != QueueExecutionStatus.ready) {
      return;
    }
    state = state.copyWith(status: QueueExecutionStatus.paused);
    await _saveToStorage();
  }

  /// 恢复执行
  Future<void> resume() async {
    if (state.status != QueueExecutionStatus.paused) return;

    final queueState = ref.read(replicationQueueNotifierProvider);
    if (queueState.isEmpty) {
      state = state.copyWith(
        status: QueueExecutionStatus.idle,
        clearCurrentTaskId: true,
      );
      return;
    }

    final firstTask = queueState.tasks.first;
    final local = firstTask.generationSnapshot?['computer'] != null;
    final computer = ref.read(localGenerationProvider);
    if (!local && computer.usesComputer) return;
    if (!local &&
        !requireAuthenticatedAction(ref, AuthPromptReason.queueExecution)) {
      return;
    }

    if (state.currentTaskId == null || state.currentTaskId != firstTask.id) {
      _processNextTask();
    } else if (firstTask.status == ReplicationTaskStatus.running) {
      // 当前请求仍在飞行时，恢复只解除“完成后暂停”，不能再次提交同一任务。
      state = state.copyWith(status: QueueExecutionStatus.running);
      if (local && computer.queueTask == firstTask.id && !computer.busy) {
        await resumeComputer();
      }
    } else {
      state = state.copyWith(status: QueueExecutionStatus.ready);
      _fillPrompt(firstTask);
    }
    await _saveToStorage();
    if (state.status == QueueExecutionStatus.ready) {
      _triggerAutoGenerate();
    }
  }

  /// 从任意页面启动队列。
  Future<QueueStartResult> startQueue() async {
    final queueState = ref.read(replicationQueueNotifierProvider);
    if (queueState.isEmpty) return QueueStartResult.empty;

    final computer = ref.read(localGenerationProvider);
    final local =
        queueState.tasks.first.generationSnapshot?['computer'] != null;
    if (!local && computer.usesComputer) {
      return QueueStartResult.channelMismatch;
    }
    if (!local &&
        !requireAuthenticatedAction(ref, AuthPromptReason.queueExecution)) {
      return QueueStartResult.authRequired;
    }

    final generationState = ref.read(imageGenerationNotifierProvider);
    final isKritaGenerating =
        PlatformCapabilities.current.supportsKritaBridge &&
        ref.read(kritaBridgeNotifierProvider).isBridgeGenerating;
    if (generationState.isBusy ||
        isKritaGenerating ||
        computer.busy ||
        computer.hasJob) {
      return QueueStartResult.busy;
    }

    prepareNextTask();
    _triggerAutoGenerate();
    return QueueStartResult.started;
  }

  /// 准备执行队列（填充第一项提示词）
  ///
  /// 当用户进入主界面且队列非空时调用
  void prepareNextTask() {
    if (state.status == QueueExecutionStatus.running ||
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
    // 只有在实际开始生成时（startExecution）才更新为 running
  }

  /// 填充提示词到主界面
  void _fillPrompt(ReplicationTask task) {
    // 队列任务只回填用户基础提示词；固定词、质量词和 UC 预设仍由生成链路统一组装。
    final paramsNotifier = ref.read(generationParamsNotifierProvider.notifier);
    paramsNotifier.updatePrompt(task.prompt);
    if (task.applyNegativePrompt) {
      paramsNotifier.updateNegativePrompt(task.negativePrompt);
    }

    final characterPrompts = task.characterPrompts;
    if (characterPrompts != null) {
      final notifier = ref.read(characterPromptNotifierProvider.notifier);
      notifier.replaceAll([
        for (var index = 0; index < characterPrompts.length; index++)
          characterPrompts[index].toCharacterPrompt(
            id: '${task.id}-character-$index',
            index: index,
          ),
      ]);
      notifier.setGlobalAiChoice(
        !characterPrompts.any(
          (character) =>
              character.positionX != null && character.positionY != null,
        ),
      );
    }
  }

  /// 触发队列当前任务生成。
  ///
  /// 执行入口必须由队列引擎持有，不能依赖生成页 Widget 是否挂载。
  void _triggerAutoGenerate() {
    if (_generationTriggerPending || _submission != null) return;
    _generationTriggerPending = true;
    _runSettlement(_generateReadyTask);
  }

  Future<void> _generateReadyTask() async {
    final task = _currentQueueTask();
    if (task?.generationSnapshot?['computer'] case final Map computer) {
      try {
        await _submitComputerTask(task!, computer);
      } finally {
        _generationTriggerPending = false;
        if (!_isDisposed && state.isReady && state.currentTaskId != task!.id) {
          _triggerAutoGenerate();
        }
      }
      return;
    }
    if (ref.read(localGenerationProvider).usesComputer) {
      _generationTriggerPending = false;
      await pause();
      return;
    }
    final ImageGenerationNotifier generationNotifier;
    final _QueuedSubmission? submission;
    try {
      try {
        await ref
            .read(generationCooldownProvider.notifier)
            .waitUntilAvailable();

        generationNotifier = ref.read(imageGenerationNotifierProvider.notifier);
        // completed/error 会先于生成调用的 finally 对外可见。等待旧调用释放
        // invocation 所有权，避免下一任务因 generate() 的并发保护而被静默丢弃。
        await generationNotifier.waitUntilGenerationInvocationSettled();

        if (!_canGenerateReadyTask()) return;
        final current = _currentQueueTask();
        if (current == null) return;
        submission = await _prepareSubmission(current);
      } finally {
        // 快照失败结算可能立即重试或推进下一项，必须先释放触发锁。
        _generationTriggerPending = false;
      }
    } on QueueBlobReadFailedException catch (error) {
      AppLogger.w(error.message, 'QueueExecution');
      await _retryAfterTransientSnapshotFailure();
      return;
    } on FormatException catch (error, stackTrace) {
      await _settleInvalidSnapshot(error, stackTrace);
      return;
    }
    if (submission == null || _isDisposed) return;
    // 准备参数也跨了 await，期间队列可能被暂停、被别处占用或当前任务被编辑
    if (!_canGenerateReadyTask()) return;
    if (!identical(_currentQueueTask(), submission.task)) {
      _triggerAutoGenerate();
      return;
    }
    // 自己先查登录：交给生成层再失败会先后弹出生成与队列两个登录提示
    if (!ref.read(authNotifierProvider).isAuthenticated) {
      _runSettlement(pause);
      publishAuthPrompt(ref, AuthPromptReason.queueExecution);
      return;
    }

    if (await _submitToGeneration(generationNotifier, submission)) {
      _triggerAutoGenerate();
    }
  }

  Future<void> _submitComputerTask(ReplicationTask task, Map snapshot) async {
    final computer = ref.read(localGenerationProvider);
    if (computer.busy) return;
    if (computer.queueTask == task.id) {
      startExecution();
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
      startExecution();
      await resumeComputer();
      return;
    }
    if (computer.hasJob) return;
    if (!computer.connected || snapshot['target'] != computer.target) {
      await _handleFailedTask(
        revision: _executionRevision,
        errorMessage: '队列任务需要连接入队时使用的电脑',
        retryable: false,
      );
      return;
    }
    try {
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
      if (!computer.connected || snapshot['target'] != computer.target) {
        throw const FormatException('已更换电脑连接');
      }
      startExecution();
      await computer.submitWorkflow(
        request,
        owner: task.id,
        settle: _settleComputerTask,
      );
      if (computer.queueTask == task.id && state.isRunning) await pause();
    } on FormatException catch (error, stackTrace) {
      await _settleInvalidSnapshot(error, stackTrace);
    }
  }

  /// 网关任务可跨应用重启。以已持久化的任务 ID 结算原队列项。
  Future<void> resumeComputer({bool forget = false}) async {
    final computer = ref.read(localGenerationProvider);
    if (forget) {
      await computer.forget(settle: _settleComputerTask);
      return;
    }
    await computer.resume(settle: _settleComputerTask);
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
    if (!ref
        .read(replicationQueueNotifierProvider)
        .tasks
        .any((task) => task.id == taskId)) {
      return;
    }
    await queue.updateTaskStatus(
      taskId,
      ReplicationTaskStatus.running,
      errorMessage: error,
    );
    if (state.currentTaskId != taskId) {
      if (completed) {
        await queue.markCompleted(taskId);
      } else {
        await queue.moveToFailedPool(taskId);
      }
      return;
    }
    if (completed) {
      await _completeTask(taskId, _executionRevision);
    } else {
      await _handleFailedTask(
        revision: _executionRevision,
        errorMessage: error,
        retryable: false,
      );
    }
  }

  Future<_QueuedSubmission?> _prepareSubmission(ReplicationTask current) async {
    final ready = current.generationSnapshot == null
        ? (current, null)
        : await _decodeReadyTask(current);
    if (ready == null) return null;
    final (task, snapshotParams) = ready;

    final snapshot = task.generationSnapshot;
    return (
      task: task,
      params: resolveQueuedTaskParams(
        task,
        base: ref.read(generationParamsNotifierProvider),
        snapshotParams: snapshotParams,
      ),
      batchSizeOverride: snapshot == null
          ? null
          : ReplicationTaskGenerationSnapshot.decodeBatchSize(snapshot),
      focusedOverride: queuedFocusedOverride(
        snapshot == null
            ? null
            : ReplicationTaskGenerationSnapshot.decodeFocused(snapshot),
      ),
      preserveCharacterSnapshot: snapshot != null,
    );
  }

  Future<void> _settleInvalidSnapshot(
    FormatException error,
    StackTrace stackTrace,
  ) async {
    final taskId = state.currentTaskId;
    AppLogger.e(
      'Queued generation snapshot is invalid (${error.runtimeType})',
      null,
      stackTrace,
      'QueueExecution',
    );
    if (taskId != null) {
      await _handleFailedTask(
        revision: _executionRevision,
        errorMessage: 'Invalid generation snapshot: ${error.message}',
        retryable: false,
      );
    } else {
      state = state.copyWith(
        status: QueueExecutionStatus.idle,
        clearCurrentTaskId: true,
      );
      await _saveToStorage();
    }
  }

  /// 提交一次队列生成并等它结束；返回是否需要重新触发提交。
  Future<bool> _submitToGeneration(
    ImageGenerationNotifier generationNotifier,
    _QueuedSubmission submission,
  ) async {
    final revision = _executionRevision;
    final taskId = submission.task.id;
    late final GenerationTask task;
    bool ownsTask() =>
        !_isDisposed &&
        revision == _executionRevision &&
        identical(_submission, task) &&
        state.currentTaskId == taskId;
    var retry = false;
    task = GenerationTask(
      GenerationChannel.novelAI,
      onStarted: () {
        if (ownsTask()) _markOwnedTaskRunning(taskId);
      },
      onEnded: (outcome) {
        if (!ownsTask()) return;
        if (outcome is! GenerationRunEnded &&
            outcome is! GenerationCancelledBeforeStart) {
          return;
        }
        _submission = null;
        switch (outcome) {
          case GenerationRunCompleted():
            _runSettlement(() => _completeTask(taskId, revision));
          case GenerationRunFailed(:final errorMessage):
            _settleTaskFailure(errorMessage);
          case GenerationRunCancelled(:final originalsDelivered):
            _runSettlement(
              () => _stopExecution(completeCurrentTask: originalsDelivered),
            );
          default:
            _runSettlement(stopExecution);
        }
      },
    );
    _submission = task;
    try {
      final outcome = await generationNotifier.generate(
        submission.params,
        task: task,
        batchSizeOverride: submission.batchSizeOverride,
        preserveCharacterSnapshot: submission.preserveCharacterSnapshot,
        focusedOverride: submission.focusedOverride,
        bypassRandomPrompt: true,
      );
      task.finish(outcome);
      if (ownsTask()) {
        _submission = null;
        if (outcome is GenerationRejected &&
            !identical(_currentQueueTask(), submission.task)) {
          return false;
        }
        retry = _settleUnenteredOutcome(outcome);
      }
    } catch (error, stackTrace) {
      AppLogger.e(
        'Queued generation threw ${error.runtimeType}',
        null,
        stackTrace,
        'QueueExecution',
      );
      if (ownsTask()) {
        _submission = null;
        _settleTaskFailure(null);
      }
    }
    return !_isDisposed && retry;
  }

  /// 没进入生成就结束的提交按调用结局结算；返回是否需要重新触发提交。
  bool _settleUnenteredOutcome(GenerationOutcome outcome) {
    switch (outcome) {
      case GenerationBusy():
      case GenerationDisposed():
        return false;
      case GenerationAuthRequired():
        // 提交前查过登录，这里只剩两者之间失效的情况，生成层已经发布了登录提示
        _runSettlement(pause);
        return false;
      case GenerationRejected(:final errorCode):
        _settleTaskFailure(errorCode);
        return false;
      case GenerationCooldownActive():
        // 冷却由提交前的等待负责，这里只需重新提交
        return true;
      case GenerationCancelledBeforeStart():
      case GenerationSuperseded():
        _runSettlement(stopExecution);
        return false;
      case GenerationRunEnded():
        throw StateError('运行结果已在提交回调中结算');
    }
  }

  void _settleTaskFailure(String? errorMessage) {
    startExecution();
    if (errorMessage != null && isDeterministicGenerationError(errorMessage)) {
      _runSettlement(
        () => _handleFailedTask(
          revision: _executionRevision,
          errorMessage: errorMessage,
          retryable: false,
        ),
      );
    } else {
      _runSettlement(_onTaskError);
    }
  }

  /// 读图片的暂时性失败按一次失败的执行结算，沿用重试次数、重试间隔与失败策略。
  Future<void> _retryAfterTransientSnapshotFailure() async {
    if (state.currentTaskId == null ||
        state.status != QueueExecutionStatus.ready) {
      return;
    }
    startExecution(errorMessage: QueueBlobReadFailedException.errorCode);
    await _onTaskError(errorMessage: QueueBlobReadFailedException.errorCode);
  }

  /// 快照在后台解码，期间通知器可能被释放、队列可能暂停或被手动生成占用，
  /// 当前任务也可能被编辑；结算后重新核对，任务被替换时改用最新任务。
  Future<(ReplicationTask, ImageParams?)?> _decodeReadyTask(
    ReplicationTask task,
  ) async {
    final blobStore = ref.read(replicationQueueBlobStoreProvider);
    var current = task;
    while (true) {
      final snapshot = current.generationSnapshot;
      if (snapshot == null) return (current, null);
      final decoding = ReplicationTaskGenerationSnapshot.decode(
        snapshot,
        blobStore,
      );
      // 先等结算再核对，只抛出仍是当前任务的快照读取错误。
      await decoding.then<void>((_) {}, onError: (Object _) {});
      if (_isDisposed || !_canGenerateReadyTask()) return null;
      final latest = _currentQueueTask();
      if (latest == null) return null;
      if (identical(latest, current)) return (current, await decoding);
      current = latest;
    }
  }

  /// 就绪且没有别的生成占着时才能提交；被占用而放弃的提交在占用结束后补一次。
  bool _canGenerateReadyTask() {
    if (state.status != QueueExecutionStatus.ready ||
        ref.read(imageGenerationNotifierProvider).isBusy) {
      return false;
    }
    if (!_isKritaBridgeGenerating) return true;
    _resubmitWhenKritaBridgeIdle();
    return false;
  }

  bool get _isKritaBridgeGenerating =>
      PlatformCapabilities.current.supportsKritaBridge &&
      ref.read(kritaBridgeNotifierProvider).isBridgeGenerating;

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

  /// 开始执行队列
  ///
  /// 当用户点击生成按钮后，由生成状态监听器自动触发
  void startExecution({String? errorMessage}) {
    if (state.status != QueueExecutionStatus.ready) return;

    state = state.copyWith(status: QueueExecutionStatus.running);

    // 实际开始执行时，更新当前任务状态为 running
    final taskId = state.currentTaskId;
    if (taskId != null) {
      _runSettlement(
        () => ref
            .read(replicationQueueNotifierProvider.notifier)
            .updateTaskStatus(
              taskId,
              ReplicationTaskStatus.running,
              errorMessage: errorMessage,
            ),
      );
    }
  }

  /// 停止执行队列。已提交的生成请求继续完成，但不再推进队列。
  Future<void> stopExecution() => _stopExecution();

  Future<void> _stopExecution({bool completeCurrentTask = false}) async {
    _executionRevision++;
    _submission = null;
    _generationTriggerPending = false;
    final currentTaskId = state.currentTaskId;
    state = state.copyWith(
      status: QueueExecutionStatus.idle,
      clearCurrentTaskId: true,
      completedCount: completeCurrentTask ? state.completedCount + 1 : null,
      retryCount: completeCurrentTask ? 0 : null,
    );
    if (currentTaskId != null) {
      final queue = ref.read(replicationQueueNotifierProvider.notifier);
      if (completeCurrentTask) {
        await queue.markCompleted(currentTaskId);
      } else if (ref.read(localGenerationProvider).queueTask != currentTaskId) {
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

  // 提交后、进入生成前被暂停时请求照常发出，任务仍要锁成运行中，完成才能按任务结算
  void _markOwnedTaskRunning(String taskId) {
    if (state.currentTaskId != taskId) return;
    if (state.isReady) {
      startExecution();
    } else if (state.isPaused) {
      _runSettlement(
        () => ref
            .read(replicationQueueNotifierProvider.notifier)
            .updateTaskStatus(taskId, ReplicationTaskStatus.running),
      );
    }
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

  /// 任务错误处理
  Future<void> _onTaskError({String? errorMessage}) async {
    final settings = _getSettings();
    final revision = _executionRevision;

    if (state.retryCount < settings.retryCount) {
      final taskId = state.currentTaskId;
      // 重试
      state = state.copyWith(retryCount: state.retryCount + 1);

      // 等待重试间隔
      await Future.delayed(settings.retryInterval);
      if (revision != _executionRevision) return;

      if (state.isPaused && taskId != null && state.currentTaskId == taskId) {
        // 失败后已无在途请求，任务改回待执行，resume 才会重新提交而不是当作仍在生成
        await ref
            .read(replicationQueueNotifierProvider.notifier)
            .resetRunningTask(taskId);
        return;
      }
      if (state.status != QueueExecutionStatus.running) return;

      // 重新设置为 ready 状态，等待用户再次点击或自动执行
      state = state.copyWith(status: QueueExecutionStatus.ready);

      _triggerAutoGenerate();
    } else {
      // 超过重试次数，根据策略处理
      await _handleFailedTask(errorMessage: errorMessage, revision: revision);
    }
  }

  /// 处理失败任务
  Future<void> _handleFailedTask({
    required int revision,
    String? errorMessage,
    bool retryable = true,
  }) async {
    // 结算前已被停止时任务已改回待执行，当前任务也可能属于重新开始的新会话
    if (revision != _executionRevision) return;
    final currentTaskId = state.currentTaskId;
    if (currentTaskId == null) {
      _processNextTask();
      return;
    }

    final queueNotifier = ref.read(replicationQueueNotifierProvider.notifier);
    if (!retryable) {
      // 失败池保留任务上的错误原因，写入期间已换任务时不继续结算。
      await queueNotifier.updateTaskStatus(
        currentTaskId,
        ReplicationTaskStatus.running,
        errorMessage: errorMessage,
      );
      if (_isDisposed ||
          revision != _executionRevision ||
          state.currentTaskId != currentTaskId) {
        return;
      }
    }

    switch (state.failureStrategy) {
      case FailureHandlingStrategy.autoRetry:
        if (!retryable) {
          await queueNotifier.moveToFailedPool(currentTaskId);
          break;
        }
        // 重新入队到末尾。执行中的任务只能通过专用结算入口移动。
        final requeued = await queueNotifier.requeueRunningTaskForRetry(
          currentTaskId,
        );
        if (revision != _executionRevision) return;
        if (!requeued) {
          AppLogger.e(
            'Queue retry target no longer exists: $currentTaskId',
            null,
            null,
            'QueueExecution',
          );
          await stopExecution();
          return;
        }
        break;

      case FailureHandlingStrategy.skip:
        // 更新任务状态为 failed 并移入失败池
        await queueNotifier.moveToFailedPool(currentTaskId);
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

    if (queueState.isEmpty) {
      // 队列清空，执行完成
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

    // 注意：这里不更新任务状态，任务保持 pending 状态；生成状态切换后
    // startExecution() 会将当前任务标记为 running。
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

typedef _QueuedSubmission = ({
  ReplicationTask task,
  ImageParams params,
  int? batchSizeOverride,
  GenerationFocusedSnapshot? focusedOverride,
  bool preserveCharacterSnapshot,
});

/// 队列设置 Provider（从本地存储读取）
@riverpod
QueueSettings queueSettings(Ref ref) {
  final storage = ref.watch(localStorageServiceProvider);
  final executionState = ref.watch(queueExecutionNotifierProvider);

  return QueueSettings(
    retryCount:
        storage.getSetting<int>(
          StorageKeys.queueRetryCount,
          defaultValue: 10,
        ) ??
        10,
    retryIntervalSeconds:
        storage.getSetting<double>(
          StorageKeys.queueRetryInterval,
          defaultValue: 1.0,
        ) ??
        1.0,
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
