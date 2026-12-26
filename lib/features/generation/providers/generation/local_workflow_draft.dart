import 'dart:typed_data';

import 'package:collection/collection.dart';

import '../../../../infrastructure/gateway/local_image_api.dart';
import '../../../creation/domain/creation_parameters.dart';
import '../../../../infrastructure/gateway/local_composition.dart';
import '../../../model_catalog/workflow_definition.dart';
import '../../application/generation_parameter_rejection.dart';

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
       conditions = conditions.frozen();

  final String workflow;
  final bool strictMask;
  final Map<String, dynamic> inputs;
  final List<String> outputs;
  final LocalOperationVersion? version;
  final LocalConditions conditions;
  final Map<String, Uint8List> _mediaKeys;

  LocalWorkflowRequest._project(
    LocalWorkflowRequest original,
    Map<String, dynamic> values,
  ) : workflow = original.workflow,
      strictMask = original.strictMask,
      inputs = Map.unmodifiable(values),
      outputs = original.outputs,
      version = original.version,
      conditions = original.conditions,
      _mediaKeys = original._mediaKeys;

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

extension WorkflowRequestSource on LocalWorkflowRequest {
  LocalWorkflowRequest withBatchSize(int size) =>
      LocalWorkflowRequest._project(this, {...inputs, 'batch_size': size});

  /// 草稿包含手动参数的默认值。助手只能让网关补默认值，不能丢弃用户的改动。
  LocalWorkflowRequest forAgent(LocalImageModel model) {
    if (!_matchesModel(model)) throw const FormatException('生成请求与模型能力不匹配');
    final definition = WorkflowDefinition.fromModel(model);
    final filtered = <String, dynamic>{};
    for (final entry in inputs.entries) {
      if (definition.canAgentWrite(entry.key)) {
        filtered[entry.key] = entry.value;
        continue;
      }
      final field = definition.inputs[entry.key];
      if (field == null ||
          field['required'] == true ||
          !const DeepCollectionEquality().equals(
            entry.value,
            field['default'],
          )) {
        throw FormatException('智能体不能设置参数 ${entry.key}，请手动生成');
      }
    }
    return LocalWorkflowRequest._project(this, filtered);
  }

  /// 手动和队列不发送隐藏项，省略须与网关实际采用的默认值等价。
  LocalWorkflowRequest forManual(LocalImageModel model) {
    if (!_matchesModel(model)) throw const FormatException('生成请求与模型能力不匹配');
    final definition = WorkflowDefinition.fromModel(model);
    definition.checkManualAvailability();
    final filtered = <String, dynamic>{};
    for (final entry in inputs.entries) {
      final field = definition.inputs[entry.key];
      if (field == null) throw FormatException('当前模型操作不支持参数 ${entry.key}');
      if (definition.canManualWrite(entry.key)) {
        filtered[entry.key] = entry.value;
      } else if (!const DeepCollectionEquality().equals(
        entry.value,
        field['default'],
      )) {
        throw FormatException(
          '手动生成或入队不能使用已修改的隐藏参数 ${entry.key}；请恢复默认值或使用获授权的智能体操作',
        );
      }
    }
    return LocalWorkflowRequest._project(this, filtered);
  }

  bool _matchesModel(LocalImageModel model) {
    if (version case final expected?) {
      return model.operationVersion == expected;
    }
    return workflow == model.id;
  }
}

/// 文生图的可复用参数快照。回执和未提交的画布都可提供这一组值。
typedef LocalWorkflowParameters = ({
  String id,
  String name,
  Map<String, Object?> values,
  List<String> outputs,
  int? seed,
  String? modelId,
  String? operation,
  String? revision,
});

/// 按配对电脑、模型操作和编辑目标保存本次运行中的草稿。
class WorkflowDraftStore {
  final _drafts = <(String, String, String, String), LocalWorkflowDraft>{};

  static (String, String) _identity(LocalImageModel model) => (
    model.canvas?.model ?? model.composition?.modelId ?? '#${model.id}',
    model.canvas?.operation ?? model.composition?.operation ?? 'custom',
  );

