import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../agent/agent/agent_types.dart';
import '../../../../core/utils/isolate_pool.dart';
import '../../../../core/utils/json_utf8_stream.dart';
import '../../data/models/queue/replication_task.dart';
import '../../data/computer_queue_snapshot.dart';
import '../../providers/queue_execution_provider.dart';
import '../../providers/replication_queue_provider.dart';
import '../../../agent/agent_chat/services/defined_agent_tool.dart';
import 'queue_toolbox_serialization.dart';
import '../../../agent/agent_chat/services/toolbox_json.dart';

enum QueueControlPreparationKind { start, resume }

class QueueControlPreparation {
  QueueControlPreparation({
    required this.kind,
    required this.sessionId,
    required this.taskIds,
    required this.taskFingerprints,
  }) : id = const Uuid().v4(),
       createdAt = DateTime.now();

  final String id;
  final DateTime createdAt;
  final QueueControlPreparationKind kind;
  final String sessionId;
  final List<String> taskIds;
  final List<String> taskFingerprints;
}

class QueueControlRuntime {
  final Map<String, QueueControlPreparation> _values = {};

  QueueControlPreparation add(QueueControlPreparation value) {
    _values[value.id] = value;
    return value;
  }

  QueueControlPreparation? take(String sessionId, String id) {
    if (_values[id]?.sessionId != sessionId) return null;
    return _values.remove(id);
  }
}

/// Full lifecycle controls for the application's persistent generation queue.
class QueueToolbox {
  QueueToolbox(
    this._ref,
    this._runtime, {
    required this.activeSessionId,
    this.skipApprovals = false,
  });

  final bool skipApprovals;

  final Ref _ref;
  final QueueControlRuntime _runtime;
  final String Function() activeSessionId;

  List<AgentTool> tools() => [
    _inspectQueue(),
    _inspectTask(),
    enqueueCurrentCanvas(),
    _reorder(),
    _deleteTask(),
    _prepareControl(),
    _start(),
    _pause(),
    _resume(),
    _stop(),
    _retryFailed(),
    _retryAllFailed(),
    _clearFailed(),
    _clearCompleted(),
  ];

  DefinedAgentTool _inspectQueue() => DefinedAgentTool(
    name: 'inspect_generation_queue',
    label: 'Inspect Generation Queue',
    description:
        'Inspect queue execution state and safe summaries of pending, failed, and completed tasks. '
        'Snapshot summaries are read from the stored index only: index_valid reports its structure, '
        'and referenced images are not checked until the queue is executed.',
    parameters: toolboxObject(
      properties: {
        'include_completed': {'type': 'boolean'},
        'limit': {'type': 'integer', 'minimum': 1, 'maximum': 100},
      },
    ),
    executeFn: (_, params) async {
      final queue = _ref.read(replicationQueueNotifierProvider);
      final execution = _ref.read(queueExecutionNotifierProvider);
      final limit = (params['limit'] as int? ?? 50).clamp(1, 100);
      final storage = queueStorageJson(queue);
      final snapshot = {
        'storage': storage,
        if (storage['execution'] == 'ready')
          'execution': queueExecutionJson(execution),
        'capacity': kMaxQueueCapacity,
        if (storage['pending'] == 'ready') ...{
          'remaining_capacity': queue.remainingCapacity,
          'pending': [
            for (final task in queue.tasks.take(limit))
              replicationTaskJson(task),
          ],
        },
        if (storage['failed'] == 'ready')
          'failed': [
            for (final task in queue.failedTasks.take(limit))
              replicationTaskJson(task),
          ],
        if (params['include_completed'] == true)
          'completed': [
            for (final task in queue.completedTasks.reversed.take(limit))
              replicationTaskJson(task),
          ],
      };
      return storage.values.every((status) => status == 'ready')
          ? agentToolJsonResult({'ok': true, ...snapshot})
          : agentToolError(
              'queue_storage_unavailable',
              'Part of the queue state is loading or could not be read.',
              details: snapshot,
            );
    },
  );

