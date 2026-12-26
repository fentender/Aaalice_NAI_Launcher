import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../infrastructure/gateway/local_composition.dart';
import '../storage/replication_queue_blob_store_provider.dart';
import '../storage/replication_queue_storage.dart';
import '../storage/queue_state_storage.dart';
import '../../../core/utils/app_logger.dart';
import '../../generation/data/models/image/image_params.dart';
import '../../creation/application/canvas_model_operations.dart';
import '../../creation/application/image_workflow_controller.dart';
import '../../generation/providers/generation/local_generation_controller.dart';
import '../../generation/providers/generation/local_workflow_draft.dart';
import '../../generation/providers/image_generation_provider.dart';
import '../data/computer_queue_snapshot.dart';
import '../data/models/queue/replication_task.dart';
import '../data/models/queue/replication_task_generation_snapshot.dart';
import '../data/models/queue/replication_task_status.dart';
import '../data/services/replication_queue_enqueue_result.dart';
import '../data/services/replication_queue_persistence.dart';

export '../data/services/replication_queue_enqueue_result.dart';
export '../data/services/replication_queue_persistence.dart'
    show ReplicationQueueWriteException;

part 'replication_queue_provider.g.dart';

/// 队列容量限制
const int kMaxQueueCapacity = 50;

final class PreparedQueueCanvas {
  const PreparedQueueCanvas._(
    this.tasks,
    this.workflow,
    this.conditions,
    this.batchSize,
    this.agent,
    this.current,
  );
  final bool agent;
  final bool Function()? current;
  final List<ReplicationTask> tasks;
  final int batchSize;
  ReplicationTask get task => tasks.first;
  final ComputerWorkflowTarget workflow;
  final LocalConditions conditions;
}

/// [ReplicationQueueNotifier.duplicateTask] 的结果。
enum DuplicateTaskStatus {
  added,
  queueFull,
  notFound,
  invalidSnapshot,

  saveFailed,

  /// 队列保存失败，但副本已被执行引擎开始执行，没有撤回。
  startedBeforeSaved,
}

typedef DuplicateTaskResult = ({
  DuplicateTaskStatus result,
  EnqueueResult? enqueue,
});

/// 复刻队列状态
class ReplicationQueueState {
  final List<ReplicationTask> tasks;
  final List<ReplicationTask> failedTasks;
  final List<ReplicationTask> completedTasks;
  final bool isLoading;
  final bool queueUnreadable;
  final bool failedTasksUnreadable;
  final bool executionUnreadable;
  final bool isSelectionMode;
  final Set<String> selectedTaskIds;

  /// 本次进程中，至少有一个任务成功写进索引的入队批次。
  final int savedEnqueueRevision;

  /// 正等待入队保存结果的任务。执行器仍从 tasks 读取完整队列。
  final Set<String> unconfirmedEnqueueIds;

  /// 执行引擎当前持有的任务：从就绪起到结算完不可删、不可编辑、不可移动，不持久化。
  final String? executionLockedTaskId;

  const ReplicationQueueState({
    this.tasks = const [],
    this.failedTasks = const [],
    this.completedTasks = const [],
    this.isLoading = false,
    this.queueUnreadable = false,
    this.failedTasksUnreadable = false,
    this.executionUnreadable = false,
    this.isSelectionMode = false,
    this.selectedTaskIds = const {},
    this.savedEnqueueRevision = 0,
    this.unconfirmedEnqueueIds = const {},
    this.executionLockedTaskId,
  });

  ReplicationQueueState copyWith({
    List<ReplicationTask>? tasks,
    List<ReplicationTask>? failedTasks,
    List<ReplicationTask>? completedTasks,
    bool? isLoading,
    bool? isSelectionMode,
    Set<String>? selectedTaskIds,
    int? savedEnqueueRevision,
    Set<String>? unconfirmedEnqueueIds,
    String? executionLockedTaskId,
    bool clearExecutionLock = false,
  }) {
    return ReplicationQueueState(
      tasks: tasks == null ? this.tasks : List.unmodifiable(tasks),
      failedTasks: failedTasks == null
          ? this.failedTasks
          : List.unmodifiable(failedTasks),
      completedTasks: completedTasks == null
          ? this.completedTasks
          : List.unmodifiable(completedTasks),
      isLoading: isLoading ?? this.isLoading,
      queueUnreadable: queueUnreadable,
      failedTasksUnreadable: failedTasksUnreadable,
      executionUnreadable: executionUnreadable,
      isSelectionMode: isSelectionMode ?? this.isSelectionMode,
      selectedTaskIds: selectedTaskIds ?? this.selectedTaskIds,
      savedEnqueueRevision: savedEnqueueRevision ?? this.savedEnqueueRevision,
      unconfirmedEnqueueIds: unconfirmedEnqueueIds == null
          ? this.unconfirmedEnqueueIds
          : Set.unmodifiable(unconfirmedEnqueueIds),
      executionLockedTaskId: clearExecutionLock
          ? null
          : (executionLockedTaskId ?? this.executionLockedTaskId),
    );
  }

  /// 队列是否为空
  bool get isEmpty => tasks.isEmpty;

  /// 队列是否已满
  bool get isFull => tasks.length >= kMaxQueueCapacity;

  /// 队列数量
  int get count => tasks.length;