  LocalWorkflowDraft resolve({
    required String pairing,
    required String target,
    required LocalImageModel model,
  }) {
    final (modelId, operation) = _identity(model);
    final key = (pairing, modelId, operation, target);
    final draft = _drafts.putIfAbsent(key, () => LocalWorkflowDraft(model));
    draft._rebind(model);
    return draft;
  }

  LocalWorkflowDraft preview({
    required String pairing,
    required String target,
    required LocalImageModel model,
  }) {
    final (modelId, operation) = _identity(model);
    final draft = _drafts[(pairing, modelId, operation, target)];
    if (draft == null) return LocalWorkflowDraft(model);
    return draft._copy().._rebind(model);
  }

  void replace({
    required String pairing,
    required String target,
    required LocalWorkflowDraft draft,
  }) {
    final (modelId, operation) = _identity(draft.model);
    final key = (pairing, modelId, operation, target);
    final previous = _drafts[key];
    if (previous != null &&
        !identical(previous, draft) &&
        draft._revision <= previous.revision) {
      draft._revision = previous.revision + 1;
    }
    _drafts[key] = draft;
  }

  void reconcile({
    required String pairing,
    required Iterable<LocalImageModel> models,
  }) {
    final byCapability = {for (final model in models) _identity(model): model};
    for (final entry in _drafts.entries) {
      final (owner, modelId, operation, _) = entry.key;
      if (owner != pairing) continue;
      if (byCapability[(modelId, operation)] case final model?) {
        entry.value._rebind(model);
      } else {
        entry.value._markUnavailable();
      }
    }
  }
}

/// 持有用户显式修改与锁。当定义暂时不兼容时，保留意图并重新校验。
class LocalWorkflowDraft {
  LocalWorkflowDraft(LocalImageModel model)
    : _definition = WorkflowDefinition.fromModel(model) {
    _bindFields();
  }

  WorkflowDefinition _definition;
  final _fields = <String, LocalWorkflowField>{};
  final _outputEdits = <String, bool>{};
  final _pinnedDefaults = <String, Object>{};
  String? _mode;
  bool _modeEdited = false;
  Set<String> _locks = const {};
  bool _strictMask = false;
  LocalConditions _conditions = const LocalConditions();
  bool _available = true;
  int _revision = 0;

  LocalImageModel get model => _definition.model;
  String get definitionVersion => _definition.revision;
  int get revision => _revision;
  bool get available => _available;

  LocalConditions get conditions => _conditions;
  set conditions(LocalConditions value) {
    if (const DeepCollectionEquality().equals(
      value.toJson(),
      _conditions.toJson(),
    )) {
      return;
    }
    _conditions = value.frozen();
    _revision++;
  }

  bool get strictMask => _strictMask;
  set strictMask(bool value) {
    if (_strictMask != value) {
      _strictMask = value;
      _revision++;
    }
  }

  Iterable<LocalWorkflowField> get _currentFields =>
      _definition.inputs.keys.map((id) => _fields[id]!);

  List<LocalWorkflowField> get fields => List.unmodifiable(
    _currentFields.where((field) => _definition.isFormField(field.id)),
  );

  Iterable<LocalWorkflowField> get editableFields =>
      fields.where((field) => !_definition.isCanvasBinding(field.id));

  Iterable<LocalWorkflowField> get _parameterInputs => _currentFields.where(
    (field) =>
        !_definition.isCanvasBinding(field.id) &&
        field.id != model.postUpscaleField?['id'] &&
        field.count == 1 &&
        !WorkflowDefinition.mediaTypes.contains(field.type) &&
        (model.creationModes.isEmpty || field.id != 'creation_mode'),
  );

  bool get needsWorkflowForm =>
      model.canvas == null ||
      model.canvas!.operation == 'img2video' ||
      model.canvas!.operation == 'upscale' ||
      model.outputs.length > 1 ||
      editableFields.any(
        (f) => f.count > 1 || WorkflowDefinition.mediaTypes.contains(f.type),
      );

  String _lockKey(String id) => _fields[id]?.definition['random_seed'] == true
      ? 'seed'
      : CreationParameters.lockFor(id);

  bool _isLocked(String id) => _locks.contains(_lockKey(id));

  Set<String> get adjustedFields => {
    for (final field in _fields.values)
      if (field._incompatible) field.id,
    if (_mode != null && !model.creationModes.containsKey(_mode)) 'mode',
  };

