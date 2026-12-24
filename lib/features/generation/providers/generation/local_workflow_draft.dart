import 'dart:typed_data';

import 'package:collection/collection.dart';

import '../../../../infrastructure/gateway/local_image_api.dart';
import '../../../creation/domain/creation_parameters.dart';
import '../../../../infrastructure/gateway/local_composition.dart';

class LocalWorkflowRequest {
  LocalWorkflowRequest({
    required this.workflow,
    required this.strictMask,
    required Map<String, dynamic> inputs,
    required List<String> outputs,
    this.version,
    LocalConditions conditions = const LocalConditions(),
  }) : inputs = Map.unmodifiable(
         inputs.map((id, value) => MapEntry(id, _freeze(value))),
       ),
       outputs = List.unmodifiable(outputs),
       _mediaKeys = {
         for (final entry in inputs.entries)
           if (entry.value case final Uint8List bytes) entry.key: bytes,
       },
       conditions = LocalConditions.fromJson(
         _freeze(conditions.toJson()) as Map,
       );

  final String workflow;
  final bool strictMask;
  final Map<String, dynamic> inputs;
  final List<String> outputs;
  final LocalOperationVersion? version;
  final LocalConditions conditions;
  final Map<String, Uint8List> _mediaKeys;

  /// 利用原图对象匹配本次连接已有的资源，上传时仍读取冻结字节。
  String? publishedMedia(
    String? input,
    String? Function(Uint8List) resourceFor,
  ) {
    final key = _mediaKeys[input];
    return key == null ? null : resourceFor(key);
  }

  static Object? _freeze(Object? item) => switch (item) {
    final Uint8List bytes => Uint8List.fromList(bytes).asUnmodifiableView(),
    final List values => List.unmodifiable(values.map(_freeze)),
    final Map values => Map.unmodifiable(
      values.map((key, value) => MapEntry(key, _freeze(value))),
    ),
    _ => item,
  };
}

extension AgentWorkflowRequest on LocalWorkflowRequest {
  /// 草稿包含手动参数的默认值。助手只能让网关补默认值，不能丢弃用户的改动。
  LocalWorkflowRequest forAgent(LocalImageModel model) {
    final allowed = model.agentInputs;
    final filtered = <String, dynamic>{};
    for (final entry in inputs.entries) {
      if (allowed.containsKey(entry.key)) {
        filtered[entry.key] = entry.value;
        continue;
      }
      final field = model.inputs.where((f) => f['id'] == entry.key).firstOrNull;
      if (field == null ||
          field['required'] == true ||
          !const DeepCollectionEquality().equals(
            entry.value,
            field['default'],
          )) {
        throw FormatException('智能体不能设置参数 ${entry.key}，请手动生成');
      }
    }
    return LocalWorkflowRequest(
      workflow: workflow,
      version: version,
      conditions: conditions,
      strictMask: strictMask,
      inputs: Map.unmodifiable(filtered),
      outputs: outputs,
    );
  }
}

/// 文生图的可复用参数快照。回执和未提交的画布都可提供这一组值。
typedef LocalWorkflowParameters = ({
  String id,
  String name,
  Map<String, Object?> values,
  List<String> outputs,
  int? seed,
});

/// 保留在画布上编辑的工作流字段，收起参数面板不会丢失草稿。
class LocalWorkflowDraft {
  LocalWorkflowDraft(this.model)
    : fields = List.unmodifiable(model.formInputs.map(LocalWorkflowField.new)),
      _outputs = {
        for (final output in model.outputs)
          if (output['default'] == true) output['id'] as String,
      } {
    if (model.defaultCreationMode case final tier?) {
      applyParameters(parameters.change(const {}, tier: tier));
    }
  }

  final LocalImageModel model;
  final List<LocalWorkflowField> fields;
  final Set<String> _outputs;
  bool strictMask = false;
  LocalConditions conditions = const LocalConditions();
  String? _mode;
  Set<String> _locks = const {};

  bool get needsWorkflowForm =>
      model.canvas == null ||
      model.canvas!.operation == 'img2video' ||
      model.canvas!.operation == 'upscale' ||
      model.outputs.length > 1 ||
      editableFields.any(
        (f) => f.count > 1 || {'image', 'video', 'mask'}.contains(f.type),
      );

  CreationParameters get parameters => CreationParameters.local(
    model,
    {
      for (final field in editableFields)
        if (field.valueAt(0) case final Object value)
          field.id: switch (field.type) {
            'integer' => int.tryParse(value.toString()) ?? value,
            'number' => double.tryParse(value.toString()) ?? value,
            _ => value,
          },
    },
    mode: _mode,
    locks: _locks,
    strict: strictMask,
  );

  void applyParameters(CreationParameters next) {
    _mode = next.mode;
    _locks = next.locks;
    for (final field in editableFields) {
      if (next.values.containsKey(field.id)) {
        field.setValue(0, next.values[field.id]);
      }
    }
  }

  Iterable<LocalWorkflowField> get editableFields {
    final bound = model.canvas?.bindings.values;
    final postUpscale = model.postUpscaleField;
    return fields.where(
      (field) =>
          !identical(postUpscale, field.definition) &&
          (bound == null || !bound.contains(field.id)),
    );
  }

  bool includesOutput(String id) => _outputs.contains(id);

  void selectOutput(String id, bool selected) {
    if (selected) {
      _outputs.add(id);
    } else {
      _outputs.remove(id);
    }
  }