  Iterable<ReplicationTask> get confirmedUnfinishedTasks => tasks.where(
    (task) =>
        !unconfirmedEnqueueIds.contains(task.id) &&
        (task.status == ReplicationTaskStatus.pending ||
            task.status == ReplicationTaskStatus.running),
  );

  /// 剩余容量
  int get remainingCapacity => kMaxQueueCapacity - tasks.length;

  /// 是否有失败任务
  bool get hasFailedTasks => failedTasks.isNotEmpty;

  /// 失败任务数量
  int get failedCount => failedTasks.length;

  /// 完成任务数量
  int get completedCount => completedTasks.length;

  /// 选中的任务数量
  int get selectedCount => selectedTaskIds.length;

  /// 执行引擎持有的任务与运行中的任务都不可删、不可编辑、不可移动。
  bool isExecutionLocked(ReplicationTask task) =>
      task.id == executionLockedTaskId ||
      task.status == ReplicationTaskStatus.running;

  /// 待执行且未被执行引擎持有，可编辑、选择、移动。
  bool isEditable(ReplicationTask task) =>
      task.status == ReplicationTaskStatus.pending && !isExecutionLocked(task);

  /// 队首被执行引擎持有的任务个数，重排与置顶都插在它们之后。
  int get lockedPrefixLength => tasks.takeWhile(isExecutionLocked).length;

  Iterable<ReplicationTask> get selectableTasks => tasks.where(isEditable);

  /// 是否全选
  bool get isAllSelected {
    final selectableIds = selectableTasks.map((task) => task.id).toSet();
    return selectableIds.isNotEmpty &&
        selectedTaskIds.containsAll(selectableIds) &&
        selectedTaskIds.length == selectableIds.length;
  }
}

/// 复刻队列状态管理 Provider
///
/// 管理复刻任务队列，包括添加、删除、重排序等操作
/// 使用 keepAlive: true 确保状态在页面切换时保持
@Riverpod(keepAlive: true)
class ReplicationQueueNotifier extends _$ReplicationQueueNotifier {
  late final ReplicationQueuePersistence _persistence;
  final List<_EnqueueWatch> _enqueueWatches = [];
  int _clearRevision = 0;
  String? _executionTaskId;
  final _movingToFailed = <String>{};

  @override
  ReplicationQueueState build() {
    _persistence = ReplicationQueuePersistence(
      queueStorage: ref.read(replicationQueueStorageProvider),
      stateStorage: ref.read(queueStateStorageProvider),
      blobStore: ref.read(replicationQueueBlobStoreProvider),
      liveState: () => (tasks: state.tasks, failedTasks: state.failedTasks),
    );
    ref.onDispose(_persistence.dispose);
    ref.listen(localGenerationProvider, (_, computer) => _syncExecutionLock());
    // 同步加载持久化数据（Hive Box 已在启动 Splash 阶段打开并完成快照迁移）
    return _loadFromStorageSync();
  }

  /// 同步加载队列数据
  ReplicationQueueState _loadFromStorageSync() {
    final (:tasks, :failedTasks) = _persistence.load();
    final executionStorage = ref.read(queueStateStorageProvider);
    final savedTaskId = executionStorage.loadExecutionState().currentTaskId;
    final computerTaskId = ref.read(localGenerationProvider).queueTask;
    _executionTaskId =
        [
              computerTaskId,
              savedTaskId,
              tasks
                  .where((task) => task.status == ReplicationTaskStatus.running)
                  .firstOrNull
                  ?.id,
            ]
            .whereType<String>()
            .where((id) => tasks.any((task) => task.id == id))
            .firstOrNull;

    return ReplicationQueueState(
      tasks: List.unmodifiable(tasks.map(_freezeTask)),
      failedTasks: List.unmodifiable(failedTasks.map(_freezeTask)),
      queueUnreadable: _persistence.queueUnreadable,
      failedTasksUnreadable: _persistence.failedTasksUnreadable,
      executionUnreadable: executionStorage.lastExecutionStateLoadUnreadable,
      // 本地进程退出时电脑可能仍在执行，恢复后继续锁定原快照。
      executionLockedTaskId: _executionTaskId,
    );
  }

  /// 序列化持久化写入，避免运行状态变化与清空操作并发时旧快照回写。
  Future<void> _saveToStorage() =>
      _persistence.saveTasks(List<ReplicationTask>.unmodifiable(state.tasks));

  Future<void> _saveFailedTasks() => _persistence.saveFailedTasks(
    List<ReplicationTask>.unmodifiable(state.failedTasks),
  );

  static ReplicationTask _freezeTask(ReplicationTask task) {
    final snapshot = task.generationSnapshot;
    return snapshot == null
        ? task
        : task.copyWith(
            generationSnapshot: ReplicationTaskGenerationSnapshot.freeze(
              snapshot,
            ),
          );
  }

  Future<EnqueueResult> addCurrentCanvas() async =>
      enqueuePreparedCanvas(await prepareCurrentCanvas());