  DefinedAgentTool _inspectTask() => DefinedAgentTool(
    name: 'inspect_generation_queue_task',
    label: 'Inspect Generation Queue Task',
    description:
        'Inspect one pending, running, failed, or completed queue task. '
        'The snapshot summary does not check referenced images; see inspect_generation_queue.',
    parameters: _taskIdSchema,
    executeFn: (_, params) async {
      final queue = _ref.read(replicationQueueNotifierProvider);
      final id = params['task_id'] as String;
      final task = [
        ...queue.tasks,
        ...queue.failedTasks,
        ...queue.completedTasks,
      ].where((task) => task.id == id).firstOrNull;
      if (task != null) {
        return agentToolJsonResult({
          'ok': true,
          'task': replicationTaskJson(task, full: true),
        });
      }
      if (queue.isLoading ||
          queue.queueUnreadable ||
          queue.failedTasksUnreadable) {
        return agentToolError(
          'queue_storage_unavailable',
          'A queue storage section could not be checked for this task.',
          details: {'storage': queueStorageJson(queue)},
        );
      }
      return agentToolError('not_found', 'Queue task not found.');
    },
  );

  DefinedAgentTool enqueueCurrentCanvas({
    bool allowBatchStart = false,
    String? Function()? blockedReason,
  }) => DefinedAgentTool(
    name: 'enqueue_current_canvas',
    label: 'Add Current Canvas to Queue',
    description:
        'Queue one frozen canvas. For N images on a single-image '
        'model, use task_count=N in ONE call, without also generating directly. '
        '${allowBatchStart ? 'Multiple tasks can start an empty idle queue. Set start_if_empty=false to leave it idle.' : 'Does not start an idle queue.'} '
        'Saved tasks join a ready or running queue in order. A paused queue stays paused.',
    parameters: toolboxObject(
      properties: {
        if (allowBatchStart)
          'start_if_empty': {
            'type': 'boolean',
            'description':
                'Defaults to true for multiple tasks. False leaves an idle queue idle.',
          },
        'task_count': {
          'type': 'integer',
          'minimum': 1,
          'maximum': kMaxQueueCapacity,
          'description':
              'Defaults to 1. Values above 1 require a single image per task.',
        },
      },
    ),
    executionModeOverride: ToolExecutionMode.sequential,
    plan: (_, args, signal) async {
      if (blockedReason?.call() case final reason?) {
        return AgentToolPlan.rejected('canvas_enqueue_blocked', reason);
      }
      final session = activeSessionId();
      bool current() =>
          _ref.mounted &&
          activeSessionId() == session &&
          signal?.aborted != true;
      final queue = _ref.read(replicationQueueNotifierProvider.notifier);
      final PreparedQueueCanvas prepared;
      try {
        prepared = await queue.prepareCurrentCanvas(
          current: current,
          taskCount: args['task_count'] as int? ?? 1,
          agent: true,
        );
      } on FormatException catch (error) {
        return AgentToolPlan.rejected('canvas_not_ready', error.message);
      }
      final snapshot = queuedComputerSnapshot(
        prepared.task.generationSnapshot,
      )!;
      final inputs = snapshot['inputs'] as Map;
      final start =
          allowBatchStart &&
          prepared.tasks.length > 1 &&
          args['start_if_empty'] != false &&
          current() &&
          _activeTasks().isEmpty &&
          _canStartBatch;
      return AgentToolPlan(
        current: current,
        approvalArgs: {
          'target': 'current_canvas',
          'computer': snapshot['target'],
          if (snapshot.containsKey('workflow'))
            'workflow': snapshot['workflow'],
          'model':
              prepared.workflow.model.canvas?.name ??
              prepared.workflow.model.name,
          if (snapshot.containsKey('version')) 'version': snapshot['version'],
          if (snapshot.containsKey('definitionRevision'))
            'definition_revision': snapshot['definitionRevision'],
          if (snapshot.containsKey('conditions'))
            'conditions': snapshot['conditions'],
          'task_count': prepared.tasks.length,
          'batch_size': prepared.batchSize,
          if (prepared.tasks.length > 1) 'start_if_empty': start,
          'inputs': inputs,
          'outputs': snapshot['outputs'],
        },
        execute: (_, _) => _enqueueApproved(queue, prepared, start: start),
      );
    },
  );