  Set<String> get conflicts => {
    for (final id in adjustedFields)
      if (_isLocked(id)) _lockKey(id),
    for (final entry in _pinnedDefaults.entries)
      if (_isLocked(entry.key) && !_acceptsInput(entry.key, entry.value))
        _lockKey(entry.key),
  };

  bool _acceptsInput(String id, Object value) {
    final field = _definition.inputs[id];
    return field != null &&
        !_definition.isCanvasBinding(id) &&
        WorkflowDefinition.acceptsValue(field, value);
  }

  CreationParameters get parameters {
    final current = <String, Object>{
      for (final entry in _pinnedDefaults.entries)
        if (_acceptsInput(entry.key, entry.value)) entry.key: entry.value,
      for (final field in _parameterInputs)
        if (field.valueAt(0) case final Object value)
          field.id: field._normalize(value) ?? value,
    };
    final invalidMode =
        _mode != null && !model.creationModes.containsKey(_mode);
    return CreationParameters.local(
      model,
      current,
      mode: invalidMode ? null : _mode,
      locks: _locks,
      strict: strictMask,
      editedFields: {
        for (final field in _parameterInputs)
          if (field.valueAt(0) != null) field.id,
      },
      modeEdited: _modeEdited && !invalidMode,
      conflictingValues: {
        for (final field in _fields.values)
          if (field._incompatible && _isLocked(field.id))
            if (field._values[0] case final Object value) field.id: value,
        for (final entry in _pinnedDefaults.entries)
          if (_isLocked(entry.key) && !_acceptsInput(entry.key, entry.value))
            entry.key: entry.value,
      },
      conflictingMode: invalidMode && _locks.contains('mode') ? _mode : null,
    );
  }

  void applyParameters(CreationParameters next) {
    updateLocks(next.locks);
    final mode =
        next.conflictingMode ??
        (next.modeEdited || _locks.contains('mode') ? next.mode : null);
    if (_mode != mode || _modeEdited != next.modeEdited) {
      _mode = mode;
      _modeEdited = next.modeEdited;
      _revision++;
    }
    for (final field in _parameterInputs) {
      if (next.conflictingValues[field.id] case final value?) {
        field._values[0] = value;
        field._incompatible = true;
        _revision++;
      } else if (next.editedFields.contains(field.id)) {
        _pinnedDefaults.remove(field.id);
        field.setValue(0, next.values[field.id]);
      }
    }
  }

  void updateLocks(Set<String> locks) {
    final keys = locks.map(_lockKey).toSet();
    if (const SetEquality<String>().equals(keys, _locks)) return;
    final current = parameters;
    for (final entry in current.values.entries) {
      final lock = _lockKey(entry.key);
      if (keys.contains(lock) &&
          !_locks.contains(lock) &&
          !current.editedFields.contains(entry.key)) {
        _pinnedDefaults[entry.key] = entry.value;
      }
    }
    _pinnedDefaults.removeWhere((id, _) => !keys.contains(_lockKey(id)));
    if (keys.contains('mode') && !_locks.contains('mode')) {
      _mode ??= current.mode;
    } else if (!keys.contains('mode') && !_modeEdited) {
      _mode = null;
    }
    _locks = Set.unmodifiable(keys);
    _revision++;
  }

  bool includesOutput(String id) =>
      _definition.outputs.containsKey(id) &&
      (_outputEdits[id] ?? (_definition.outputs[id]?['default'] == true));

  void selectOutput(String id, bool selected) {
    if (!_definition.outputs.containsKey(id)) {
      throw ArgumentError.value(id, 'id', '当前操作不支持此输出');
    }
    if (_outputEdits[id] != selected) {
      _outputEdits[id] = selected;
      _revision++;
    }
  }

