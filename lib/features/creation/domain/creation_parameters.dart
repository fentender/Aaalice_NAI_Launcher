import 'dart:math' as math;

import '../../../infrastructure/gateway/local_image_api.dart';
import '../../model_catalog/workflow_definition.dart';

typedef Pixels = (int, int);

/// 只保留一次可确认的参数选择。媒体、提示词和输出选择仍由原目标持有。
class CreationParameters {
  CreationParameters._(
    this.definition,
    Map<String, Map<String, dynamic>> fields,
    Map<String, CreationMode> modes,
    Map<String, Object> values,
    this.mode,
    Set<String> locks,
    this.fixedSize,
    Set<String> editedFields,
    this.modeEdited, {
    Map<String, Object> conflictingValues = const {},
    this.conflictingMode,
  }) : parameterFields = Map.unmodifiable(fields),
       modes = Map.unmodifiable(modes),
       values = Map.unmodifiable(values),
       locks = Set.unmodifiable(locks),
       editedFields = Set.unmodifiable(editedFields),
       conflictingValues = Map.unmodifiable(conflictingValues);

  final WorkflowDefinition definition;
  final Map<String, Map<String, dynamic>> parameterFields;

  /// 精调面板使用原有可见字段，业务校验使用完整标量能力。
  late final Map<String, Map<String, dynamic>> fields = Map.unmodifiable({
    for (final entry in parameterFields.entries)
      if (definition.isFormField(entry.key)) entry.key: entry.value,
  });

  final Map<String, CreationMode> modes;
  final Map<String, Object> values;
  final String? mode;
  final Set<String> locks;
  final bool fixedSize;
  final Set<String> editedFields;
  final bool modeEdited;
  final Map<String, Object> conflictingValues;
  final String? conflictingMode;

  Set<String> get conflicts => {
    ...conflictingValues.keys.map(lockKey),
    if (conflictingMode != null) 'mode',
  };

  bool get hasPrecisionFields =>
      showsResolution ||
      fields.keys.any((id) => !dimensions.contains(id) && id != 'batch_size');

  bool get showsResolution =>
      !fixedSize && fields.containsKey('width') && fields.containsKey('height');

  String? get displayedMode =>
      definition.inputs['creation_mode']?['display'] == 'hidden' ? null : mode;

  factory CreationParameters.local(
    LocalImageModel model,
    Map<String, Object> current, {
    String? mode,
    Set<String> locks = const {},
    bool strict = false,
    bool? modeEdited,
    Set<String>? editedFields,
    Map<String, Object> conflictingValues = const {},
    String? conflictingMode,
  }) {
    final postUpscale = model.postUpscaleField;
    final definition = WorkflowDefinition.fromModel(model);
    final fields = {
      for (final field in definition.inputs.values)
        if (!identical(postUpscale, field) &&
            field['count'] == null &&
            !WorkflowDefinition.mediaTypes.contains(field['type']) &&
            !definition.isCanvasBinding(field['id'] as String) &&
            !(field['id'] == 'creation_mode' &&
                model.creationModes.isNotEmpty) &&
            !(model.canvas?.operation == 'txt2img' &&
                {'strength', 'denoise'}.contains(field['id'])))
          field['id'] as String: field,
    };
    final effectiveMode = mode ?? model.defaultCreationMode;
    final fixedSize =
        strict || !fields.containsKey('width') || !fields.containsKey('height');
    final values = <String, Object>{
      for (final entry in fields.entries)
        if ((current[entry.key] ?? entry.value['default'])
            case final Object value)
          entry.key: value,
    };
    if (!fixedSize && !current.keys.any(dimensions.contains)) {
      final ratio = aspectRatio(
        values['width'] as int?,
        values['height'] as int?,
      );
      final recommended = model.creationModes[effectiveMode]?.sizes[ratio];
      if (recommended != null) {
        values['width'] = recommended.$1;
        values['height'] = recommended.$2;
      }
    }
    return CreationParameters._(
      definition,
      fields,
      model.creationModes,
      values,
      effectiveMode,
      locks,
      fixedSize,
      editedFields ?? current.keys.where(fields.containsKey).toSet(),
      modeEdited ?? mode != null,
      conflictingValues: conflictingValues,
      conflictingMode: conflictingMode,
    );
  }

  /// 方案和任务只保存档位标识，不复制电脑端的推理设置。
  Map<String, Object> get workflowValues => {
    ...values,
    if (mode != null) 'creation_mode': mode!,
  };