  Future<PreparedQueueCanvas> prepareCurrentCanvas({
    bool Function()? current,
    int taskCount = 1,
    bool agent = false,
  }) async {
    if (taskCount < 1 || taskCount > kMaxQueueCapacity) {
      throw const FormatException('队列任务数量超出范围');
    }
    if (taskCount > 1 && state.remainingCapacity < taskCount) {
      throw const FormatException('队列剩余容量不足，未添加任务');
    }
    final prepared = await ref
        .read(canvasModelOperationsProvider)
        .prepareCanvasRequest(current: current);
    final request = agent
        ? prepared.request.forAgent(prepared.workflow.model)
        : prepared.request;
    // 隐藏字段不会随请求发送，电脑会使用模型发布的默认值。
    final batchSize =
        request.inputs['batch_size'] ??
        prepared.workflow.model.inputs
            .where((field) => field['id'] == 'batch_size')
            .firstOrNull?['default'] ??
        1;
    if (batchSize is! int || batchSize < 1) {
      throw const FormatException('当前模型的批次数量无效');
    }
    if (taskCount > 1 && batchSize != 1) {
      throw const FormatException('重复单张任务要求每次只生成一张');
    }
    final snapshot = encodeComputerQueueSnapshot(
      request,
      prepared.workflow.pairing,
      ImageParams(
        prompt: prepared.input.prompt,
        negativePrompt: prepared.input.negativePrompt,
      ).toJson(),
      prepared.workflow.model.canvas?.bindings,
      definitionRevision: prepared.workflow.revision,
    );
    final frozen = ReplicationTaskGenerationSnapshot.freeze(snapshot);
    return PreparedQueueCanvas._(
      List.unmodifiable([
        for (var i = 0; i < taskCount; i++)
          ReplicationTask.create(
            prompt: prepared.input.prompt,
            negativePrompt: prepared.input.negativePrompt,
            applyNegativePrompt: true,
            source: ReplicationTaskSource.local,
            generationSnapshot: frozen,
          ),
      ]),
      prepared.workflow,
      request.conditions,
      batchSize,
      agent,
      current,
    );
  }

  Future<EnqueueResult> enqueuePreparedCanvas(
    PreparedQueueCanvas prepared, {
    void Function(List<ReplicationTask>)? onAppending,
  }) async {
    final computer = ref.read(localGenerationProvider);
    void check() {
      if (prepared.current?.call() == false) {
        throw const FormatException('入队请求已取消或会话已切换');
      }
      computer.checkWorkflow(prepared.workflow);
      // 审批、工作流确认和媒体落盘期间都可能插入新任务，不截断已批准的一组。
      if (prepared.tasks.length > 1 &&
          prepared.tasks.length > state.remainingCapacity) {
        throw const FormatException('队列剩余容量不足，未添加任务');
      }
    }

    check();
    if (state.isFull) return const EnqueueResult.saved([]);
    if (prepared.workflow.model.operationVersion != null) {
      await computer.confirmPublishedWorkflow(
        prepared.workflow,
        conditions: prepared.conditions,
        agent: prepared.agent,
      );
      check();
      if (state.isFull) return const EnqueueResult.saved([]);
    }
    return _enqueue(
      prepared.tasks,
      ensureCurrent: check,
      onAppending: onAppending,
    );
  }

  ReplicationTask preparePromptTask(ReplicationTask task) {
    final computer = ref.read(localGenerationProvider);
    if (!computer.connected) throw const FormatException('电脑未连接');
    if (task.prompt.trim().isEmpty && task.negativePrompt.trim().isEmpty) {
      throw const FormatException('缺少可提交的正向或负向提示词');
    }
    if (!computer.canvas.acceptsSchemePrompt(
      null,
      needsNegative: task.negativePrompt.trim().isNotEmpty,
    )) {
      throw const FormatException('当前模型操作不接受此提示词');
    }
    final negative = task.applyNegativePrompt
        ? task.negativePrompt
        : ref.read(generationParamsNotifierProvider).negativePrompt;
    final snapshot = computer.prepareQueuedCanvas(
      const ImageWorkflowState(),
      ImageParams(prompt: task.prompt, negativePrompt: negative),
    );
    return task.copyWith(generationSnapshot: snapshot);
  }

  /// 生成意图不可截断。落盘替换媒体后仍须复核目标、容量和执行状态。
  Future<EnqueueResult> addGeneration(
    List<ReplicationTask> tasks, {
    required void Function() validate,
    required void Function(List<ReplicationTask>) onAppending,
  }) {
    void check() {
      validate();
      if (state.isLoading ||
          state.queueUnreadable ||
          state.failedTasksUnreadable ||
          state.executionUnreadable) {
        throw const FormatException('生成任务存储不可用');
      }
      if (tasks.isEmpty || tasks.length > state.remainingCapacity) {
        throw const FormatException('剩余任务容量不足，未提交本组生成');
      }
    }

    check();
    return _enqueue(tasks, ensureCurrent: check, onAppending: onAppending);
  }

  /// 存储失败按实际去向返回，其余错误撤回始终待执行的任务并补写索引后原样抛出。
  Future<EnqueueResult> add(ReplicationTask task) async {
    if (state.isFull) return const EnqueueResult.saved([]);
    return _enqueue([task]);
  }

  /// 批量添加任务到队列，超出剩余容量的部分不接收；结果语义同 [add]。
  Future<EnqueueResult> addAll(List<ReplicationTask> tasks) async {
    final remaining = state.remainingCapacity;
    if (tasks.isEmpty || remaining <= 0) return const EnqueueResult.saved([]);
    return _enqueue(tasks.take(remaining).toList());
  }