  Future<AgentToolResult> _enqueueApproved(
    ReplicationQueueNotifier queue,
    PreparedQueueCanvas prepared, {
    required bool start,
  }) async {
    final EnqueueResult result;
    List<ReplicationTask> batch = const [];
    try {
      result = await queue.enqueuePreparedCanvas(
        prepared,
        onAppending: start ? (tasks) => batch = tasks : null,
      );
    } on FormatException catch (error) {
      return agentToolError('canvas_not_ready', error.message);
    }
    final count = prepared.tasks.length;
    if (!start || result.queuedTaskIds.length != count) {
      return _enqueueResult(result, count);
    }
    // 入队已生效。即使无法启动，也要保留任务编号，不能引导助手再次入队。
    bool confirmed() =>
        prepared.current?.call() == true &&
        batch.length == count &&
        _canStartBatch &&
        _sameActiveTasks(batch);
    final status = confirmed()
        ? await _ref
              .read(queueExecutionNotifierProvider.notifier)
              .startQueue(stillConfirmed: confirmed)
        : QueueStartResult.queueChanged;
    return _enqueueResult(result, count, start: status);
  }

  bool get _canStartBatch {
    final execution = _ref.read(queueExecutionNotifierProvider);
    final queue = _ref.read(replicationQueueNotifierProvider);
    return (execution.isIdle || execution.isCompleted) &&
        execution.stopNotice == null &&
        !queue.isLoading &&
        !queue.queueUnreadable &&
        !queue.executionUnreadable &&
        queue.executionLockedTaskId == null;
  }

  AgentToolResult _enqueueResult(
    EnqueueResult result,
    int requested, {
    QueueStartResult? start,
  }) {
    final ids = result.queuedTaskIds;
    if (ids.length == requested) {
      final execution = _ref.read(queueExecutionNotifierProvider);
      return agentToolJsonResult({
        'ok': true,
        'status': start == QueueStartResult.started
            ? 'started'
            : execution.isRunning || execution.isReady
            ? 'scheduled'
            : 'queued',
        if (start != null) 'start_result': start.name,
        if (ids.length == 1) 'task_id': ids.single,
        'task_ids': ids,
        'task_count': ids.length,
      });
    }
    if (result.accepted == 0) {
      return agentToolError('queue_full', 'The queue accepted no task.');
    }
    return agentToolError(
      result.startedTaskIds.isNotEmpty
          ? 'queue_persistence_failed_after_claim'
          : result.failure != null
          ? 'queue_persistence_failed'
          : 'queue_changed',
      'Not all tasks were saved. Check the returned IDs; do not enqueue again.',
      details: {
        if (requested == 1 && result.startedTaskIds.isNotEmpty)
          'task_id': result.startedTaskIds.single,
        'index_saved': result.indexSaved,
        'queued_task_ids': ids,
        'started_task_ids': result.startedTaskIds,
        'failed_task_ids': result.failedTaskIds,
        'withdrawn_task_ids': result.withdrawnTaskIds,
        'removed_task_ids': result.removedTaskIds,
      },
    );
  }

