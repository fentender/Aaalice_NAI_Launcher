import '../generation/providers/generation/local_generation_controller.dart';
import 'model_catalog.dart';
import 'model_selection.dart';
import 'workflow_definition.dart';

typedef SuggestedModel = ({ShowroomModel model, String reason, String? sample});

sealed class ModelLookupResult {
  const ModelLookupResult();
}

final class ModelLookupMatched extends ModelLookupResult {
  const ModelLookupMatched(this.model);
  final ShowroomModel model;
}

final class ModelLookupAmbiguous extends ModelLookupResult {
  const ModelLookupAmbiguous(this.candidates);
  final List<ShowroomModel> candidates;
}

final class ModelLookupNotFound extends ModelLookupResult {
  const ModelLookupNotFound(this.candidates);
  final List<ShowroomModel> candidates;
}

/// 只把当前操作可用的公开资料交给助手。候选的资源键和耗时始终取自本机目录。
class ModelOptions {
  ModelOptions(
    LocalGenerationController pc,
    this.operation, {
    bool localAllowed = true,
  }) {
    if (localAllowed && pc.connected) {
      for (final entry in pc.canvasChoices.entries) {
        final workflow = matchWorkflow(pc.models, entry.key, operation);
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
  final String operation;
  final models = <String, ShowroomModel>{};

  static List<String> aliasesOf(ShowroomModel model) {
    final result = <String>[];
    final alias = model.profile['alias'];
    if (alias is String && alias.trim().isNotEmpty) {
      result.add(alias.trim());
    }
    final aliases = model.profile['aliases'];
    if (aliases is List) {
      for (final item in aliases) {
        if (item is String && item.trim().isNotEmpty) {
          result.add(item.trim());
        }
      }
    }
    return result;
  }

  static String _normalizeKey(String raw) =>
      raw.trim().toLowerCase().replaceAll(RegExp(r'[\s_\-./]+'), '');

  static Map<String, Object?> candidateSummary(ShowroomModel m) {
    final aliases = aliasesOf(m);
    return {
      'id': m.id,
      'name': m.name,
      if (aliases.isNotEmpty) 'aliases': aliases,
      if (m.family.isNotEmpty) 'family': m.family,
      if (m.operations.isNotEmpty) 'operations': m.operations.toList(),
    };
  }

  /// 按目录真实 ID、名称、别名匹配；出现歧义时明确返回候选，绝不猜测。
  ModelLookupResult find(String rawQuery) {
    final trimmed = rawQuery.trim();
    if (trimmed.isEmpty) {
      return ModelLookupNotFound(models.values.toList());
    }
    if (models[trimmed] case final exact?) {
      return ModelLookupMatched(exact);
    }
    final lower = trimmed.toLowerCase();
    final compact = _normalizeKey(trimmed);

    List<ShowroomModel> whereMatch(bool Function(ShowroomModel) test) => [
      for (final model in models.values)
        if (test(model)) model,
    ];

    final idIgnoreCase = whereMatch((m) => m.id.toLowerCase() == lower);
    if (idIgnoreCase.length == 1) return ModelLookupMatched(idIgnoreCase.first);
    if (idIgnoreCase.length > 1) return ModelLookupAmbiguous(idIgnoreCase);

    final exactName = whereMatch((m) => m.name.trim().toLowerCase() == lower);
    if (exactName.length == 1) return ModelLookupMatched(exactName.first);
    if (exactName.length > 1) return ModelLookupAmbiguous(exactName);

    final exactAlias = whereMatch(
      (m) => aliasesOf(m).any((a) => a.toLowerCase() == lower),
    );
    if (exactAlias.length == 1) return ModelLookupMatched(exactAlias.first);
    if (exactAlias.length > 1) return ModelLookupAmbiguous(exactAlias);

    final normalizedMatches = whereMatch((m) {
      final keys = [m.id, m.name, ...aliasesOf(m)];
      return keys.any((k) {
        final kLower = k.toLowerCase();
        if (kLower.contains(lower)) return true;
        return compact.isNotEmpty && _normalizeKey(k).contains(compact);
      });
    });
    if (normalizedMatches.length == 1) {
      return ModelLookupMatched(normalizedMatches.first);
    }
    if (normalizedMatches.length > 1) {
      return ModelLookupAmbiguous(normalizedMatches);
    }
    return ModelLookupNotFound(models.values.toList());
  }

  List<Map<String, Object?>> describe({String? query}) {
    final trimmed = query?.trim().toLowerCase() ?? '';
    final list = trimmed.isEmpty
        ? models.values
        : models.values.where(
            (m) =>
                m.id.toLowerCase().contains(trimmed) ||
                aliasesOf(m).any((a) => a.toLowerCase().contains(trimmed)) ||
                m.matches(trimmed),
          );
    return [
      for (final m in list)
        {
          'id': m.id,
          'name': m.name,
          if (aliasesOf(m).isNotEmpty) 'aliases': aliasesOf(m),
          if (m.profile.isNotEmpty) 'profile': m.profile,
          if (m.operations.isNotEmpty) 'operations': m.operations.toList(),
          if (matchWorkflow(m.workflows, m.id, operation) case final workflow?)
            'writable_prompts': WorkflowDefinition.fromModel(
              workflow,
            ).agentPromptBindings.keys.toList(),
          if (m.averageMs != null) 'average_ms': m.averageMs,
          if (m.samples.isNotEmpty)
            'themes': [for (final s in m.samples) s['theme']],
        },
    ];
  }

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
      }
    }
    return result;
  }
}
