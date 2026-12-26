import 'dart:async';
import '../../../../infrastructure/gateway/local_composition.dart';

import '../../../agent/agent_chat/services/defined_agent_tool.dart';
import '../../../agent/agent_chat/services/toolbox_json.dart';
import '../../../generation/application/generation_plan.dart';
import '../../../prompt/domain/studio_draft.dart';
import '../../../queue/application/generation_dispatch.dart';

/// 工具边界只解析意图和回执，既不决定原生批次，也不修改目标。
final class GenerationTarget {
  const GenerationTarget(this.dispatch, this.prepare);
  final GenerationDispatch dispatch;
  final FutureOr<GenerationPlan> Function(GenerationIntent) prepare;
  static const _count = {'type': 'integer', 'minimum': 1, 'maximum': 50};
  static final schema = toolboxObject(
    properties: {
      'count': _count,
      'defer': {
        'type': 'boolean',
        'description':
            'True only when explicitly asked to save tasks without starting.',
      },
      'plans': {
        'type': 'array',
        'minItems': 1,
        'maxItems': 50,
        'items': toolboxObject(
          properties: {
            'count': _count,
            'positive': {'type': 'string'},
            'negative': {'type': 'string'},
            'model': {'type': 'string'},
            'mode': {'type': 'string'},
            'ratio': {'type': 'string'},
            'values': {
              'type': 'object',
              'description': 'Allowed scalar values only; never batch_size.',
            },
            'loras': {
              'type': 'array',
              'items': toolboxObject(
                properties: {
                  'id': {'type': 'string'},
                  'strength_model': {'type': 'number'},
                  'strength_clip': {'type': 'number'},
                },
                required: ['id', 'strength_model'],
              ),
            },
            'references': {
              'type': 'array',
              'description':
                  'One-based indices from target composition references, in order. Does not replace a source image or mask.',
              'items': {'type': 'integer', 'minimum': 1},
            },
          },
        ),
      },
    },
  );

  GenerationIntent _intent(Map row, {required bool variant}) {
    final raw = row['values'] as Map? ?? const {};
    if (raw.containsKey('batch_size') ||
        raw.values.any((v) => v is! String && v is! num && v is! bool)) {
      throw const FormatException('请通过 count 指定数量，values 只允许可编辑标量');
    }
    return GenerationIntent(
      count: row['count'] as int? ?? (variant ? 1 : null),
      positive: row['positive'] as String?,
      negative: row['negative'] as String?,
      model: row['model'] as String?,
      mode: row['mode'] as String?,
      ratio: row['ratio'] as String?,
      loras: (row['loras'] as List?)
          ?.map(
            (item) => LocalLora(
              item['id'] as String,
              item['strength_model'] as num,
              item['strength_clip'] as num?,
            ),
          )
          .toList(),
      references: (row['references'] as List?)?.cast<int>(),
      values: Map<String, Object>.from(raw),
    );
  }

  Future<AgentToolPlan> plan(
    Map<String, dynamic> args, {
    required bool Function() available,
    required void Function() claim,
  }) async {
    final rows = args['plans'] as List?;
    final defer = args['defer'] == true;
    if (rows != null &&
        (args.containsKey('count') || rows.isEmpty || rows.length > 50)) {
      return AgentToolPlan.rejected(
        'invalid_plans',
        'Use count or 1–50 separate plans, not both.',
      );
    }
    final List<GenerationPlan> plans;
    try {
      plans = [];
      for (final row in rows ?? [args]) {
        if (!available()) {
          return AgentToolPlan.rejected(
            'target_changed',
            'The target changed.',
          );
        }
        plans.add(await prepare(_intent(row as Map, variant: rows != null)));
      }
    } on LockedTermsException catch (error) {
      return AgentToolPlan.rejected(
        'locked_terms_violation',
        error.violation.describe(),
      );
    } on FormatException catch (error) {
      return AgentToolPlan.rejected('invalid_plan', error.message);
    }
    final batches = plans.expand((p) => p.batches).toList();
    final images = batches.fold(0, (n, size) => n + size);
    return AgentToolPlan(
      current: available,
      schedulesGeneration: true,
      approvalArgs: {
        'image_count': images,
        'task_count': batches.length,
        'batches': batches,
        if (defer) 'defer': true,
        'plans': [
          for (final p in plans)
            {
              'model': p.workflow.model.canvas?.model ?? p.workflow.model.id,
              'positive': p.positive,
              'negative': p.negative,
              'batches': p.batches,
              if (p.origin != null) 'image': p.origin!.id,
              if (p.request.conditions.loras.isNotEmpty)
                'loras': [
                  for (final l in p.request.conditions.loras) l.toRequestJson(),
                ],
              if (p.request.conditions.references.isNotEmpty)
                'references': [
                  for (final r in p.request.conditions.references) r.id,
                ],
              'inputs': {
                for (final entry in p.request.inputs.entries)
                  if (entry.key != 'batch_size' &&
                      (entry.value is num ||
                          entry.value is bool ||
                          entry.value is String))
                    entry.key: entry.value,
              },
              'outputs': p.request.outputs,
            },
        ],
      },
      requiresApproval: defer || batches.length > 1,
      execute: (signal, _) async {
        if (!available()) {
          return agentToolError('target_changed', 'The target changed.');
        }
        // 审批在编辑基线上完成，领用后只提交已确认的快照。
        claim();
        try {
          final receipt = await dispatch.submit(
            plans,
            agent: true,
            defer: defer,
            signal: signal,
          );
          final result = receipt.result;
          if (!result.indexSaved ||
              result.queuedTaskIds.length != batches.length) {
            return agentToolError(
              'dispatch_incomplete',
              'Not fully saved. Do not resubmit.',
              details: {
                'index_saved': result.indexSaved,
                'queued_task_ids': result.queuedTaskIds,
                'started_task_ids': result.startedTaskIds,
                'failed_task_ids': result.failedTaskIds,
                'withdrawn_task_ids': result.withdrawnTaskIds,
                'removed_task_ids': result.removedTaskIds,
              },
            );
          }
          return agentToolJsonResult({
            'ok': true,
            'status': receipt.scheduled ? 'scheduled' : 'queued',
            'image_count': images,
            'task_ids': result.queuedTaskIds,
            'batches': batches,
          });
        } on GenerationDispatchRejection catch (error) {
          return agentToolError(
            error.code,
            error.message,
            details: {'stage': error.stage.name},
          );
        }
      },
    );
  }
}