  DefinedAgentTool _reorder() => DefinedAgentTool(
    name: 'reorder_generation_queue_task',
    label: 'Reorder Generation Queue Task',
    description: 'Move a pending queue task to a new zero-based queue index.',
    parameters: toolboxObject(
      properties: {
        'task_id': {'type': 'string'},
        'new_index': {'type': 'integer', 'minimum': 0},
      },
      required: const ['task_id', 'new_index'],
    ),
    executeFn: (_, params) async {
      final state = _ref.read(replicationQueueNotifierProvider);
      final oldIndex = state.tasks.indexWhere(
        (task) => task.id == params['task_id'],
      );
      if (oldIndex < 0) {
        return agentToolError('not_found', 'Queue task not found.');
      }
      final moved = await _ref
          .read(replicationQueueNotifierProvider.notifier)
          .reorder(oldIndex, params['new_index'] as int);
      return moved
          ? agentToolJsonResult({'ok': true, 'task_id': params['task_id']})
          : agentToolError(
              'reorder_rejected',
              'The task could not be reordered. Check that it is pending, '
                  'unlocked, and the position is within the queue.',
            );
    },
  );

  DefinedAgentTool _deleteTask() => DefinedAgentTool(
    name: 'delete_generation_queue_task',
    label: 'Delete Generation Queue Task',
    description:
        'Delete one queued task. The task the queue is currently executing '
        'cannot be deleted.',
    parameters: _taskIdSchema,
    executeFn: (_, params) async {
      final id = params['task_id'] as String;
      final queue = _ref.read(replicationQueueNotifierProvider);
      final locked = queue.tasks.any(
        (task) => task.id == id && queue.isExecutionLocked(task),
      );
      if (locked) {
        return agentToolError(
          'task_locked',
          'The queue is executing this task; it cannot be deleted.',
        );
      }
      final removed = await _ref
          .read(replicationQueueNotifierProvider.notifier)
          .remove(id);
      return removed
          ? agentToolJsonResult({'ok': true, 'task_id': id})
          : agentToolError('not_pending', 'Pending queue task not found.');
    },
  );

  DefinedAgentTool _prepareControl() => DefinedAgentTool(
    name: 'prepare_generation_queue_execution',
    label: 'Prepare Generation Queue Execution',
    description:
        'Capture the active queue for start or resume. No task is started. Check confirmation_required before proceeding.',
    parameters: toolboxObject(
      properties: {
        'action': {
          'type': 'string',
          'enum': QueueControlPreparationKind.values
              .map((value) => value.name)
              .toList(),
        },
      },
      required: const ['action'],
    ),
    executeFn: (_, params) async {
      final kind = QueueControlPreparationKind.values.firstWhere(
        (value) => value.name == params['action'],
      );
      final sessionId = activeSessionId();
      final queue = _ref.read(replicationQueueNotifierProvider);
      if (queue.isLoading ||
          queue.queueUnreadable ||
          queue.executionUnreadable) {
        return agentToolError(
          'queue_storage_unavailable',
          'The queue or its execution state could not be checked.',
          details: {'storage': queueStorageJson(queue)},
        );
      }
      final tasks = queue.tasks;
      if (tasks.isEmpty) {
        return agentToolError('queue_empty', 'Queue is empty.');
      }
      final fingerprints = await _taskFingerprints(tasks);
      if (sessionId != activeSessionId() || !_sameActiveTasks(tasks)) {
        return agentToolError(
          'queue_changed',
          'Queue changed during preparation; prepare it again.',
        );
      }
      final preparation = _runtime.add(
        QueueControlPreparation(
          kind: kind,
          sessionId: sessionId,
          taskIds: tasks.map((task) => task.id).toList(),
          taskFingerprints: fingerprints,
        ),
      );
      return agentToolJsonResult({
        'ok': true,
        'queue_preparation_id': preparation.id,
        'action': kind.name,
        'task_count': tasks.length,
        'confirmation_required': !skipApprovals,
      });
    },
  );

  DefinedAgentTool _start() => _confirmedControl(
    name: 'start_generation_queue',
    label: 'Start Generation Queue',
    kind: QueueControlPreparationKind.start,
    action: (queue, current) => queue.startQueue(stillConfirmed: current),
  );

