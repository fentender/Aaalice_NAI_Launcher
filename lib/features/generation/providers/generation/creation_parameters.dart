import 'dart:math' as math;

import '../../../../core/constants/api_constants.dart';
import '../../data/datasources/remote/local_image_api.dart';
import '../../data/models/image/image_params.dart';
import '../../utils/nai_resolution_adapter.dart';

typedef Pixels = (int, int);

/// 只保留一次可确认的参数选择。媒体、提示词和输出选择仍由原目标持有。
class CreationParameters {
  CreationParameters._(
    this.fields,
    this.modes,
    this.values,
    this.mode,
    this.locks,
    this.novel,
    this.fixedSize,
  );

  final Map<String, Map<String, dynamic>> fields;
  final Map<String, CreationMode> modes;
  final Map<String, Object> values;
  final String? mode;
  final Set<String> locks;
  final bool novel;
  final bool fixedSize;

  bool get hasPrecisionFields =>
      !fixedSize ||
      fields.keys.any((id) => !dimensions.contains(id) && id != 'batch_size');

  factory CreationParameters.local(
    LocalImageModel model,
    Map<String, Object> current, {
    String? mode,
    Set<String> locks = const {},
    bool strict = false,
  }) {
    final fields = {
      for (final field in model.inputs)
        if (field['display'] != 'hidden' &&
            field['count'] == null &&
            !{'image', 'video', 'mask'}.contains(field['type']) &&
            !(model.canvas?.bindings.containsValue(field['id']) ?? false) &&
            !(model.canvas?.operation == 'txt2img' &&
                {'strength', 'denoise'}.contains(field['id'])))
          field['id'] as String: field,
    };
    return CreationParameters._(
      fields,
      model.creationModes,
      {
        for (final e in fields.entries)
          if ((current[e.key] ?? e.value['default']) case final Object value)
            e.key: value,
      },
      model.creationModes.isEmpty ? null : mode ?? 'daily',
      locks,
      false,
      strict || !fields.containsKey('width') || !fields.containsKey('height'),
    );
  }

  factory CreationParameters.cloud(
    ImageParams p, {
    required int count,
    Set<String> locks = const {},
    bool fixedSize = false,
  }) {
    final caps = p.capabilities;
    final defaults = ImageParams(model: p.model);
    final fields = <String, Map<String, dynamic>>{};
    final values = <String, Object>{};
    void field(
      String key,
      Object value,
      Object initial, {
      num? min,
      num? max,
      num? step,
      List<String>? choices,
    }) {
      fields[key] = {
        'id': key,
        'default': initial,
        'type': switch (value) {
          int() => 'integer',
          double() => 'number',
          bool() => 'boolean',
          _ => 'choice',
        },
        if (min != null) 'min': min,
        if (max != null) 'max': max,
        if (step != null) 'step': step,
        if (choices != null) 'choices': choices,
      };
      values[key] = value;
    }

    field(
      'width',
      p.width,
      defaults.width,
      min: 64,
      max: NaiResolutionAdapter.generationMaxSide,
      step: 64,
    );
    field(
      'height',
      p.height,
      defaults.height,
      min: 64,
      max: NaiResolutionAdapter.generationMaxSide,
      step: 64,
    );
    field('batch_size', count, 1, min: 1);
    field('seed', p.seed, -1, min: -1, max: 4294967295);
    if (!p.usesFixedSettings) {
      field('steps', p.steps, caps.defaultSteps, min: 1, max: 50);
      field(
        'sampler',
        p.effectiveSampler,
        defaults.effectiveSampler,
        choices: Samplers.allSamplers
            .map((s) => Samplers.resolveForModel(s, p.model))
            .toSet()
            .toList(),
      );
      if (caps.supportsNoiseSchedule) {
        field(
          'scheduler',
          p.effectiveNoiseSchedule,
          defaults.effectiveNoiseSchedule,
          choices: NoiseSchedules.all
              .where(
                (s) =>
                    s != NoiseSchedules.native ||
                    caps.allowsNativeNoiseSchedule,
              )
              .toList(),
        );
      }
      if (p.showsCfgRescaleOption && caps.supportsCfgRescale) {
        field('cfg_rescale', p.cfgRescale, defaults.cfgRescale, min: 0, max: 1);
      }
    }
    field('cfg', p.scale, caps.defaultScale, min: 1, max: 20);
    if (!p.usesFixedSettings && caps.supportsVarietyPlus) {
      field('variety_plus', p.varietyPlus, defaults.varietyPlus);
    }
    if (p.isV3Model) field('decrisp', p.decrisp, defaults.decrisp);
    if (p.showsSmeaOptions && p.action == ImageGenerationAction.generate) {
      field('smea_auto', p.smeaAuto, defaults.smeaAuto);
      field('smea', p.smea, defaults.smea);
      field('smea_dyn', p.smeaDyn, defaults.smeaDyn);
    }
    if (p.sourceImage != null) {
      final masked = p.maskImage != null;
      field(
        'strength',
        masked ? p.inpaintStrength : p.strength,
        masked ? defaults.inpaintStrength : defaults.strength,
        min: 0,
        max: 1,
      );
      if (!masked) field('noise', p.noise, defaults.noise, min: 0, max: 1);
    }
    return CreationParameters._(
      fields,
      const {},
      values,
      null,
      locks,
      true,
      fixedSize,
    );
  }