  /// 先落盘快照图片再进入状态；图片落盘失败时状态不变。
  Future<EnqueueResult> _enqueue(
    List<ReplicationTask> tasks, {
    void Function()? ensureCurrent,
    void Function(List<ReplicationTask>)? onAppending,
  }) async {
    // 媒体落盘会替换快照，须在发布状态前记录最终实例，防止审批后同 ID 被编辑。
    Future<EnqueueResult> append(List<ReplicationTask> ready) {
      if (ready.isEmpty) return Future.value(const EnqueueResult.saved([]));
      onAppending?.call(List.unmodifiable(ready));
      return _saveEnqueued(ready, () => [...state.tasks, ...ready]);
    }

    try {
      _persistence.requireQueueWritable();
    } on ReplicationQueueWriteException catch (failure) {
      return EnqueueResult.withdrawn([
        for (final task in tasks) task.id,
      ], failure);
    }
    if (tasks.any(
      (task) => queuedComputerSnapshot(task.generationSnapshot) == null,
    )) {
      throw const FormatException('队列任务缺少已冻结的电脑生成请求');
    }
    final frozen = tasks.map(_freezeTask).toList();
    if (!ReplicationQueuePersistence.needsIntern(frozen)) {
      return append(frozen);
    }
    final clearRevision = _clearRevision;
    final InternedTasks interned;
    try {
      interned = await _persistence.intern(frozen);
    } on ReplicationQueueWriteException catch (failure) {
      return EnqueueResult.withdrawn([
        for (final task in tasks) task.id,
      ], failure);
    }
    try {
      ensureCurrent?.call();
      if (clearRevision != _clearRevision) {
        return EnqueueResult.settled(
          queuedTaskIds: const [],
          startedTaskIds: const [],
          failedTaskIds: const [],
          withdrawnTaskIds: [for (final task in tasks) task.id],
          removedTaskIds: const [],
          indexSaved: true,
          failure: null,
        );
      }
      // 落盘期间队列可能已被其他入口填满
      return await append(
        interned.tasks.take(state.remainingCapacity).toList(),
      );
    } finally {
      _persistence.release(interned);
    }
  }

  Future<EnqueueResult> _saveEnqueued(
    List<ReplicationTask> added,
    List<ReplicationTask> Function() tasksWithAdded,
  ) async {
    final ids = [for (final task in added) task.id];
    final taskIds = ids.toSet();
    if (taskIds.length != ids.length ||
        state.tasks.any((task) => taskIds.contains(task.id)) ||
        state.failedTasks.any((task) => taskIds.contains(task.id))) {
      throw const FormatException('队列任务编号已存在');
    }
    final watch = _EnqueueWatch(taskIds);
    _enqueueWatches.add(watch);
    try {
      // 先登记再进状态：状态通知会同步触发监听方，执行引擎可能立刻改动这些任务
      state = state.copyWith(
        tasks: tasksWithAdded(),
        unconfirmedEnqueueIds: {...state.unconfirmedEnqueueIds, ...taskIds},
      );
      final (:held, :error, :stackTrace) = await _persistence.saveTasksTracking(
        List<ReplicationTask>.unmodifiable(state.tasks),
        watch.taskIds,
      );
      if (held.isNotEmpty) {
        state = state.copyWith(
          savedEnqueueRevision: state.savedEnqueueRevision + 1,
          unconfirmedEnqueueIds: state.unconfirmedEnqueueIds.difference(held),
        );
      }
      if (held.length == ids.length) {
        if (error == null || error is ReplicationQueueWriteException) {
          return EnqueueResult.saved(ids);
        }
        Error.throwWithStackTrace(error, stackTrace!);
      }
      final groups = _classifyUnsaved(ids, held, watch.leftPending);
      final withdrawn = groups.withdrawn.toSet();
      state = state.copyWith(
        tasks: state.tasks
            .where((task) => !withdrawn.contains(task.id))
            .toList(),
        selectedTaskIds: state.selectedTaskIds.difference(withdrawn),
      );
      final (error: resaveError, stackTrace: resaveStackTrace) =
          await _resaveAfterFailedEnqueue();
      if (error != null && error is! ReplicationQueueWriteException) {
        Error.throwWithStackTrace(error, stackTrace!);
      }
      if (resaveError != null &&
          resaveError is! ReplicationQueueWriteException) {
        Error.throwWithStackTrace(resaveError, resaveStackTrace!);
      }
      return EnqueueResult.settled(
        queuedTaskIds: groups.queued,
        startedTaskIds: groups.started,
        failedTaskIds: groups.failed,
        withdrawnTaskIds: groups.withdrawn,
        removedTaskIds: groups.removed,
        indexSaved: resaveError == null,
        failure: error as ReplicationQueueWriteException?,
      );
    } finally {
      _enqueueWatches.remove(watch);
      if (state.unconfirmedEnqueueIds.any(taskIds.contains)) {
        state = state.copyWith(
          unconfirmedEnqueueIds: state.unconfirmedEnqueueIds.difference(
            taskIds,
          ),
        );
      }
    }
  }

