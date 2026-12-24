import '../../infrastructure/gateway/local_image_api.dart';
import '../creation/domain/creation_parameters.dart';

/// 已指定的工作流仍可用时沿用它，否则保留全部候选，不能擅自选择另一版本。
List<LocalImageModel> workflowChoices(
  Iterable<LocalImageModel> models,
  String id,
  String operation, {
  String? preferred,
}) {
  final choices = <LocalImageModel>[];
  for (final workflow in models) {
    if (workflow.canvas?.model != id ||
        workflow.canvas?.operation != operation) {
      continue;
    }
    if (workflow.id == preferred) return [workflow];
    choices.add(workflow);
  }
  return choices;
}

LocalImageModel? matchWorkflow(
  Iterable<LocalImageModel> models,
  String id,
  String operation, {
  String? preferred,
}) => workflowChoices(models, id, operation, preferred: preferred).singleOrNull;

/// Agent 切换模型请求。`explicitLocked` 仅包含用户本轮明确要求覆盖的锁字段；
/// `tier`/`aspect`/`patch` 表示 Agent 在本轮显式传入的目标参数，不兼容时必须拒绝并请求用户确认。
class ModelSwitchRequest {
  const ModelSwitchRequest({
    required this.modelId,
    this.tier,
    this.aspect,
    this.patch = const {},
    this.explicitLocked = const {},
  });

  final String modelId;
  final String? tier;
  final String? aspect;
  final Map<String, Object> patch;
  final Set<String> explicitLocked;
}

class ModelSwitchOutcome {
  const ModelSwitchOutcome._({
    required this.ok,
    this.code,
    this.message,
    this.details = const {},
    this.parameters,
    this.autoAdjusted = const [],
    this.modelId,
    this.workflowId,
  });

  factory ModelSwitchOutcome.ok({
    CreationParameters? parameters,
    List<Map<String, Object?>> autoAdjusted = const [],
    String? modelId,
    String? workflowId,
  }) => ModelSwitchOutcome._(
    ok: true,
    parameters: parameters,
    autoAdjusted: autoAdjusted,
    modelId: modelId,
    workflowId: workflowId,
  );

  factory ModelSwitchOutcome.error(
    String code,
    String message, {
    Map<String, Object?> details = const {},
  }) => ModelSwitchOutcome._(
    ok: false,
    code: code,
    message: message,
    details: details,
  );

  final bool ok;
  final String? code;
  final String? message;
  final Map<String, Object?> details;
  final CreationParameters? parameters;
  final List<Map<String, Object?>> autoAdjusted;
  final String? modelId;
  final String? workflowId;
}

/// 先在目标的合法值域内计算迁移结果，确认前不改任一侧草稿。
class ModelChange {
  ModelChange(this.parameters, this.conflicts, this.blocked);
  final CreationParameters parameters;
  final Set<String> conflicts;
  final bool blocked;

  static Object? _parameterValue(CreationParameters? p, String key) {
    if (p == null) return null;
    return switch (key) {
      'mode' => p.mode,
      'seed' => p.values[p.definition.seedField],
      'ratio' =>
        p.ratio ??
            (p.width != null && p.height != null
                ? '${p.width}x${p.height}'
                : null),
      _ => p.values[key],
    };
  }

  static Map<String, Object?> _fieldConstraints(
    CreationParameters target,
    String key,
  ) {
    if (key == 'mode') {
      return {'allowed_modes': target.modes.keys.toList()};
    }
    if (key == 'ratio') {
      return {
        'fixed_size': target.fixedSize,
        if (!target.fixedSize) 'allowed_ratios': target.sizes.keys.toList(),
      };
    }
    final id = key == 'seed' ? target.definition.seedField : key;
    final field = target.parameterFields[id];
    if (field == null) return {'supported': false};
    return {
      if (field['type'] != null) 'type': field['type'],
      if (field['choices'] != null) 'choices': field['choices'],
      if (field['min'] != null) 'min': field['min'],
      if (field['max'] != null) 'max': field['max'],
      if (field['step'] != null) 'step': field['step'],
      if (field['default'] != null) 'default': field['default'],
    };
  }