  void restore(LocalGenerationReceipt receipt) {
    final tier = receipt.inputs['creation_mode'];
    _mode = model.creationModes.containsKey(tier)
        ? tier as String
        : model.defaultCreationMode;
    conditions = receipt.conditions;
    for (final field in editableFields) {
      final value = receipt.inputs[field.id];
      for (var index = 0; index < field.count; index++) {
        field.setValue(
          index,
          value is List && index < value.length
              ? value[index]
              : field.count == 1
              ? value
              : null,
        );
      }
    }
    _outputs
      ..clear()
      ..addAll(
        receipt.outputs.where(
          (id) => model.outputs.any((output) => output['id'] == id),
        ),
      );
  }

  void setMedia(
    LocalWorkflowField field,
    int index,
    Uint8List? bytes, [
    String? name,
  ]) {
    field.setValue(index, bytes);
    field._files[index] = name;
    for (final mask in fields) {
      if (mask.type == 'mask' && mask.definition['same_size_as'] == field.id) {
        mask.setValue(index, null);
        mask._files.remove(index);
      }
    }
  }

  LocalWorkflowRequest snapshot(
    Map<String, Object?> canvasValues, {
    CreationParameters? parameters,
  }) {
    if (_outputs.isEmpty) throw const FormatException('缺少工作流输出');
    if (conditions.conflict(model.composition) case final conflict?) {
      throw FormatException(conflict);
    }
    final mode = parameters == null ? _mode : parameters.mode;
    final inputs = <String, dynamic>{if (mode != null) 'creation_mode': mode};
    final postUpscale = model.postUpscaleField;
    final rolesByField = {
      for (final entry
          in (model.canvas?.bindings ?? const <String, String>{}).entries)
        entry.value: entry.key,
    };
    for (final field in fields) {
      if (identical(postUpscale, field.definition)) {
        continue;
      }
      final role = rolesByField[field.id];
      final replacement = parameters?.values[field.id];
      final value = field._submission(
        role != null
            ? [canvasValues[role]]
            : replacement == null
            ? null
            : [replacement, ...field._values.skip(1)],
      );
      if (value != null) inputs[field.id] = value;
    }
    return LocalWorkflowRequest(
      workflow: model.id,
      strictMask: strictMask,
      inputs: Map.unmodifiable(inputs),
      outputs: List.unmodifiable(_outputs),
      version: model.operationVersion,
      conditions: conditions,
    );
  }
}

class LocalWorkflowField {
  LocalWorkflowField(this.definition)
    : _values = List.filled(definition['count'] as int? ?? 1, null);

  final Map<String, dynamic> definition;
  final List<Object?> _values;
  final _files = <int, String?>{};

  String get id => definition['id'] as String;
  String get name => definition['name'] as String;
  String get type => definition['type'] as String;
  int get count => _values.length;
  bool get required => definition['required'] as bool;
  bool get advanced => definition['display'] == 'advanced';

  Object? valueAt(int index) => _values[index];
  String? filenameAt(int index) => _files[index];
  void setValue(int index, Object? value) => _values[index] = value;

  Object? defaultAt(int index) {
    final initial = definition['default'];
    return initial is List ? initial[index] : initial;
  }

  Object? _submission(List<Object?>? boundValues) {
    final values = boundValues ?? _values;
    if (!required &&
        values.every((value) => value == null) &&
        (definition['default'] == null ||
            type == 'image' ||
            type == 'mask' ||
            type == 'video')) {
      return null;
    }
    final items = <Object>[];
    for (var i = 0; i < values.length; i++) {
      final value = values[i] ?? defaultAt(i);
      final item = switch (type) {
        'boolean' => value ?? false,
        'integer' => int.tryParse(value.toString()),
        'number' => double.tryParse(value.toString()),
        'image' || 'mask' || 'video' => value is Uint8List ? value : null,
        _ => value,
      };
      if (item == null ||
          (item is String && required && item.trim().isEmpty) ||
          (item is num && !item.isFinite)) {
        throw FormatException(name);
      }
      items.add(item);
    }
    return count == 1 ? items.single : List<Object>.unmodifiable(items);
  }
}

List<LocalImageModel> postUpscalers(
  LocalImageModel model,
  Iterable<LocalImageModel> catalog, {
  bool agent = false,
}) {
  final option = model.postUpscaleField;
  if (option == null ||
      (agent ? option['agent'] != true : option['display'] == 'hidden')) {
    return const [];
  }
  final choices = option['choices'] as List;
  return [
    for (final candidate in catalog)
      if (candidate.canvas case final canvas?
          when canvas.operation == 'upscale' &&
              choices.contains(canvas.model) &&
              (!agent ||
                  candidate.agentInputs.containsKey(canvas.bindings['image'])))
        candidate,
  ];
}

Iterable<Map<String, dynamic>> postUpscaleFields(
  LocalImageModel model, {
  bool agent = false,
}) => model.inputs.where(
  (field) =>
      !{'image', 'mask', 'video'}.contains(field['type']) &&
      (agent ? field['agent'] == true : field['display'] != 'hidden'),
);

String? upscaleConflict(
  LocalImageModel model,
  LocalConditions conditions,
  Iterable<LocalImageModel> catalog, {
  bool agent = false,
}) {
  final selected = conditions.upscaler;
  if (selected == null) {
    return conditions.upscaleInputs.isEmpty ? null : '请选择生成后放大方案';
  }
  final candidate = postUpscalers(
    model,
    catalog,
    agent: agent,
  ).where((option) => option.canvas!.model == selected).singleOrNull;
  if (candidate == null) return '放大方案不可用：$selected';
  final fields = {
    for (final field in postUpscaleFields(candidate, agent: agent))
      field['id']: field,
  };
  for (final entry in conditions.upscaleInputs.entries) {
    final field = fields[entry.key];
    if (field == null || !CreationParameters.validValue(field, entry.value)) {
      return '放大参数无效：${entry.key}';
    }
  }
  return null;
}