  ({
    List<String> queued,
    List<String> started,
    List<String> failed,
    List<String> withdrawn,
    List<String> removed,
  })
  _classifyUnsaved(
    List<String> ids,
    Set<String> held,
    Set<String> leftPending,
  ) {
    final inQueue = {for (final task in state.tasks) task.id: task.status};
    final inFailedPool = {for (final task in state.failedTasks) task.id};
    final groups = (
      queued: <String>[],
      started: <String>[],
      failed: <String>[],
      withdrawn: <String>[],
      removed: <String>[],
    );
    for (final id in ids) {
      final status = inQueue[id];
      if (held.contains(id)) {
        groups.queued.add(id);
      } else if (inFailedPool.contains(id) ||
          status == ReplicationTaskStatus.failed) {
        groups.failed.add(id);
      } else if (leftPending.contains(id) ||
          (status != null && state.executionLockedTaskId == id)) {
        groups.started.add(id);
      } else if (status != null) {
        groups.withdrawn.add(id);
      } else {
        groups.removed.add(id);
      }
    }
    return groups;
  }

  // 等待期间新发出的保存可能带着已撤回的任务落地，补写一次让索引与当前状态一致
  Future<({Object? error, StackTrace? stackTrace})>
  _resaveAfterFailedEnqueue() async {
    try {
      await _saveToStorage();
      return (error: null, stackTrace: null);
    } catch (error, stackTrace) {
      AppLogger.e(
        'Failed to save the queue after a failed enqueue',
        error is ReplicationQueueWriteException
            ? error.causeType
            : '${error.runtimeType}',
        error is ReplicationQueueWriteException ? error.stackTrace : stackTrace,
        'ReplicationQueue',
      );
      return (error: error, stackTrace: stackTrace);
    }
  }

  void _noteLeftPending(String taskId) {
    for (final watch in _enqueueWatches) {
      if (watch.taskIds.contains(taskId)) watch.leftPending.add(taskId);
    }
  }

  /// 执行引擎持有的任务变化时由引擎同步。
  void setExecutionLock(String? taskId) {
    _executionTaskId = taskId;
    _syncExecutionLock();
  }

  void _syncExecutionLock() {
    final computerTaskId = ref.read(localGenerationProvider).queueTask;
    final lockedTaskId =
        computerTaskId != null &&
            state.tasks.any((task) => task.id == computerTaskId)
        ? computerTaskId
        : _executionTaskId;
    if (state.executionLockedTaskId == lockedTaskId) return;
    state = state.copyWith(
      executionLockedTaskId: lockedTaskId,
      clearExecutionLock: lockedTaskId == null,
      selectedTaskIds: lockedTaskId == null
          ? null
          : state.selectedTaskIds.difference({lockedTaskId}),
    );
  }

  /// 移除指定任务。执行引擎持有的任务只能由引擎结算。
  Future<bool> remove(String taskId) async {
    final index = state.tasks.indexWhere((task) => task.id == taskId);
    if (index < 0 || state.isExecutionLocked(state.tasks[index])) {
      return false;
    }

    state = state.copyWith(
      tasks: state.tasks.where((task) => task.id != taskId).toList(),
      selectedTaskIds: state.selectedTaskIds.difference({taskId}),
    );
    await _saveToStorage();
    return true;
  }

  /// 执行失败后的内部结算入口：在同一次状态更新里把运行中的任务移到队尾并恢复为待执行。
  ///
  /// 任务与它引用的图片始终留在状态里；保存失败时与其他变更一样保留内存状态并抛出。
  Future<bool> requeueRunningTaskForRetry(String taskId) async {
    final index = state.tasks.indexWhere((task) => task.id == taskId);
    if (index < 0 ||
        state.tasks[index].status != ReplicationTaskStatus.running) {
      return false;
    }

    final task = state.tasks[index];
    state = state.copyWith(
      tasks: [
        for (final queued in state.tasks)
          if (queued.id != taskId) queued,
        task.copyWith(
          status: ReplicationTaskStatus.pending,
          retryCount: 0,
          errorMessage: null,
          startedAt: null,
        ),
      ],
      selectedTaskIds: state.selectedTaskIds.difference({taskId}),
    );
    await _saveToStorage();
    return true;
  }

  /// 重新排序待执行任务；当前运行任务始终保留在其前方。
  Future<bool> reorder(int oldIndex, int newIndex) async {
    if (oldIndex < 0 ||
        oldIndex >= state.tasks.length ||
        newIndex < 0 ||
        newIndex > state.tasks.length ||
        !state.isEditable(state.tasks[oldIndex])) {
      return false;
    }

    final tasks = List<ReplicationTask>.from(state.tasks);
    final task = tasks.removeAt(oldIndex);
    final lockedPrefixLength = tasks.takeWhile(state.isExecutionLocked).length;
    final insertionIndex = newIndex.clamp(lockedPrefixLength, tasks.length);
    tasks.insert(insertionIndex, task);

    state = state.copyWith(tasks: tasks);
    await _saveToStorage();
    return true;
  }

  Future<void> cancelPending() async {
    _persistence.requireQueueWritable();
    _clearRevision++;
    state = state.copyWith(
      tasks: state.tasks.where((t) => !state.isEditable(t)).toList(),
      selectedTaskIds: {},
      isSelectionMode: false,
    );
    await _saveToStorage();
  }

