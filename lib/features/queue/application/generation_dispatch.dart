import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../generation/application/generation_plan.dart';
import '../../generation/data/models/image/image_params.dart';
import '../../generation/providers/generation/local_generation_controller.dart';
import '../data/computer_queue_snapshot.dart';
import '../data/models/queue/replication_task.dart';
import '../providers/queue_execution_provider.dart';
import '../providers/replication_queue_provider.dart';

final generationDispatchProvider = Provider(GenerationDispatch.new);

typedef GenerationReceipt = ({EnqueueResult result, bool scheduled});

/// 串行化接收，不等待出图。执行、重试和恢复只归原执行器负责。
final class GenerationDispatch {
  GenerationDispatch(this._ref);
  final Ref _ref;
  Future<void> _tail = Future.value();

  Future<GenerationReceipt> submit(
    List<GenerationPlan> plans, {
    required bool agent,
    required bool Function() current,
    bool defer = false,
  }) {
    final frozen = List<GenerationPlan>.unmodifiable(plans);
    final operation = _tail.then((_) => _accept(frozen, agent, current, defer));
    _tail = operation.then<void>((_) {}, onError: (Object _) {});
    return operation;
  }

  Future<GenerationReceipt> _accept(
    List<GenerationPlan> plans,
    bool agent,
    bool Function() current,
    bool defer,
  ) async {
    final computer = _ref.read(localGenerationProvider);
    final queue = _ref.read(replicationQueueNotifierProvider.notifier);
    void validate() {
      if (!_ref.mounted || !current()) {
        throw const FormatException('生成目标已变更或请求已取消');
      }
      for (final plan in plans) {
        if (agent != plan.agent) throw const FormatException('生成权限来源不匹配');
        computer.checkWorkflow(plan.workflow);
      }
    }

    validate();
    final count = plans.fold(0, (n, plan) => n + plan.batches.length);
    if (count > _ref.read(replicationQueueNotifierProvider).remainingCapacity) {
      throw const FormatException('剩余任务容量不足，未提交本组生成');
    }
    final tasks = <ReplicationTask>[];
    final checked = <Object>{};
    for (final plan in plans) {
      final workflow = plan.workflow;
      if (agent &&
          workflow.model.operationVersion != null &&
          checked.add((
            workflow.revision,
            workflow.model.id,
            plan.request.conditions,
          ))) {
        await computer.confirmPublishedWorkflow(
          workflow,
          conditions: plan.request.conditions,
          agent: agent,
        );
        validate();
      }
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
            agent: agent,
            origin: plan.origin?.toJson(),
          ),
        );
        tasks.add(
          ReplicationTask.create(
            prompt: plan.positive,
            negativePrompt: plan.negative,
            applyNegativePrompt: true,
            source: ReplicationTaskSource.local,
            generationSnapshot: snapshot,
          ),
        );
      }
    }
    List<ReplicationTask> saved = const [];
    final result = await queue.addGeneration(
      tasks,
      validate: validate,
      onAppending: (items) => saved = items,
    );
    final scheduled =
        !defer &&
        result.indexSaved &&
        result.queuedTaskIds.length == tasks.length &&
        _ref.mounted &&
        current() &&
        saved.isNotEmpty &&
        _ref
            .read(queueExecutionNotifierProvider.notifier)
            .scheduleGeneration(saved);
    return (result: result, scheduled: scheduled);
  }
}