  /// Agent 专用的兼容性裁决：
  /// - 不兼容且未锁定、且本轮未显式指定的旧参数：自动采用目标模型推荐/默认值，并在 `autoAdjusted` 中报告。
  /// - 不兼容但已锁定（未在 `explicitLocked` 中点名），或本轮显式指定了不兼容参数：拒绝切换并返回明细要求用户确认。
  static ModelSwitchOutcome resolveForAgent(
    CreationParameters? from,
    CreationParameters destination, {
    required Set<String> locks,
    ModelSwitchRequest? request,
    bool omitsCharacters = false,
  }) {
    final explicitLocked =
        request?.explicitLocked.map(destination.lockKey).toSet() ??
        const <String>{};
    final effectiveFrom = from?.withLocks(locks);
    final base = prepare(
      effectiveFrom,
      destination.withLocks(locks),
      omitsCharacters: omitsCharacters,
    );
    final blocking = <Map<String, Object?>>[];
    final autoAdjusted = <Map<String, Object?>>[];

    final explicitFieldKeys = <String>{
      if (request?.tier != null) 'mode',
      if (request?.aspect != null) 'ratio',
      if (request != null) ...request.patch.keys.map(destination.lockKey),
    };

    for (final key in base.conflicts) {
      final lockKey = destination.lockKey(key);
      final isLocked =
          locks.contains(lockKey) && !explicitLocked.contains(lockKey);
      if (isLocked) {
        blocking.add({
          'field': key,
          'reason': 'locked_parameter_incompatible',
          'locked': true,
          'current': _parameterValue(effectiveFrom, key),
          'target_default': _parameterValue(base.parameters, key),
          ..._fieldConstraints(destination, key),
        });
      } else if (!explicitFieldKeys.contains(lockKey)) {
        autoAdjusted.add({
          'field': key,
          'from': _parameterValue(effectiveFrom, key),
          'to': _parameterValue(base.parameters, key),
          'reason': 'incompatible_with_target_model',
        });
      }
    }

    var resolved = base.parameters;
    if (request != null &&
        (request.tier != null ||
            request.aspect != null ||
            request.patch.isNotEmpty)) {
      try {
        resolved = resolved.change(
          request.patch,
          tier: request.tier,
          aspect: request.aspect,
          agent: true,
          explicit: explicitLocked,
        );
      } on FormatException catch (e) {
        final key = e.message;
        final lockKey = destination.lockKey(key);
        final isLocked =
            locks.contains(lockKey) && !explicitLocked.contains(lockKey);
        final requestedValue = switch (key) {
          'mode' => request.tier,
          'ratio' => request.aspect,
          _ => request.patch[key] ?? _parameterValue(effectiveFrom, key),
        };
        blocking.add({
          'field': key,
          'reason': isLocked
              ? 'locked_parameter_incompatible'
              : 'explicit_parameter_incompatible',
          'locked': isLocked,
          'requested': requestedValue,
          'target_default': _parameterValue(base.parameters, key),
          ..._fieldConstraints(destination, key),
        });
      }
    }

    if (blocking.isNotEmpty) {
      final fields = blocking.map((item) => item['field']).join(', ');
      final hasLocked = blocking.any((item) => item['locked'] == true);
      return ModelSwitchOutcome.error(
        'model_switch_conflict',
        hasLocked
            ? 'Cannot switch model because locked parameters are incompatible: $fields.'
            : 'Cannot switch model because explicitly specified parameters are incompatible: $fields.',
        details: {
          'blocking_conflicts': blocking,
          if (autoAdjusted.isNotEmpty) 'auto_adjusted_preview': autoAdjusted,
          'suggestion': hasLocked
              ? 'Ask the user whether to unlock or adjust the conflicting parameters ($fields) before retrying the switch with explicit_locked.'
              : 'Ask the user to confirm adjusting the conflicting parameters ($fields) or omit them to use the target model defaults.',
        },
      );
    }

    return ModelSwitchOutcome.ok(
      parameters: resolved,
      autoAdjusted: autoAdjusted,
    );
  }

  static ModelChange prepare(
    CreationParameters? from,
    CreationParameters destination, {
    bool omitsCharacters = false,
  }) {
    final conflicts = <String>{
      if (omitsCharacters) 'characters',
      ...?from?.conflicts,
      ...destination.conflicts,
    };
    if (from == null) return ModelChange(destination, conflicts, false);
    final fields = <String, Object>{};
    final locks = from.locks.map(from.lockKey).toSet();
    var target = destination.withLocks(const {});
    if (from.mode case final String mode
        when (from.modeEdited || locks.contains('mode')) &&
            !from.conflicts.contains('mode')) {
      if (target.modes.containsKey(mode)) {
        target = target.change(const {}, tier: mode);
      } else if (mode != 'daily' || locks.contains('mode')) {
        conflicts.add('mode');
      }
    }
    if (!from.fixedSize &&
        !from.conflicts.contains('ratio') &&
        from.width != null &&
        from.height != null &&
        (from.editedFields.any(CreationParameters.dimensions.contains) ||
            locks.contains('ratio'))) {
      final w = from.width!, h = from.height!;
      final recommended = target.sizes[from.ratio];
      // 原来使用推荐画幅时，按相同比例取新工作流的推荐像素。自定义和锁定尺寸优先保留。
      if (from.mode != null &&
          !from.adjusted &&
          target.mode != null &&
          recommended != null &&
          !locks.contains('ratio')) {
        fields.addAll({'width': recommended.$1, 'height': recommended.$2});
      } else if (!target.fixedSize && target.validSize(w, h)) {
        fields.addAll({'width': w, 'height': h});
      } else if (recommended != null) {
        fields.addAll({'width': recommended.$1, 'height': recommended.$2});
        conflicts.add('ratio');
      } else if ((locks.contains('ratio') &&
              (w != target.width || h != target.height)) ||
          from.ratio != target.ratio &&
              (!target.fixedSize ||
                  locks.contains('ratio') ||
                  from.width != from.defaults['width'] ||
                  from.height != from.defaults['height'])) {
        conflicts.add('ratio');
      }
    }
    const shared = {'batch_size', 'seed', 'strength', 'denoise', 'noise'};
    for (final entry in from.values.entries) {
      final id = entry.key;
      final key = from.lockKey(id);
      if (CreationParameters.dimensions.contains(id)) continue;
      if (from.conflicts.contains(key)) continue;
      if (!from.editedFields.contains(id) && !locks.contains(key)) continue;
      // 同名的工作流专属字段未必有相同语义。只迁移跨模型共用的画面选择。
      if (!shared.contains(key)) {
        if (locks.contains(key) && entry.value != target.values[id]) {
          conflicts.add(key);
        }
        continue;
      }
      if (target.valid(key, entry.value)) {
        fields[key] = entry.value;
      } else if (locks.contains(key) || entry.value != from.defaults[id]) {
        conflicts.add(key);
      }
    }
    final next = target.change(fields).withLocks(locks);
    return ModelChange(next, conflicts, conflicts.any(locks.contains));
  }
}