  /// 清空队列
  Future<void> clear() async {
    _persistence.requireQueueWritable();
    _clearRevision++;
    state = state.copyWith(
      tasks: [],
      selectedTaskIds: {},
      isSelectionMode: false,
    );
    await _persistence.clearTasks();
  }

  /// 获取队列中的下一个任务（不移除）
  ReplicationTask? getNext() {
    if (state.isEmpty) return null;
    return state.tasks.first;
  }

  /// 按 ID 原子结算任务，禁止在目标缺失时回退到队首。
  Future<bool> markCompleted(String taskId) =>
      _finishRunning(taskId, completed: true);

  /// 只有电脑确认取消后才移除执行关联，不进入完成记录或失败重试池。
  Future<bool> markCancelled(String taskId) =>
      _finishRunning(taskId, completed: false);

  Future<bool> _finishRunning(String taskId, {required bool completed}) async {
    final taskIndex = state.tasks.indexWhere((task) => task.id == taskId);
    if (taskIndex < 0 ||
        state.tasks[taskIndex].status != ReplicationTaskStatus.running) {
      return false;
    }

    final remainingTasks = List<ReplicationTask>.from(state.tasks)
      ..removeAt(taskIndex);
    final completedTasks = [
      ...state.completedTasks,
      if (completed)
        state.tasks[taskIndex].copyWith(
          status: ReplicationTaskStatus.completed,
          completedAt: DateTime.now(),
        ),
    ];
    if (completedTasks.length > 100) {
      completedTasks.removeRange(0, completedTasks.length - 100);
    }

    state = state.copyWith(
      tasks: remainingTasks,
      completedTasks: completedTasks,
      selectedTaskIds: state.selectedTaskIds.difference({taskId}),
    );
    await _saveToStorage();
    return true;
  }

  /// 某次结算已更新内存时，确认相同任务的移除也已写盘。
  Future<void> confirmSettled(String taskId) async {
    _persistence.requireQueueWritable();
    final task = state.tasks.where((task) => task.id == taskId).firstOrNull;
    if (task?.status == ReplicationTaskStatus.failed ||
        _persistence.hasStoredTask(taskId)) {
      if (state.failedTasks.any((failed) => failed.id == taskId)) {
        await _saveFailedTasks();
      }
      await _saveToStorage();
    }
  }

  void removeCompletedTask(String taskId) {
    state = state.copyWith(
      completedTasks: state.completedTasks
          .where((task) => task.id != taskId)
          .toList(),
    );
  }

  void clearCompletedTasks() {
    state = state.copyWith(completedTasks: const []);
  }

  /// 更新任务状态。
  Future<bool> updateTaskStatus(
    String taskId,
    ReplicationTaskStatus status, {
    String? errorMessage,
  }) async {
    final taskIndex = state.tasks.indexWhere((task) => task.id == taskId);
    if (taskIndex < 0) return false;

    final tasks = List<ReplicationTask>.from(state.tasks);
    final task = tasks[taskIndex];
    if (status != ReplicationTaskStatus.pending) _noteLeftPending(taskId);
    tasks[taskIndex] = task.copyWith(
      status: status,
      errorMessage: errorMessage,
      startedAt: status == ReplicationTaskStatus.running
          ? DateTime.now()
          : status == ReplicationTaskStatus.pending
          ? null
          : task.startedAt,
      completedAt: status.isTerminal ? DateTime.now() : null,
    );

    state = state.copyWith(tasks: tasks);
    await _saveToStorage();
    return true;
  }

  /// 取消或终止执行时把仍锁定的运行任务恢复为可再次执行的待处理状态。
  Future<bool> resetRunningTask(String taskId) async {
    final taskIndex = state.tasks.indexWhere((task) => task.id == taskId);
    if (taskIndex < 0 ||
        state.tasks[taskIndex].status != ReplicationTaskStatus.running) {
      return false;
    }

    final tasks = List<ReplicationTask>.from(state.tasks);
    tasks[taskIndex] = tasks[taskIndex].copyWith(
      status: ReplicationTaskStatus.pending,
      errorMessage: null,
      startedAt: null,
      completedAt: null,
    );
    state = state.copyWith(tasks: tasks);
    await _saveToStorage();
    return true;
  }

  /// 更新待执行任务。执行快照启动后不可被编辑覆盖。
  Future<bool> updateTask(ReplicationTask updatedTask) async {
    final taskIndex = state.tasks.indexWhere(
      (task) => task.id == updatedTask.id,
    );
    if (taskIndex < 0 || !state.isEditable(state.tasks[taskIndex])) {
      return false;
    }

    final previousTask = state.tasks[taskIndex];
    var generationSnapshot = updatedTask.generationSnapshot;
    if (generationSnapshot != null) {
      // 只有入队会落盘图片，编辑不能带入新的待落盘快照
      if (ReplicationTaskGenerationSnapshot.isPending(generationSnapshot)) {
        return false;
      }
      final promptChanged = previousTask.prompt != updatedTask.prompt;
      final negativeChanged =
          previousTask.negativePrompt != updatedTask.negativePrompt;
      if (promptChanged || negativeChanged) {
        try {
          generationSnapshot = ReplicationTaskGenerationSnapshot.withTaskText(
            generationSnapshot,
            prompt: promptChanged ? updatedTask.prompt : null,
            negativePrompt: negativeChanged ? updatedTask.negativePrompt : null,
          );
        } on FormatException {
          return false;
        }
      }
    }
    final tasks = List<ReplicationTask>.from(state.tasks);
    tasks[taskIndex] = _freezeTask(
      updatedTask.copyWith(
        generationSnapshot: generationSnapshot,
        status: ReplicationTaskStatus.pending,
        startedAt: null,
        completedAt: null,
      ),
    );

    state = state.copyWith(tasks: tasks);
    await _saveToStorage();
    return true;
  }

