import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../shared/concurrency/abort_signal.dart';
import '../../generation/application/generation_plan.dart';
import '../../generation/data/models/image/image_params.dart';
import '../../generation/providers/generation/local_generation_controller.dart';
import '../data/computer_queue_snapshot.dart';
import '../data/models/queue/replication_task.dart';
import '../providers/queue_execution_provider.dart';
import '../providers/replication_queue_provider.dart';

final generationDispatchProvider = Provider(GenerationDispatch.new);

typedef GenerationReceipt = ({EnqueueResult result, bool scheduled});

enum GenerationDispatchStage { admission, capabilityCheck, queueSave }

final class GenerationDispatchRejection extends FormatException {
  const GenerationDispatchRejection(
    super.message,
    this.stage, {
    this.code = 'dispatch_rejected',
  });

  final GenerationDispatchStage stage;
  final String code;
}

/// 串行化接收，不等待出图。执行、重试和恢复只归原执行器负责。
final class GenerationDispatch {
  GenerationDispatch(this._ref);
  final Ref _ref;
  Future<void> _tail = Future.value();

  Future<GenerationReceipt> submit(
    List<GenerationPlan> plans, {
    required bool agent,
    bool Function()? current,
    AbortSignal? signal,
    bool defer = false,
  }) {
    final frozen = List<GenerationPlan>.unmodifiable(plans);
    final operation = _tail.then(
      (_) => _accept(frozen, agent, current, signal, defer),
    );
    _tail = operation.then<void>((_) {}, onError: (Object _) {});
    return operation;
  }

  Future<GenerationReceipt> _accept(
    List<GenerationPlan> plans,
    bool agent,
    bool Function()? current,
    AbortSignal? signal,
    bool defer,
  ) async {
    var stage = GenerationDispatchStage.admission;
    void validateAdmission() {
      if (signal?.aborted == true) {
        throw GenerationDispatchRejection(
          '生成请求已取消',
          stage,
          code: 'generation_cancelled',
        );
      }
      if (!_ref.mounted || current?.call() == false) {
        throw const FormatException('生成目标已变更');
      }
    }

    final count = plans.fold(0, (n, plan) => n + plan.batches.length);
    List<ReplicationTask> saved = const [];
    final EnqueueResult result;
    try {
      validateAdmission();
      final computer = _ref.read(localGenerationProvider);
      final queue = _ref.read(replicationQueueNotifierProvider.notifier);
      void validate() {
        validateAdmission();
        for (final plan in plans) {
          if (agent != plan.agent) throw const FormatException('生成权限来源不匹配');
          computer.checkWorkflow(plan.workflow);
        }
      }

      validate();
      if (count >
          _ref.read(replicationQueueNotifierProvider).remainingCapacity) {
        throw const FormatException('剩余任务容量不足，未提交本组生成');
      }
      final published = [
        for (final plan in plans)
          if (agent && plan.workflow.model.operationVersion != null)
            (plan.workflow, plan.request.conditions),
      ];
      if (published.isNotEmpty) {
        stage = GenerationDispatchStage.capabilityCheck;
        await computer.confirmPublishedWorkflows(published, agent: true);
        validate();
      }
      stage = GenerationDispatchStage.queueSave;
      final tasks = [for (final plan in plans) ..._tasks(plan)];
      result = await queue.addGeneration(
        tasks,
        validate: validate,
        onAppending: (items) => saved = items,
      );
    } on GenerationDispatchRejection {
      rethrow;
    } on FormatException catch (error, stack) {
      Error.throwWithStackTrace(
        GenerationDispatchRejection(error.message, stage),
        stack,
      );
    }

    var scheduled = false;
    if (result.indexSaved &&
        result.queuedTaskIds.length == count &&
        _ref.mounted) {
      final execution = _ref.read(queueExecutionNotifierProvider);
      scheduled =
          execution.isRunning ||
          execution.isReady ||
          !defer &&
              _ref
                  .read(queueExecutionNotifierProvider.notifier)
                  .scheduleGeneration(saved);
    }
    return (result: result, scheduled: scheduled);
  }

  Iterable<ReplicationTask> _tasks(GenerationPlan plan) sync* {
    final workflow = plan.workflow;
    final snapshots = <Object, Map<String, dynamic>>{};
    for (final request in plan.requests) {
      final snapshot = snapshots.putIfAbsent(
        request,
        () => encodeComputerQueueSnapshot(
          request,
          workflow.pairing,
          ImageParams(
            prompt: plan.positive,
            negativePrompt: plan.negative,
          ).toJson(),
          workflow.model.canvas?.bindings,
          definitionRevision: workflow.revision,
          agent: plan.agent,
          origin: plan.origin?.toJson(),
        ),
      );
      yield ReplicationTask.create(
        prompt: plan.positive,
        negativePrompt: plan.negative,
        applyNegativePrompt: true,
        source: ReplicationTaskSource.local,
        generationSnapshot: snapshot,
      );
    }
  }
}