  Map<String, Object> encode() => {
    'values': {...values, ...conflictingValues},
    'locks': locks.toList(),
    'edited_fields': editedFields.toList(),
    'mode_edited': modeEdited,
    if (conflictingMode ?? mode case final value?) 'mode': value,
  };

  CreationParameters restore(Map saved) {
    final storedMode = saved['mode'] as String?;
    final stored = Map<String, Object>.from(saved['values'] as Map);
    final storedLocks = Set<String>.from(
      saved['locks'] as List,
    ).map(lockKey).toSet();
    final edits = Set<String>.from(
      saved['edited_fields'] as List? ?? stored.keys.toList(),
    );
    final keepMode = saved['mode_edited'] as bool? ?? storedMode != null;
    final modeAllowed = modes.containsKey(storedMode);
    final next = <String, Object>{...values};
    final incompatible = <String, Object>{};
    for (final entry in stored.entries) {
      final key = entry.key;
      final locked = storedLocks.contains(lockKey(key));
      if (!edits.contains(key) && !locked) continue;
      if (valid(key, entry.value) && !(fixedSize && dimensions.contains(key))) {
        next[key] = entry.value;
      } else if (locked) {
        incompatible[key] = entry.value;
      }
    }
    return CreationParameters._(
      definition,
      parameterFields,
      modes,
      next,
      modeAllowed && (keepMode || storedLocks.contains('mode'))
          ? storedMode
          : mode,
      storedLocks,
      fixedSize,
      {...editedFields, ...edits},
      keepMode && modeAllowed,
      conflictingValues: incompatible,
      conflictingMode: modeAllowed || !storedLocks.contains('mode')
          ? null
          : storedMode,
    );
  }

  static const dimensions = {'width', 'height'};
  static String lockFor(String key) => switch (key) {
    'width' || 'height' => 'ratio',
    'creation_mode' => 'mode',
    _ => key,
  };

  String lockKey(String key) =>
      key == definition.seedField ? 'seed' : lockFor(key);

  String _parameterKey(String key) =>
      key == 'seed' ? definition.seedField ?? key : key;

  bool canAgentWrite(String key) => switch (key) {
    'mode' || 'creation_mode' => definition.canAgentWrite('creation_mode'),
    'ratio' =>
      !fixedSize &&
          definition.canAgentWrite('width') &&
          definition.canAgentWrite('height'),
    _ =>
      parameterFields.containsKey(_parameterKey(key)) &&
          definition.canAgentWrite(_parameterKey(key)),
  };
  int? get width => values['width'] as int?;
  int? get height => values['height'] as int?;
  String? get ratio => aspectRatio(width, height);

  static String? aspectRatio(int? w, int? h) {
    if (w == null || h == null || w <= 0 || h <= 0) return null;
    final gcd = w.gcd(h);
    return '${w ~/ gcd}:${h ~/ gcd}';
  }

  Map<String, Pixels> get sizes {
    if (fixedSize) return const {};
    if (mode != null) return modes[mode]!.sizes;
    // 没有推荐档位时，常用比例只在已开放的像素网格上取值。
    final area =
        (parameterFields['width']!['default'] as int? ?? width ?? 0) *
        (parameterFields['height']!['default'] as int? ?? height ?? 0);
    final choices = <String, Pixels>{};
    for (final (x, y) in const [
      (1, 1),
      (3, 4),
      (9, 16),
      (16, 9),
      (4, 3),
      (13, 19),
      (19, 13),
    ]) {
      final target = math.sqrt(area / (x * y)).round();
      for (int offset = 0; offset <= target; offset++) {
        final k = target - offset;
        if (k > 0 && validSize(k * x, k * y)) {
          choices['$x:$y'] = (k * x, k * y);
          break;
        }
      }
    }
    return choices;
  }

  bool validSize(int w, int h) =>
      w > 0 && h > 0 && valid('width', w) && valid('height', h);

  Pixels nearest(int w, int h) {
    int snap(String id, int value) {
      final field = parameterFields[id]!;
      final origin = field['min'] as int? ?? 0;
      final step = field['step'] as int? ?? 1;
      final upper = field['max'] as int? ?? math.max(value, origin) + step;
      final lower = field['exclusive_min'] == true ? 1 : 0;
      final ticks = ((value - origin) / step).round().clamp(
        lower,
        (upper - origin) ~/ step,
      );
      return origin + ticks * step;
    }

    return (snap('width', w), snap('height', h));
  }