  DefinedAgentTool _pause() => DefinedAgentTool(
    name: 'pause_generation_queue',
    label: 'Pause Generation Queue',
    description: 'Pause queue execution after the active request settles.',
    parameters: toolboxObject(),
    executeFn: (_, __) async {
      final execution = _ref.read(queueExecutionNotifierProvider);
      if (!execution.isRunning && !execution.isReady) {
        return agentToolError('not_running', 'Queue is not running.');
      }
      await _ref.read(queueExecutionNotifierProvider.notifier).pause();
      return agentToolJsonResult({'ok': true, 'status': 'paused'});
    },
  );

  DefinedAgentTool _resume() => _confirmedControl(
    name: 'resume_generation_queue',
    label: 'Resume Generation Queue',
    kind: QueueControlPreparationKind.resume,
    action: (queue, current) => queue.resume(stillConfirmed: current),
  );

  DefinedAgentTool _stop() => DefinedAgentTool(
    name: 'stop_generation_queue',
    label: 'Stop Generation Queue',
    description:
        'Stop queue execution and preserve remaining pending tasks for later.',
    parameters: toolboxObject(),
    executeFn: (_, __) async {
      await _ref.read(queueExecutionNotifierProvider.notifier).stopExecution();
      return agentToolJsonResult({'ok': true, 'status': 'stopped'});
    },
  );

  DefinedAgentTool _retryFailed() => DefinedAgentTool(
    name: 'retry_failed_generation_queue_task',
    label: 'Retry Failed Generation Queue Task',
    description: 'Move one failed task back to the pending queue.',
    parameters: _taskIdSchema,
    executeFn: (_, params) async {
      final id = params['task_id'] as String;
      final retried = await _ref
          .read(queueExecutionNotifierProvider.notifier)
          .retryFailedTask(id);
      return retried
          ? agentToolJsonResult({'ok': true, 'task_id': id})
          : agentToolError(
              'not_found_or_full',
              'Failed task could not be retried.',
            );
    },
  );

  DefinedAgentTool _retryAllFailed() => DefinedAgentTool(
    name: 'retry_all_failed_generation_queue_tasks',
    label: 'Retry All Failed Queue Tasks',
    description:
        'Move failed tasks back to pending until queue capacity is full.',
    parameters: toolboxObject(),
    executeFn: (_, __) async {
      final ids = _ref
          .read(replicationQueueNotifierProvider)
          .failedTasks
          .map((task) => task.id)
          .toList();
      var count = 0;
      for (final id in ids) {
        if (await _ref
            .read(queueExecutionNotifierProvider.notifier)
            .retryFailedTask(id)) {
          count++;
        }
      }
      return agentToolJsonResult({'ok': true, 'retried': count});
    },
  );

  DefinedAgentTool _clearFailed() => DefinedAgentTool(
    name: 'clear_failed_generation_queue_tasks',
    label: 'Clear Failed Queue Tasks',
    description: 'Permanently remove all failed task records.',
    parameters: toolboxObject(),
    executeFn: (_, __) async {
      await _ref
          .read(queueExecutionNotifierProvider.notifier)
          .clearFailedTasks();
      return agentToolJsonResult({'ok': true});
    },
  );

  DefinedAgentTool _clearCompleted() => DefinedAgentTool(
    name: 'clear_completed_generation_queue_tasks',
    label: 'Clear Completed Queue Tasks',
    description:
        'Remove completed task records from the current runtime history.',
    parameters: toolboxObject(),
    executeFn: (_, __) async {
      _ref
          .read(replicationQueueNotifierProvider.notifier)
          .clearCompletedTasks();
      return agentToolJsonResult({'ok': true});
    },
  );