  void restore(LocalGenerationReceipt receipt, {bool manualOnly = false}) {
    conditions = receipt.conditions;
    final tier = manualOnly && !_definition.canManualWrite('creation_mode')
        ? null
        : receipt.inputs['creation_mode'];
    _mode = model.creationModes.containsKey(tier) ? tier as String : null;
    _modeEdited = _mode != null;
    for (final field in _currentFields) {
      if (_definition.isCanvasBinding(field.id) ||
          (manualOnly &&
              (!_definition.isFormField(field.id) ||
                  WorkflowDefinition.mediaTypes.contains(field.type))) ||
          (field.id == 'creation_mode' && model.creationModes.isNotEmpty)) {
        continue;
      }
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
      field._revalidate(inDefinition: true);
    }
    _outputEdits.clear();
    for (final id in _definition.outputs.keys) {
      _outputEdits[id] = receipt.outputs.contains(id);
    }
    _revision++;
  }

  void setMedia(
    LocalWorkflowField field,
    int index,
    Uint8List? bytes, [
    String? name,
  ]) {
    field.setValue(index, bytes);
    field._files[index] = name;
    for (final mask in _currentFields) {
      if (mask.type == 'mask' && mask.definition['same_size_as'] == field.id) {
        mask.setValue(index, null);
        mask._files.remove(index);
      }
    }
  }

  LocalWorkflowRequest snapshot(
    Map<String, Object?> canvasValues, {
    CreationParameters? parameters,
    LocalConditions? conditions,
    bool agent = false,
  }) {
    if (parameters != null) {
      // 预演与提交使用相同的应用规则，验证过程中不改已登记草稿。
      final preview = _copy()..applyParameters(parameters);
      return preview.snapshot(
        canvasValues,
        conditions: conditions,
        agent: agent,
      );
    }
    if (!available) throw const FormatException('此模型操作暂不可用');
    if (!agent) _definition.checkManualAvailability();
    final effective = this.parameters;
    final blocked = {...effective.conflicts, ...conflicts};
    if (blocked.isNotEmpty) {
      throw FormatException('此模型操作已不兼容锁定参数：${blocked.join('、')}');
    }
    final outputs = _definition.outputs.keys.where(includesOutput).toList();
    if (outputs.isEmpty) throw const FormatException('请至少选择一项输出');
    final mode = effective.mode;
    final composition = conditions ?? this.conditions;
    if (composition.conflict(model.composition, agent: agent)
        case final conflict?) {
      throw FormatException(conflict);
    }
    final inputs = <String, dynamic>{if (mode != null) 'creation_mode': mode};
    final postUpscale = model.postUpscaleField;
    final rolesByField = {
      for (final entry
          in (model.canvas?.bindings ?? const <String, String>{}).entries)
        entry.value: entry.key,
    };
    final agentPromptFields = agent
        ? _definition.agentPromptBindings.map((name, id) => MapEntry(id, name))
        : const <String, String>{};
    for (final field in _currentFields) {
      if (identical(postUpscale, field.definition)) continue;
      if (field.id == 'creation_mode' && model.creationModes.isNotEmpty) {
        continue;
      }
      final role = rolesByField[field.id];
      final replacement = effective.values[field.id];
      if (!agent &&
          !_definition.canManualWrite(field.id) &&
          field._incompatible &&
          field._values.isNotEmpty) {
        throw FormatException('手动生成或入队不能使用已修改的隐藏参数 ${field.id}');
      }
      if (role == null &&
          field.definition['display'] == 'hidden' &&
          !field.required &&
          !effective.editedFields.contains(field.id) &&
          field._values.isEmpty &&
          !_pinnedDefaults.containsKey(field.id)) {
        // 保留隐藏字段由网关填默认值的协议；显式设置仍进入请求。
        continue;
      }
      try {
        final value = field._submission(
          role != null
              ? [canvasValues[role]]
              : replacement == null
              ? null
              : [replacement],
        );
        if (value != null) inputs[field.id] = value;
      } on FormatException {
        final prompt = agentPromptFields[field.id];
        if (prompt == null || !field.required) rethrow;
        throw GenerationParameterRejection(
          model,
          prompt,
          '当前操作需要非空提示词',
          constraints: {'required': true, 'type': 'string'},
        );
      }
    }
    final request = LocalWorkflowRequest(
      workflow: model.id,
      strictMask: strictMask,
      inputs: Map.unmodifiable(inputs),
      outputs: List.unmodifiable(outputs),
      version: model.operationVersion,
      conditions: composition,
    );
    return agent ? request.forAgent(model) : request.forManual(model);
  }

