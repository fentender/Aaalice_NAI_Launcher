import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../infrastructure/gateway/local_image_api.dart';

/// 从公开网关描述提取工作流能力，展示、编辑权限和执行定义各自判断。
final class WorkflowDefinition {
  WorkflowDefinition.fromModel(this.model)
    : inputs = Map.unmodifiable({
        for (final input in model.inputs) input['id'] as String: input,
      }),
      outputs = Map.unmodifiable({
        for (final output in model.outputs) output['id'] as String: output,
      });

  final LocalImageModel model;
  final Map<String, Map<String, dynamic>> inputs;
  final Map<String, Map<String, dynamic>> outputs;

  static const mediaTypes = {'image', 'mask', 'video'};

  bool isFormField(String id) =>
      canManualWrite(id) &&
      id != model.postUpscaleField?['id'] &&
      !(id == 'creation_mode' && model.creationModes.isNotEmpty);

  bool isCanvasBinding(String id) =>
      model.canvas?.bindings.containsValue(id) ?? false;

  bool canAgentWrite(String id) => inputs[id]?['agent'] == true;

  Map<String, String> get agentPromptBindings => {
    for (final (field, role) in [
      ('positive', 'prompt'),
      ('negative', 'negative_prompt'),
    ])
      if (model.canvas?.bindings[role] case final id? when canAgentWrite(id))
        if (inputs[id] case {
          'type': 'text',
        } when inputs[id]?['count'] == null || inputs[id]?['count'] == 1)
          field: id,
  };

  bool canManualWrite(String id) =>
      inputs.containsKey(id) && inputs[id]!['display'] != 'hidden';

  Iterable<String> get requiredHiddenInputs => inputs.entries
      .where(
        (entry) =>
            entry.value['required'] == true && !canManualWrite(entry.key),
      )
      .map((entry) => entry.key);

  bool get canRunManually => requiredHiddenInputs.isEmpty;

  void checkManualAvailability() {
    final hidden = requiredHiddenInputs;
    if (hidden.isNotEmpty) {
      throw FormatException('当前模型操作需要手动模式无法设置的参数：${hidden.join('、')}');
    }
  }

  Map<String, Map<String, dynamic>> get agentInputs => Map.unmodifiable({
    for (final input in inputs.entries)
      if (canAgentWrite(input.key)) input.key: input.value,
  });

  String? get seedField {
    final marked = [
      for (final entry in inputs.entries)
        if (entry.value['random_seed'] == true) entry.key,
    ]..sort();
    return marked.firstOrNull ?? (inputs.containsKey('seed') ? 'seed' : null);
  }

  late final String revision = sha256
      .convert(
        utf8.encode(
          jsonEncode(
            _canonical({
              'id': model.id,
              'inputs': inputs.map(
                (id, field) => MapEntry(id, _inputContract(field)),
              ),
              'outputs': outputs.map(
                (id, field) => MapEntry(id, _outputContract(field)),
              ),
              'fixed_scale': model.fixedScale,
              'creation_modes': model.creationModes.map(
                (id, mode) => MapEntry(id, mode.toJson()),
              ),
              'default_creation_mode': model.defaultCreationMode,
              if (model.operationVersion case final version?)
                'operation_version': [
                  version.model,
                  version.operation,
                  version.revision,
                ],
              if (model.composition case final composition?)
                'composition': {
                  'family': composition.family,
                  if (composition.modelId != null)
                    'model_id': composition.modelId,
                  if (composition.operation != null)
                    'operation': composition.operation,
                  if (composition.selectionError != null)
                    'selection_error': composition.selectionError,
                  'reference_limit': composition.referenceLimit,
                  'lora_limit': composition.loraLimit,
                  'roles': composition.roles.map(
                    (id, option) =>
                        MapEntry(id, {...option.definition}..remove('name')),
                  ),
                  'loras': composition.loras.map(
                    (id, option) =>
                        MapEntry(id, {...option.definition}..remove('name')),
                  ),
                },
              if (model.canvas case final canvas?)
                'canvas': {
                  'model': canvas.model,
                  'operation': canvas.operation,
                  'bindings': canvas.bindings,
                },
            }),
          ),
        ),
      )
      .toString();

  static Map<String, Object?> _inputContract(Map<String, dynamic> field) => {
    for (final key in const [
      'type',
      'count',
      'default',
      'min',
      'max',
      'step',
      'exclusive_min',
      'random_seed',
      'same_size_as',
    ])
      if (field.containsKey(key)) key: field[key],
    if (field['choices'] case final List choices)
      'choices': choices.cast<String>().toList()..sort(),
    'required': field['required'] == true,
    'agent': field['agent'] == true,
    'manual': field['display'] != 'hidden',
  };

  static Map<String, Object?> _outputContract(Map<String, dynamic> field) => {
    'type': field['type'],
    'default': field['default'] == true,
  };

  static Object? _canonical(Object? value) => switch (value) {
    final Map<String, dynamic> data => {
      for (final key in data.keys.toList()..sort()) key: _canonical(data[key]),
    },
    final List data => [for (final item in data) _canonical(item)],
    _ => value,
  };

  static bool acceptsValue(Map<String, dynamic> field, Object? value) {
    return switch (field['type']) {
      'choice' => (field['choices'] as List).contains(value),
      'boolean' => value is bool,
      'text' =>
        value is String &&
            (field['required'] != true || value.trim().isNotEmpty),
      'integer' => value is int && _acceptsNumber(field, value),
      'number' => value is num && _acceptsNumber(field, value),
      'image' || 'mask' || 'video' => value is Uint8List,
      _ => false,
    };
  }

  static bool _acceptsNumber(Map<String, dynamic> field, num value) {
    if (!value.isFinite) return false;
    final min = field['min'] as num?, max = field['max'] as num?;
    if (min != null &&
        (value < min || value == min && field['exclusive_min'] == true)) {
      return false;
    }
    if (max != null && value > max) return false;
    final step = field['step'] as num?;
    if (step == null) return true;
    final ticks = (value - (min ?? 0)) / step;
    return (ticks - ticks.round()).abs() < 1e-7;
  }
}

String workflowDefinitionVersion(LocalImageModel model) =>
    WorkflowDefinition.fromModel(model).revision;
