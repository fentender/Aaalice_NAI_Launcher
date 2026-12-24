import 'package:collection/collection.dart';

import '../../model_catalog/model_compatibility.dart';
import '../domain/creation_parameters.dart';

/// 只预备明确写出新值的锁。仅在批准之后才应用这份预备结果。
Set<String> requestedModelEditLocks(
  ModelSwitchRequest request, {
  required String? model,
  required Set<String> locks,
  required Set<String> requested,
  required CreationParameters? previous,
  required CreationParameters destination,
}) {
  final requestedFields = {
    if (request.modelId != model) 'model',
    if (request.tier != null) 'mode',
    if (request.aspect != null) 'ratio',
    ...request.patch.keys.map(destination.lockKey),
  };
  // 画幅锁保护整对尺寸。定义刷新后不能用新默认值补全未明确批准的一维。
  if ((previous?.conflicts.contains('ratio') == true ||
          destination.conflicts.contains('ratio')) &&
      request.aspect == null &&
      !CreationParameters.dimensions.every(request.patch.containsKey)) {
    requestedFields.remove('ratio');
  }
  return locks
      .intersection({
        ...requested.map(destination.lockKey),
        if (previous != null) ...requested.map(previous.lockKey),
      })
      .intersection(requestedFields);
}

Map<String, Object?> changedModelEditLocks(
  Set<String> candidates, {
  required String? previousModel,
  required String? nextModel,
  required CreationParameters? previous,
  required CreationParameters next,
}) {
  Object? value(String field, String? model, CreationParameters? params) =>
      switch (field) {
        'model' => model,
        'mode' => params?.conflictingMode ?? params?.mode,
        'ratio' => List<int?>.unmodifiable([
          params?.conflictingValues['width'] as int? ?? params?.width,
          params?.conflictingValues['height'] as int? ?? params?.height,
        ]),
        'seed' =>
          params?.conflictingValues[params.definition.seedField] ??
              params?.values[params.definition.seedField],
        _ => params?.conflictingValues[field] ?? params?.values[field],
      };
  final changed = <String, Object?>{};
  for (final field in candidates) {
    final before = value(field, previousModel, previous);
    final after = value(field, nextModel, next);
    if (!const DeepCollectionEquality().equals(before, after) ||
        (previous?.conflicts.contains(field) == true &&
            !next.conflicts.contains(field))) {
      changed[field] = after;
    }
  }
  return Map.unmodifiable(changed);
}