  void _markUnavailable() {
    if (!_available) return;
    _available = false;
    _revision++;
  }

  void _rebind(LocalImageModel model) {
    if (identical(this.model, model) && _available) return;
    final definition = WorkflowDefinition.fromModel(model);
    final changed = definition.revision != definitionVersion;
    if (changed || !_available) _revision++;
    _definition = definition;
    _available = true;
    _bindFields(revalidate: changed);
  }

  void _bindFields({bool revalidate = true}) {
    for (final entry in _definition.inputs.entries) {
      final field = _fields.putIfAbsent(
        entry.key,
        () => LocalWorkflowField(entry.value, onChanged: () => _revision++),
      );
      field._definition = entry.value;
    }
    if (!revalidate) return;
    for (final field in _fields.values) {
      field._revalidate(
        inDefinition:
            _definition.inputs.containsKey(field.id) &&
            !_definition.isCanvasBinding(field.id),
      );
    }
  }

  LocalWorkflowDraft _copy() {
    final draft = LocalWorkflowDraft(model)
      .._revision = _revision
      .._available = _available
      .._strictMask = _strictMask
      .._conditions = _conditions
      .._mode = _mode
      .._modeEdited = _modeEdited
      .._locks = _locks;
    draft._outputEdits.addAll(_outputEdits);
    draft._pinnedDefaults.addAll(_pinnedDefaults);
    for (final source in _fields.values) {
      final field =
          LocalWorkflowField(
              source.definition,
              onChanged: () => draft._revision++,
            )
            .._values.addAll(source._values)
            .._files.addAll(source._files)
            .._incompatible = source._incompatible;
      draft._fields[field.id] = field;
    }
    return draft;
  }
}

class LocalWorkflowField {
  LocalWorkflowField(this._definition, {void Function()? onChanged})
    : _onChanged = onChanged;

  Map<String, dynamic> _definition;
  final void Function()? _onChanged;
  final _values = <int, Object>{};
  final _files = <int, String?>{};
  bool _incompatible = false;

  Map<String, dynamic> get definition => _definition;
  String get id => definition['id'] as String;
  String get name => definition['name'] as String;
  String get type => definition['type'] as String;
  int get count => definition['count'] as int? ?? 1;
  bool get required => definition['required'] == true;
  bool get advanced => definition['display'] == 'advanced';

  Object? valueAt(int index) => _incompatible ? null : _values[index];
  String? filenameAt(int index) => _incompatible ? null : _files[index];

  void setValue(int index, Object? value) {
    RangeError.checkValueInInterval(index, 0, count - 1, 'index');
    if (_incompatible) {
      _values.clear();
      _files.clear();
      _incompatible = false;
    } else if (_values[index] == value) {
      return;
    }
    if (value == null) {
      _values.remove(index);
    } else {
      _values[index] = value;
    }
    _onChanged?.call();
  }

  Object? defaultAt(int index) {
    final initial = definition['default'];
    return initial is List ? initial[index] : initial;
  }

  Object? _normalize(Object? value) => switch (type) {
    'integer' => int.tryParse(value.toString()),
    'number' => double.tryParse(value.toString()),
    'boolean' => value ?? false,
    _ => value,
  };

  void _revalidate({required bool inDefinition}) {
    _incompatible = _values.entries.any(
      (entry) =>
          !inDefinition ||
          entry.key >= count ||
          !WorkflowDefinition.acceptsValue(definition, _normalize(entry.value)),
    );
  }

  Object? _submission(List<Object?>? boundValues) {
    if (boundValues != null && boundValues.length != count) {
      throw FormatException(name);
    }
    final values = boundValues ?? List.generate(count, valueAt);
    if (!required &&
        values.every((value) => value == null) &&
        (definition['default'] == null ||
            WorkflowDefinition.mediaTypes.contains(type))) {
      return null;
    }
    final items = <Object>[];
    for (var i = 0; i < values.length; i++) {
      final item = _normalize(values[i] ?? defaultAt(i));
      if (item == null || !WorkflowDefinition.acceptsValue(definition, item)) {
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
    if (field == null || !WorkflowDefinition.acceptsValue(field, entry.value)) {
      return '放大参数无效：${entry.key}';
    }
  }
  return null;
}
