import '../generation/providers/generation/local_generation_controller.dart';
import 'model_catalog.dart';
import 'model_selection.dart';

typedef SuggestedModel = ({ShowroomModel model, String reason, String? sample});

/// 只把当前操作可用的公开资料交给助手。候选的资源键和耗时始终取自本机目录。
class ModelOptions {
  ModelOptions(
    LocalGenerationController pc,
    String operation, {
    bool localAllowed = true,
  }) {
    if (localAllowed && pc.connected) {
      for (final entry in pc.canvasChoices.entries) {
        final workflow = matchWorkflow(pc, entry.key, operation);
        if (workflow == null || !workflow.agentRunnable) {
          continue;
        }
        models[entry.key] = ShowroomModel(
          entry.key,
          entry.value,
          pc.showcase(entry.key),
          pc.models,
        );
      }
    }
  }
  final models = <String, ShowroomModel>{};

  List<Map<String, Object?>> describe() => [
    for (final m in models.values)
      {
        'id': m.id,
        'name': m.name,
        if (m.profile.isNotEmpty) 'profile': m.profile,
        if (m.operations.isNotEmpty) 'operations': m.operations.toList(),
        if (m.averageMs != null) 'average_ms': m.averageMs,
        if (m.samples.isNotEmpty)
          'themes': [for (final s in m.samples) s['theme']],
      },
  ];

  List<SuggestedModel> resolve(List items) {
    final seen = <String>{};
    final result = <SuggestedModel>[];
    for (final item in items) {
      if (item case {'id': final String id, 'reason': final String reason}) {
        final model = models[id];
        if (model == null || reason.trim().isEmpty || !seen.add(id)) continue;
        final sample =
            model.samples
                .where((s) => s['theme'] == item['theme'])
                .firstOrNull ??
            model.samples.firstOrNull;
        result.add((
          model: model,
          reason: reason.trim(),
          sample: sample?['thumbnail'] as String?,
        ));
        if (result.length == 3) break;
      }
    }
    return result;
  }
}