  /// 将待执行任务移到运行任务之后的首位。
  Future<void> pinToTop(String taskId) async {
    final taskIndex = state.tasks.indexWhere((task) => task.id == taskId);
    if (taskIndex < 0 || !state.isEditable(state.tasks[taskIndex])) {
      return;
    }

    final tasks = List<ReplicationTask>.from(state.tasks);
    final task = tasks.removeAt(taskIndex);
    final insertionIndex = tasks.takeWhile(state.isExecutionLocked).length;
    if (taskIndex == insertionIndex) return;
    tasks.insert(insertionIndex, task);

    state = state.copyWith(tasks: tasks);
    await _saveToStorage();
  }

  /// 移入失败任务池
  Future<void> moveToFailedPool(String taskId, {String? errorMessage}) async {
    _persistence.requireQueueWritable();
    _persistence.requireFailedTasksWritable();
    final task = state.tasks.where((task) => task.id == taskId).firstOrNull;
    if (task == null || !_movingToFailed.add(taskId)) return;

    _noteLeftPending(taskId);
    final failedTask = task.copyWith(
      status: ReplicationTaskStatus.failed,
      completedAt: DateTime.now(),
      errorMessage: errorMessage ?? task.errorMessage,
    );

    state = state.copyWith(failedTasks: [...state.failedTasks, failedTask]);
    try {
      // 普通队列写入仍须保留源任务，直到失败池确认收下它。
      await _saveFailedTasks();
    } on ReplicationQueueWriteException {
      state = state.copyWith(
        failedTasks: state.failedTasks
            .where((task) => task.id != taskId)
            .toList(),
      );
      rethrow;
    } finally {
      _movingToFailed.remove(taskId);
    }
    state = state.copyWith(
      tasks: state.tasks.where((task) => task.id != taskId).toList(),
      selectedTaskIds: state.selectedTaskIds.difference({taskId}),
    );
    await _saveToStorage();
  }

  /// 从失败池重试任务（移到当前运行任务之后）。
  Future<bool> retryFailedTask(String taskId) =>
      _retryFailedTask(taskId, atEnd: false);

  /// 从失败池重新入队（移到队尾）。
  Future<bool> requeueFailedTask(String taskId) =>
      _retryFailedTask(taskId, atEnd: true);

  Future<bool> _retryFailedTask(String taskId, {required bool atEnd}) async {
    _persistence.requireQueueWritable();
    _persistence.requireFailedTasksWritable();
    final taskIndex = state.failedTasks.indexWhere((task) => task.id == taskId);
    if (taskIndex < 0 || _movingToFailed.contains(taskId)) {
      return false;
    }
    if (state.tasks.any((task) => task.id == taskId)) {
      // 上一次重试已进入内存，继续写同一编号并清理失败池。
      await _saveToStorage();
      await removeFailedTask(taskId);
      return true;
    }
    if (state.isFull) return false;

    final retriedTask = state.failedTasks[taskIndex].copyWith(
      status: ReplicationTaskStatus.pending,
      retryCount: 0,
      errorMessage: null,
      startedAt: null,
      completedAt: null,
    );
    if (queuedComputerSnapshot(retriedTask.generationSnapshot) == null) {
      return false;
    }

    final tasks = List<ReplicationTask>.from(state.tasks);
    tasks.insert(atEnd ? tasks.length : state.lockedPrefixLength, retriedTask);
    state = state.copyWith(tasks: tasks);
    await _saveToStorage();
    await removeFailedTask(taskId);
    return true;
  }

  /// 清空失败任务池
  Future<void> clearFailedTasks() async {
    _persistence.requireFailedTasksWritable();
    state = state.copyWith(failedTasks: []);
    await _saveFailedTasks();
  }

  /// 删除单个失败任务
  Future<void> removeFailedTask(String taskId) async {
    _persistence.requireFailedTasksWritable();
    state = state.copyWith(
      failedTasks: state.failedTasks.where((t) => t.id != taskId).toList(),
    );
    await _saveFailedTasks();
  }

  // ========== 批量操作 ==========

  /// 进入/退出选择模式
  void toggleSelectionMode() {
    state = state.copyWith(
      isSelectionMode: !state.isSelectionMode,
      selectedTaskIds: state.isSelectionMode ? {} : state.selectedTaskIds,
    );
  }

  /// 退出选择模式
  void exitSelectionMode() {
    state = state.copyWith(isSelectionMode: false, selectedTaskIds: {});
  }

