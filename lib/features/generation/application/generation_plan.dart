import '../../../infrastructure/gateway/local_image_api.dart';
import '../../../infrastructure/gateway/local_composition.dart';
import '../../model_catalog/workflow_definition.dart';
import '../providers/generation/local_generation_controller.dart';
import '../providers/generation/local_workflow_draft.dart';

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
  LocalConditions conditions(LocalConditions base) {
    final indices = references;
    if (indices != null &&
        (indices.toSet().length != indices.length ||
            indices.any((i) => i < 1 || i > base.references.length))) {
      throw const FormatException('参考图编号无效');
    }
    return LocalConditions(
      references: indices == null
          ? base.references
          : [for (final i in indices) base.references[i - 1]],
      loras: loras ?? base.loras,
      upscaler: base.upscaler,
      upscaleInputs: base.upscaleInputs,
    );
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
    batches = count == null
        ? List.unmodifiable([actual])
        : splitImageCount(
            count,
            (size) => writable
                ? WorkflowDefinition.acceptsValue(field, size)
                : size == actual,
          );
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