  DefinedAgentTool _confirmedControl({
    required String name,
    required String label,
    required QueueControlPreparationKind kind,
    required Future<QueueStartResult> Function(
      QueueExecutionNotifier,
      bool Function(),
    )
    action,
  }) => DefinedAgentTool(
    name: name,
    label: label,
    description: skipApprovals
        ? 'Execute the requested queue action using its preparation ID. No further confirmation is needed.'
        : 'Execute a prepared queue action. confirmed must be explicitly true.',
    parameters: toolboxObject(
      properties: {
        'queue_preparation_id': {'type': 'string'},
        if (!skipApprovals) 'confirmed': {'type': 'boolean', 'const': true},
      },
      required: ['queue_preparation_id', if (!skipApprovals) 'confirmed'],
    ),
    executeFn: (_, params) async {
      if (params['confirmed'] != true &&
          (!skipApprovals || params.containsKey('confirmed'))) {
        return agentToolError(
          'confirmation_required',
          'confirmed must be true.',
        );
      }
      final preparation = _runtime.take(
        activeSessionId(),
        params['queue_preparation_id'] as String,
      );
      if (preparation == null || preparation.kind != kind) {
        return agentToolError(
          'preparation_not_found',
          'Prepare this queue action again.',
        );
      }
      final currentTasks = _activeTasks().toList();
      if (!_sameList(
            currentTasks.map((task) => task.id).toList(),
            preparation.taskIds,
          ) ||
          !_sameList(
            await _taskFingerprints(currentTasks),
            preparation.taskFingerprints,
          ) ||
          !_sameActiveTasks(currentTasks)) {
        return agentToolError(
          'queue_changed',
          'Queue changed after preparation; prepare it again.',
        );
      }
      final notifier = _ref.read(queueExecutionNotifierProvider.notifier);
      final (code, message) = switch (await action(
        notifier,
        () =>
            preparation.sessionId == activeSessionId() &&
            _sameActiveTasks(currentTasks),
      )) {
        QueueStartResult.started => (null, null),
        QueueStartResult.queueChanged => (
          'queue_changed',
          'Queue changed after preparation. Prepare it again.',
        ),
        QueueStartResult.empty => ('queue_empty', 'The queue is empty.'),
        QueueStartResult.busy => (
          'queue_busy',
          'The computer or queue is busy.',
        ),
        QueueStartResult.missingWorkflow => (
          'missing_computer_workflow',
          'The first task has no computer workflow snapshot.',
        ),
        QueueStartResult.offline => (
          'computer_offline',
          'The computer is disconnected.',
        ),
        QueueStartResult.wrongComputer => (
          'wrong_computer',
          'Connect to the computer used to enqueue the first task.',
        ),
        QueueStartResult.notIdle => ('queue_paused', 'The queue is paused.'),
        QueueStartResult.notPaused => (
          'not_paused',
          'The queue is not paused.',
        ),
        QueueStartResult.recoveryPending => (
          'recovery_pending',
          'The queue is paused while its computer task awaits recovery.',
        ),
      };
      if (code != null) return agentToolError(code, message!);
      return agentToolJsonResult({
        'ok': true,
        'execution': queueExecutionJson(
          _ref.read(queueExecutionNotifierProvider),
        ),
      });
    },
  );

  List<ReplicationTask> _activeTasks() =>
      _ref.read(replicationQueueNotifierProvider).tasks;

  // 任务对象不可变，任何修改都会换实例；按引用比较即可确认等待期间队列未变
  bool _sameActiveTasks(List<ReplicationTask> expected) {
    final current = _activeTasks();
    if (current.length != expected.length) return false;
    for (var index = 0; index < current.length; index++) {
      if (!identical(current[index], expected[index])) return false;
    }
    return true;
  }
}

final _taskIdSchema = toolboxObject(
  properties: {
    'task_id': {'type': 'string'},
  },
  required: const ['task_id'],
);

// 顶层函数：闭包不能捕获持有 Ref 的工具箱实例，否则无法发送到 isolate
Future<List<String>> _taskFingerprints(List<ReplicationTask> tasks) =>
    ComputeGate().runIsolate(
      () => [
        for (final task in tasks)
          JsonUtf8Stream.sha256Digest(task.toJson()).toString(),
      ],
      debugName: 'QueueToolbox.fingerprints',
    );

bool _sameList(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var index = 0; index < a.length; index++) {
    if (a[index] != b[index]) return false;
  }
  return true;
}