  /// 切换待执行任务的选中状态。
  void toggleTaskSelection(String taskId) {
    final task = state.tasks.cast<ReplicationTask?>().firstWhere(
      (item) => item?.id == taskId,
      orElse: () => null,
    );
    if (task == null || !state.isEditable(task)) return;

    final newSelected = Set<String>.from(state.selectedTaskIds);
    if (newSelected.contains(taskId)) {
      newSelected.remove(taskId);
    } else {
      newSelected.add(taskId);
    }
    state = state.copyWith(selectedTaskIds: newSelected);
  }

  /// 全选待执行任务。
  void selectAll() {
    state = state.copyWith(
      selectedTaskIds: state.selectableTasks.map((task) => task.id).toSet(),
    );
  }

  /// 反选待执行任务。
  void invertSelection() {
    final allIds = state.selectableTasks.map((task) => task.id).toSet();
    final selectedIds = state.selectedTaskIds.intersection(allIds);
    final newSelected = allIds.difference(selectedIds);
    state = state.copyWith(selectedTaskIds: newSelected);
  }

  /// 取消全选
  void clearSelection() {
    state = state.copyWith(selectedTaskIds: {});
  }

  /// 批量删除选中的待执行任务。
  Future<void> deleteSelected() async {
    if (state.selectedTaskIds.isEmpty) return;

    state = state.copyWith(
      tasks: state.tasks
          .where(
            (task) =>
                !state.isEditable(task) ||
                !state.selectedTaskIds.contains(task.id),
          )
          .toList(),
      selectedTaskIds: {},
      isSelectionMode: false,
    );
    await _saveToStorage();
  }

  /// 批量置顶选中的待执行任务，运行任务保持在最前方。
  Future<void> pinSelectedToTop() async {
    if (state.selectedTaskIds.isEmpty) return;

    final lockedTasks = state.tasks.where(state.isExecutionLocked).toList();
    final selectedTasks = state.tasks
        .where(
          (task) =>
              state.isEditable(task) && state.selectedTaskIds.contains(task.id),
        )
        .toList();
    final otherTasks = state.tasks
        .where(
          (task) =>
              !state.isExecutionLocked(task) &&
              !selectedTasks.any((selected) => selected.id == task.id),
        )
        .toList();

    state = state.copyWith(
      tasks: [...lockedTasks, ...selectedTasks, ...otherTasks],
      selectedTaskIds: {},
      isSelectionMode: false,
    );
    await _saveToStorage();
  }

  /// 复制任务，紧跟在原任务之后；保存失败时按副本的去向返回，与 [add] 相同。
  Future<DuplicateTaskResult> duplicateTask(String taskId) async {
    if (state.isFull) {
      return (result: DuplicateTaskStatus.queueFull, enqueue: null);
    }

    final taskIndex = state.tasks.indexWhere((t) => t.id == taskId);
    if (taskIndex < 0) {
      return (result: DuplicateTaskStatus.notFound, enqueue: null);
    }
    final task = state.tasks[taskIndex];

    final snapshot = task.generationSnapshot;
    if (queuedComputerSnapshot(snapshot) == null) {
      return (result: DuplicateTaskStatus.invalidSnapshot, enqueue: null);
    }
    final Map<String, dynamic> generationSnapshot;
    try {
      generationSnapshot = ReplicationTaskGenerationSnapshot.clone(snapshot!);
    } on FormatException {
      return (result: DuplicateTaskStatus.invalidSnapshot, enqueue: null);
    }
    final newTask = ReplicationTask.create(
      prompt: task.prompt,
      negativePrompt: task.negativePrompt,
      applyNegativePrompt: task.applyNegativePrompt,
      thumbnailUrl: task.thumbnailUrl,
      source: task.source,
      seed: task.seed,
      sampler: task.sampler,
      steps: task.steps,
      cfgScale: task.cfgScale,
      model: task.model,
      width: task.width,
      height: task.height,
      characterPrompts: task.characterPrompts,
      generationSnapshot: generationSnapshot,
    );

    final enqueue = await _saveEnqueued([newTask], () {
      final tasks = List<ReplicationTask>.from(state.tasks);
      tasks.insert(taskIndex + 1, newTask);
      return tasks;
    });
    return (
      result: switch (enqueue.outcome) {
        EnqueueOutcome.saved => DuplicateTaskStatus.added,
        EnqueueOutcome.withdrawn => DuplicateTaskStatus.saveFailed,
        EnqueueOutcome.startedBeforeSaved =>
          DuplicateTaskStatus.startedBeforeSaved,
      },
      enqueue: enqueue,
    );
  }
}

extension ComputerQueueSnapshot on LocalGenerationController {
  Map<String, dynamic> prepareQueuedCanvas(
    ImageWorkflowState workflow,
    ImageParams params,
  ) {
    if (!connected) throw const FormatException('电脑未连接');
    final request = canvas.prepareCanvas(workflow, params);
    final version = request.version;
    final model = models.firstWhere(
      (model) => version != null && model.operationVersion == version,
    );
    final binding = captureWorkflow(model);
    return encodeComputerQueueSnapshot(
      validateManualRequest(request, binding),
      target,
      ImageParams(
        prompt: params.prompt,
        negativePrompt: params.negativePrompt,
      ).toJson(),
      model.canvas?.bindings,
      definitionRevision: binding.revision,
    );
  }
}

class _EnqueueWatch {
  _EnqueueWatch(this.taskIds);

  final Set<String> taskIds;
  final Set<String> leftPending = {};
}
