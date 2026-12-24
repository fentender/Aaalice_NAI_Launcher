import '../../domain/creation_parameters.dart';

/// 模型给出的字段仅用于请求授权。解析后的值留在本次操作内。
class AgentParameterEdit {
  AgentParameterEdit(Map<String, dynamic> args)
    : model = (args['model'] as String?)?.trim(),
      mode = args['mode'] as String?,
      ratio = args['ratio'] as String?,
      values = Map.unmodifiable({
        ..._scalarValues(args['values']),
        if (args['batch_size'] case final int count) 'batch_size': count,
      }),
      requestedLocks = Set.unmodifiable(
        (args['explicit_locked'] as List? ?? const []).cast<String>(),
      ) {
    if (model?.isEmpty == true) {
      throw const FormatException('model must be a non-empty string.');
    }
    if (model == null && mode == null && ratio == null && values.isEmpty) {
      throw const FormatException('Specify the requested change.');
    }
  }

  Set<String> lockedFieldsFor(CreationParameters? parameters) {
    final lockKey = parameters?.lockKey ?? CreationParameters.lockFor;
    final specified = {
      if (model != null) 'model',
      if (mode != null) 'mode',
      if (ratio != null) 'ratio',
      ...values.keys.map(lockKey),
    };
    final normalized = requestedLocks.map(lockKey).toSet();
    if (!specified.containsAll(normalized)) {
      throw const FormatException(
        'explicit_locked may only name fields specified in this call.',
      );
    }
    return Set.unmodifiable(
      normalized.intersection(parameters?.locks ?? const {}),
    );
  }

  final String? model;
  final String? mode;
  final String? ratio;
  final Map<String, Object> values;
  final Set<String> requestedLocks;

  Map<String, dynamic> describe({
    String? resolvedModel,
    required Set<String> lockedFields,
  }) => {
    if (resolvedModel ?? model case final id?) 'model': id,
    if (mode != null) 'mode': mode,
    if (ratio != null) 'ratio': ratio,
    if (values.isNotEmpty) 'values': values,
    'allow_locked_fields_once': lockedFields.toList(growable: false),
  };

  static Map<String, Object> _scalarValues(Object? value) {
    if (value == null) return const {};
    if (value is! Map ||
        value.entries.any(
          (entry) =>
              entry.key is! String ||
              (entry.value is! String &&
                  entry.value is! num &&
                  entry.value is! bool),
        )) {
      throw const FormatException(
        'Expected scalar parameters with string IDs.',
      );
    }
    return Map<String, Object>.from(value);
  }
}
