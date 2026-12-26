import 'agent_types.dart';

/// 工具参数校验
/// 子集实现：type/properties/required/additionalProperties/enum/items/
/// minimum/maximum。校验失败抛出
/// [FormatException]，由 loop 捕获并转为错误工具结果让模型重试。
Map<String, dynamic> validateToolArguments(
  AgentTool tool,
  ToolCallContent toolCall,
) {
  final args = tool.prepareArguments(toolCall.arguments);
  _validateAgainstSchema(
    args,
    tool.parameters,
    toolName: tool.name,
    path: const [],
  );
  return args;
}

void _validateAgainstSchema(
  Object? value,
  Map<String, dynamic> schema, {
  required String toolName,
  required List<Object> path,
}) {
  Never reject(
    String reason,
    Map<String, Object?> constraint, {
    Object? child,
  }) {
    throw ToolArgumentSchemaViolation(
      toolName,
      child == null ? path : [...path, child],
      reason,
      constraint,
    );
  }

  final type = schema['type'];
  if (type is String && !_matchesType(value, type)) {
    reject('expected $type, got ${_typeName(value)}', {'type': type});
  }
  final enumValues = schema['enum'];
  if (enumValues is List && !enumValues.contains(value)) {
    reject('value must be one of ${enumValues.join(', ')}', {
      'enum': enumValues,
    });
  }
  if (value is num) {
    final minimum = schema['minimum'];
    if (minimum is num && value < minimum) {
      reject('value must be at least $minimum', {'minimum': minimum});
    }
    final maximum = schema['maximum'];
    if (maximum is num && value > maximum) {
      reject('value must be at most $maximum', {'maximum': maximum});
    }
  }
  if (value is Map<String, dynamic>) {
    final required = schema['required'];
    if (required is List) {
      for (final key in required) {
        if (key is String && !value.containsKey(key)) {
          reject('missing required property "$key"', {
            'required': true,
          }, child: key);
        }
      }
    }
    final properties = schema['properties'];
    if (schema['additionalProperties'] == false) {
      final allowed = properties is Map<String, dynamic>
          ? properties.keys.toSet()
          : const <String>{};
      for (final key in value.keys) {
        if (!allowed.contains(key)) {
          reject('unknown property "$key"', {
            'additionalProperties': false,
          }, child: key);
        }
      }
    }
    if (properties is Map<String, dynamic>) {
      for (final entry in properties.entries) {
        if (value.containsKey(entry.key) &&
            entry.value is Map<String, dynamic>) {
          _validateAgainstSchema(
            value[entry.key],
            entry.value as Map<String, dynamic>,
            toolName: toolName,
            path: [...path, entry.key],
          );
        }
      }
    }
  }
  if (value is List) {
    final items = schema['items'];
    if (items is Map<String, dynamic>) {
      for (var i = 0; i < value.length; i++) {
        _validateAgainstSchema(
          value[i],
          items,
          toolName: toolName,
          path: [...path, i],
        );
      }
    }
  }
}

bool _matchesType(Object? value, String type) {
  switch (type) {
    case 'string':
      return value is String;
    case 'number':
      return value is num;
    case 'integer':
      return value is int || (value is num && value == value.roundToDouble());
    case 'boolean':
      return value is bool;
    case 'array':
      return value is List;
    case 'object':
      return value is Map;
    case 'null':
      return value == null;
    default:
      return true;
  }
}

String _typeName(Object? value) {
  if (value == null) return 'null';
  if (value is String) return 'string';
  if (value is bool) return 'boolean';
  if (value is int) return 'integer';
  if (value is num) return 'number';
  if (value is List) return 'array';
  if (value is Map) return 'object';
  return value.runtimeType.toString();
}