  ImageParams applyTo(ImageParams p) => p.copyWith(
    width: fixedSize ? p.width : values['width'] as int,
    height: fixedSize ? p.height : values['height'] as int,
    seed: values['seed'] as int,
    nSamples: values['batch_size'] as int,
    steps: values['steps'] as int? ?? p.steps,
    scale: (values['cfg'] as num).toDouble(),
    sampler: values['sampler'] as String? ?? p.sampler,
    noiseSchedule: values['scheduler'] as String? ?? p.noiseSchedule,
    cfgRescale: (values['cfg_rescale'] as num?)?.toDouble() ?? p.cfgRescale,
    smeaAuto: values['smea_auto'] as bool? ?? p.smeaAuto,
    smea: values['smea'] as bool? ?? p.smea,
    smeaDyn: values['smea_dyn'] as bool? ?? p.smeaDyn,
    varietyPlus: values['variety_plus'] as bool? ?? p.varietyPlus,
    decrisp: values['decrisp'] as bool? ?? p.decrisp,
    strength: p.maskImage != null
        ? p.strength
        : (values['strength'] as num?)?.toDouble() ?? p.strength,
    inpaintStrength: p.maskImage == null
        ? p.inpaintStrength
        : (values['strength'] as num?)?.toDouble() ?? p.inpaintStrength,
    noise: (values['noise'] as num?)?.toDouble() ?? p.noise,
  );

  Map<String, Object> encode() => {
    'values': values,
    'locks': locks.toList(),
    if (mode != null) 'mode': mode!,
  };

  CreationParameters restore(Map saved) {
    final storedMode = saved['mode'] as String?;
    final stored = Map<String, Object>.from(saved['values'] as Map);
    return CreationParameters._(
      fields,
      modes,
      {
        ...values,
        for (final e in stored.entries)
          if (fields.containsKey(e.key) &&
              !(fixedSize && dimensions.contains(e.key)))
            e.key: e.value,
      },
      modes.containsKey(storedMode) ? storedMode : mode,
      Set<String>.from(saved['locks'] as List),
      novel,
      fixedSize,
    );
  }

  static const dimensions = {'width', 'height'};
  static String lockFor(String key) => dimensions.contains(key) ? 'ratio' : key;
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
        (fields['width']!['default'] as int? ?? width ?? 0) *
        (fields['height']!['default'] as int? ?? height ?? 0);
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
      w > 0 &&
      h > 0 &&
      valid('width', w) &&
      valid('height', h) &&
      (!novel || NaiResolutionAdapter.isGenerationCompatible(w, h));

  Pixels nearest(int w, int h) {
    if (novel) {
      final size = NaiResolutionAdapter.findClosestResolution(
        math.max(1, w),
        math.max(1, h),
      );
      return (size.width, size.height);
    }
    int snap(String id, int value) {
      final field = fields[id]!;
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
    final field = fields[key];
    if (field == null) return false;
    switch (field['type']) {
      case 'choice':
        return (field['choices'] as List).contains(value);
      case 'boolean':
        return value is bool;
      case 'text':
        return value is String &&
            (field['required'] != true || value.trim().isNotEmpty);
      case 'integer':
        if (value is! int) return false;
        continue numeric;
      numeric:
      case 'number':
        if (value is! num || !value.isFinite) return false;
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
      default:
        return false;
    }
  }

  Map<String, Object> get defaults => {
    for (final e in fields.entries)
      if (e.value['default'] case final Object value) e.key: value,
  };

  Map<String, Object> get recommended {
    final preset = modes[mode];
    final pixels = preset?.sizes[ratio];
    return {
      ...?preset?.parameters,
      if (!fixedSize && pixels != null) ...{
        'width': pixels.$1,
        'height': pixels.$2,
      },
    };
  }

  bool get adjusted =>
      mode != null &&
      ((!fixedSize && !sizes.containsKey(ratio)) ||
          recommended.entries.any((e) => values[e.key] != e.value));

  CreationParameters withLocks(Set<String> next) =>
      CreationParameters._(fields, modes, values, mode, next, novel, fixedSize);

  CreationParameters toggle(String key) {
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
    if (tier != null) {
      if (preset == null ||
          locks.contains('mode') &&
              !explicit.contains('mode') &&
              tier != mode) {
        throw const FormatException('mode');
      }
      for (final e in preset.parameters.entries) {
        if (!locks.contains(e.key)) updates[e.key] = e.value;
      }
    }
    if (aspect != null ||
        tier != null && !fixedSize && !locks.contains('ratio')) {
      final pixels = (preset?.sizes ?? sizes)[aspect ?? ratio];
      if (fixedSize || aspect != null && pixels == null) {
        throw const FormatException('ratio');
      }
      if (pixels != null) {
        updates['width'] = pixels.$1;
        updates['height'] = pixels.$2;
      }
    }
    updates.addAll(patch);
    for (final e in updates.entries) {
      final key = e.key, lock = lockFor(key);
      if (!valid(key, e.value) ||
          (agent && fields[key]?['agent'] == false) ||
          (fixedSize && dimensions.contains(key)) ||
          locks.contains(lock) &&
              !explicit.contains(lock) &&
              e.value != values[key]) {
        throw FormatException(key);
      }
    }
    final next = {...values, ...updates};
    if (updates.keys.any(dimensions.contains) &&
        !validSize(next['width'] as int, next['height'] as int)) {
      throw const FormatException('ratio');
    }
    return CreationParameters._(
      fields,
      modes,
      next,
      nextMode,
      locks,
      novel,
      fixedSize,
    );
  }
}