  bool valid(String key, Object? value) {
    final field = parameterFields[_parameterKey(key)];
    return field != null && WorkflowDefinition.acceptsValue(field, value);
  }

  Map<String, Object> get defaults => {
    for (final e in parameterFields.entries)
      if (e.value['default'] case final Object value) e.key: value,
  };

  Map<String, Object> get recommended {
    final pixels = modes[mode]?.sizes[ratio];
    if (fixedSize || pixels == null) return const {};
    return {'width': pixels.$1, 'height': pixels.$2};
  }

  bool get adjusted =>
      mode != null &&
      ((!fixedSize && !sizes.containsKey(ratio)) ||
          recommended.entries.any((e) => values[e.key] != e.value));

  CreationParameters withLocks(Set<String> next) {
    final lockKeys = next.map(lockKey).toSet();
    return CreationParameters._(
      definition,
      parameterFields,
      modes,
      values,
      mode,
      lockKeys,
      fixedSize,
      editedFields,
      modeEdited,
      conflictingValues: {
        for (final entry in conflictingValues.entries)
          if (lockKeys.contains(lockKey(entry.key))) entry.key: entry.value,
      },
      conflictingMode: lockKeys.contains('mode') ? conflictingMode : null,
    );
  }

  CreationParameters toggle(String key) {
    key = lockKey(key);
    final next = {...locks};
    if (!next.add(key)) next.remove(key);
    return withLocks(next);
  }

  /// 一次校验整组变更。联动不能越过锁，助手只有明确点名的字段可例外。
  CreationParameters change(
    Map<String, Object> patch, {
    String? tier,
    String? aspect,
    bool agent = false,
    Set<String> explicit = const {},
  }) {
    final nextMode = tier ?? mode;
    final preset = modes[nextMode];
    final updates = <String, Object>{};
    explicit = explicit.map(lockKey).toSet();
    if (tier != null &&
        (preset == null ||
            (agent && !canAgentWrite('mode')) ||
            locks.contains('mode') &&
                !explicit.contains('mode') &&
                tier != (conflictingMode ?? mode))) {
      throw const FormatException('mode');
    }
    if (aspect != null && agent && !canAgentWrite('ratio')) {
      throw const FormatException('ratio');
    }
    if (aspect != null ||
        tier != null && !fixedSize && !locks.contains('ratio')) {
      final pixels = (preset?.sizes ?? sizes)[aspect ?? ratio];
      if (fixedSize || aspect != null && pixels == null) {
        throw const FormatException('ratio');
      }
      if (pixels != null) {
        for (final entry in {'width': pixels.$1, 'height': pixels.$2}.entries) {
          if (!agent || canAgentWrite(entry.key)) {
            updates[entry.key] = entry.value;
          } else if (values[entry.key] != entry.value) {
            throw FormatException(entry.key);
          }
        }
      }
    }
    final userEdits = <String, Object>{};
    for (final entry in patch.entries) {
      final id = _parameterKey(entry.key);
      if (userEdits.containsKey(id) && userEdits[id] != entry.value) {
        throw FormatException(id);
      }
      userEdits[id] = entry.value;
    }
    updates.addAll(userEdits);
    for (final e in updates.entries) {
      final key = e.key, lock = lockKey(key);
      if (!valid(key, e.value) ||
          (agent && !canAgentWrite(key)) ||
          (fixedSize && dimensions.contains(key)) ||
          locks.contains(lock) &&
              !explicit.contains(lock) &&
              e.value != (conflictingValues[key] ?? values[key])) {
        throw FormatException(key);
      }
    }
    final next = {...values, ...updates};
    if (updates.keys.any(dimensions.contains) &&
        !validSize(next['width'] as int, next['height'] as int)) {
      throw const FormatException('ratio');
    }
    return CreationParameters._(
      definition,
      parameterFields,
      modes,
      next,
      nextMode,
      locks,
      fixedSize,
      {
        ...editedFields,
        ...userEdits.keys,
        if (aspect != null || editedFields.any(dimensions.contains))
          ...updates.keys.where(dimensions.contains),
      },
      modeEdited || tier != null,
      conflictingValues: {
        for (final entry in conflictingValues.entries)
          if (!updates.containsKey(entry.key)) entry.key: entry.value,
      },
      conflictingMode: tier == null ? conflictingMode : null,
    );
  }
}
