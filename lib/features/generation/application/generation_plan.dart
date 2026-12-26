import '../../../infrastructure/gateway/local_image_api.dart';
import '../../../infrastructure/gateway/local_composition.dart';
import '../../model_catalog/workflow_definition.dart';
import '../providers/generation/local_generation_controller.dart';
import '../providers/generation/local_workflow_draft.dart';
import 'generation_parameter_rejection.dart';

/// 一套独立的创作意图。未指定的字段由目标从同一编辑基线解析。
final class GenerationIntent {
  const GenerationIntent({
    this.count,
    this.positive,
    this.negative,
    this.model,
    this.mode,
    this.ratio,
    this.values = const {},
    this.loras,
    this.references,
  });
  final int? count;
  final String? positive, negative, model, mode, ratio;
  final Map<String, Object> values;
  final List<LocalLora>? loras;
  final List<int>? references;

  /// 只允许选取目标已有的素材，不接受任意路径或未绑定的资源编号。
  LocalConditions conditions(
    LocalConditions base, {
    LocalImageModel? agentModel,
  }) {
    final indices = references;
    if (indices != null &&
        (indices.toSet().length != indices.length ||
            indices.any((i) => i < 1 || i > base.references.length))) {
      if (agentModel != null) {
        throw GenerationParameterRejection(
          agentModel,
          'references',
          '参考图编号必须唯一且来自当前目标',
          constraints: {'min': 1, 'max': base.references.length},
        );
      }
      throw const FormatException('参考图编号无效');
    }
    final result = LocalConditions(
      references: indices == null
          ? base.references
          : [for (final i in indices) base.references[i - 1]],
      loras: loras ?? base.loras,
      upscaler: base.upscaler,
      upscaleInputs: base.upscaleInputs,
    );
    if (agentModel != null && (loras != null || references != null)) {
      final capability = agentModel.composition;
      if (result.conflict(capability, agent: true) case final conflict?) {
        throw GenerationParameterRejection(
          agentModel,
          loras != null && references != null
              ? 'composition'
              : loras != null
              ? 'loras'
              : 'references',
          conflict,
          constraints: {
            'reference_limit': capability?.referenceLimit ?? 0,
            'lora_limit': capability?.loraLimit ?? 0,
            if (capability != null) ...{
              'loras': [
                for (final option in capability.loras.values)
                  if (option.agent) option.definition,
              ],
              'combinations': [
                for (final combination in capability.combinations)
                  combination.toJson(),
              ],
            },
          },
        );
      }
    }
    return result;
  }

  void checkPromptBindings(WorkflowDefinition definition) {
    final writable = definition.agentPromptBindings;
    for (final (field, value) in [
      ('positive', positive),
      ('negative', negative),
    ]) {
      if (value != null && !writable.containsKey(field)) {
        throw GenerationParameterRejection(
          definition.model,
          field,
          '当前操作不支持智能体写入该提示词',
          code: 'unsupported_parameter',
          constraints: {
            'writable': false,
            'writable_prompts': writable.keys.toList(),
          },
        );
      }
    }
  }
}

/// 目标已经解析完提示词、媒体和模型。分批只改变获准写入的批次字段。
final class GenerationPlan {
  GenerationPlan({
    required this.workflow,
    required this.request,
    required this.positive,
    required this.negative,
    this.origin,
    required this.agent,
    required bool locked,
    int? count,
  }) {
    final definition = WorkflowDefinition.fromModel(workflow.model);
    final field = definition.inputs['batch_size'];
    final actual = request.inputs['batch_size'] ?? field?['default'] ?? 1;
    if (actual is! int || actual < 1) throw const FormatException('模型批次无效');
    final writable =
        field != null &&
        !locked &&
        (agent
            ? definition.canAgentWrite('batch_size')
            : definition.canManualWrite('batch_size'));
    bool accepts(int size) => writable
        ? WorkflowDefinition.acceptsValue(field, size)
        : size == actual;
    try {
      batches = count == null
          ? List.unmodifiable([actual])
          : splitImageCount(count, accepts);
    } on FormatException catch (error) {
      if (!agent || locked) rethrow;
      throw GenerationParameterRejection(
        workflow.model,
        'count',
        error.message,
        constraints: {
          'batch_sizes': [
            for (var size = 1; size <= 50; size++)
              if (accepts(size)) size,
          ],
        },
      );
    }
    _writeBatch = writable && count != null;
  }
  final bool agent;
  final ComputerWorkflowTarget workflow;
  final LocalWorkflowRequest request;
  final String positive, negative;
  final LocalImageOrigin? origin;
  late final List<int> batches;
  late final bool _writeBatch;

  Iterable<LocalWorkflowRequest> get requests sync* {
    final cache = <int, LocalWorkflowRequest>{};
    for (final size in batches) {
      yield !_writeBatch || request.inputs['batch_size'] == size
          ? request
          : cache.putIfAbsent(size, () => request.withBatchSize(size));
    }
  }
}

/// 优先最少的请求数，同样次数时大批次在前。不能贪心：只支持 3、4 时，6 必须拆为 3+3。
List<int> splitImageCount(int total, bool Function(int) accepts) {
  if (total < 1 || total > 50) throw const FormatException('每套方案的张数应为 1–50');
  final sizes = [
    for (var i = total; i > 0; i--)
      if (accepts(i)) i,
  ];
  final best = List<List<int>?>.filled(total + 1, null)..[0] = const [];
  for (var n = 1; n <= total; n++) {
    for (final size in sizes) {
      if (size > n) continue;
      final rest = best[n - size];
      if (rest != null &&
          (best[n] == null || rest.length + 1 < best[n]!.length)) {
        best[n] = [size, ...rest];
      }
    }
  }
  final result = best.last;
  if (result == null) throw const FormatException('当前模型或锁定批次无法精确生成指定张数');
  return List.unmodifiable(result);
}
