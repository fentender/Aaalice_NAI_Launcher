import 'dart:typed_data';

typedef LocalOperationVersion = ({
  String model,
  String operation,
  String revision,
});

class LocalCompositionCombination {
  LocalCompositionCombination.fromJson(Map json)
    : inputs = Set.unmodifiable((json['inputs'] as List? ?? const []).cast<String>()),
      outputs = Set.unmodifiable((json['outputs'] as List? ?? const []).cast<String>()),
      referenceLimit = json['references']?['max_count'] as int? ?? 0,
      roles = Set.unmodifiable(
        (json['references']?['roles'] as List? ?? const []).cast<String>(),
      ),
      loraLimit = json['loras']?['max_count'] as int? ?? 0,
      loras = Set.unmodifiable(
        (json['loras']?['items'] as List? ?? const []).cast<String>(),
      ),
      agentInputs = Set.unmodifiable(
        (json['agent_inputs'] as List? ?? const []).cast<String>(),
      ),
      agentRoles = Set.unmodifiable(
        (json['agent_roles'] as List? ?? const []).cast<String>(),
      ),
      agentLoras = Set.unmodifiable(
        (json['agent_loras'] as List? ?? const []).cast<String>(),
      ),
      ambiguous = json['ambiguous'] == true;

  final Set<String> inputs, outputs, roles, loras;
  final Set<String> agentInputs, agentRoles, agentLoras;
  final int referenceLimit, loraLimit;
  final bool ambiguous;

  bool supports(LocalConditions conditions, {bool agent = false}) {
    if (conditions.references.length > referenceLimit) return false;
    if (conditions.loras.length > loraLimit) return false;
    final allowedRoles = agent ? agentRoles : roles;
    final allowedLoras = agent ? agentLoras : loras;
    if (conditions.references.any((r) => !allowedRoles.contains(r.role))) {
      return false;
    }
    if (conditions.loras.any((l) => !allowedLoras.contains(l.id))) {
      return false;
    }
    if (conditions.upscaler != null) {
      final allowedInputs = agent ? agentInputs : inputs;
      if (!allowedInputs.contains('post_upscale')) return false;
    }
    return true;
  }

  Map<String, Object> toJson() => {
    'inputs': inputs.toList(),
    'outputs': outputs.toList(),
    'references': {'max_count': referenceLimit, 'roles': roles.toList()},
    'loras': {'max_count': loraLimit, 'items': loras.toList()},
    'agent_inputs': agentInputs.toList(),
    'agent_roles': agentRoles.toList(),
    'agent_loras': agentLoras.toList(),
    'ambiguous': ambiguous,
  };
}

class LocalComposition {
  LocalComposition.fromJson(Map json)
    : revision = json['revision'] as String,
      family = json['family'] as String,
      modelId = json['model_id'] as String?,
      operation = json['operation'] as String?,
      selectionError = json['selection_error'] as String?,
      referenceLimit = json['references']['max_count'] as int,
      loraLimit = json['loras']['max_count'] as int,
      roles = _options(json['references']['roles'] as List),
      loras = _options(json['loras']['items'] as List),
      combinations = List.unmodifiable(
        (json['combinations'] as List? ?? const []).cast<Map>().map(
          LocalCompositionCombination.fromJson,
        ),
      );

  final String revision, family;
  final String? modelId, operation, selectionError;
  final int referenceLimit, loraLimit;
  final Map<String, LocalConditionOption> roles, loras;
  final List<LocalCompositionCombination> combinations;

  static Map<String, LocalConditionOption> _options(List items) =>
      Map.unmodifiable({
        for (final item in items.cast<Map>())
          item['id'] as String: LocalConditionOption(item),
      });

  Map<String, Object> toJson({bool agent = false}) => {
    'revision': revision,
    'family': family,
    if (modelId != null) 'model_id': modelId!,
    if (operation != null) 'operation': operation!,
    if (selectionError != null) 'selection_error': selectionError!,
    if (combinations.isNotEmpty)
      'combinations': combinations.map((c) => c.toJson()).toList(),
    'references': {
      'max_count': referenceLimit,
      'roles': [
        for (final option in roles.values)
          if (!agent || option.agent) option.definition,
      ],
    },
    'loras': {
      'max_count': loraLimit,
      'items': [
        for (final option in loras.values)
          if (!agent || option.agent) option.definition,
      ],
    },
  };
}

class LocalConditionOption {
  LocalConditionOption(Map definition)
    : definition = Map<String, Object>.unmodifiable(definition);

  final Map<String, Object> definition;
  String get id => definition['id'] as String;
  String get name => definition['name'] as String;
  num get min => definition['min'] as num;
  num get max => definition['max'] as num;
  num get initial => definition['default'] as num;
  int get limit => definition['max_count'] as int;
  bool get clip => definition['clip'] == true;
  String? get stage => definition['stage'] as String?;
  String? get requiredRole => definition['requires_role'] as String?;
  String? get resourceId => definition['resource_id'] as String?;
  String? get resourceVersion => definition['resource_version'] as String?;
  bool get agent => definition['agent'] == true;
  bool accepts(num value) => value.isFinite && value >= min && value <= max;
}

class LocalReference {
  const LocalReference(this.id, this.role, this.strength, this.image);
  LocalReference.fromJson(Map data)
    : this(
        data['id'] as String,
        data['role'] as String,
        data['strength'] as num,
        data['image'],
      );

  final String id, role;
  final num strength;
  final Object? image;

  Map<String, Object> toJson() => {
    'id': id,
    'role': role,
    'strength': strength,
    if (image case final value?) 'image': value,
  };
}

class LocalLora {
  const LocalLora(
    this.id,
    this.model,
    this.clip, {
    this.resourceId,
    this.resourceVersion,
  });
  LocalLora.fromJson(Map data)
    : this(
        data['id'] as String,
        data['strength_model'] as num,
        data['strength_clip'] as num?,
        resourceId: data['resource_id'] as String?,
        resourceVersion: data['resource_version'] as String?,
      );

  final String id;
  final num model;
  final num? clip;
  final String? resourceId, resourceVersion;

  Map<String, Object> toRequestJson() => {
    'id': id,
    'strength_model': model,
    if (clip case final value?) 'strength_clip': value,
    if (resourceVersion case final value?) 'resource_version': value,
  };

  Map<String, Object> toJson() => {
    ...toRequestJson(),
    if (resourceId case final value?) 'resource_id': value,
  };
}

/// 草稿和公开回执共用参数；公开回执中的参考图没有媒体。
class LocalConditions {
  const LocalConditions({
    this.references = const [],
    this.loras = const [],
    this.upscaler,
    this.upscaleInputs = const {},
  });

  LocalConditions.fromJson(Map data)
    : references = List.unmodifiable(
        (data['references'] as List? ?? const []).cast<Map>().map(
          LocalReference.fromJson,
        ),
      ),
      loras = List.unmodifiable(
        (data['loras'] as List? ?? const []).cast<Map>().map(
          LocalLora.fromJson,
        ),
      ),
      upscaler = data['upscaler'] as String?,
      upscaleInputs = Map<String, Object?>.unmodifiable(
        data['upscale_inputs'] as Map? ?? const {},
      );

  LocalConditions frozen() =>
      LocalConditions.fromJson(_freeze(toJson()) as Map);

  static Object? _freeze(Object? value) => switch (value) {
    final Uint8List bytes => Uint8List.fromList(bytes).asUnmodifiableView(),
    final List items => List.unmodifiable(items.map(_freeze)),
    final Map values => Map.unmodifiable(
      values.map((key, value) => MapEntry(key, _freeze(value))),
    ),
    _ => value,
  };

  // 与服务端的标识规则一致，助手可用“画风-1”等名称指代指定素材。
  static final _referenceId = RegExp(r'^[\p{L}\p{N}_-]{1,64}$', unicode: true);

  final List<LocalReference> references;
  final List<LocalLora> loras;
  final String? upscaler;
  final Map<String, Object?> upscaleInputs;

  bool get isEmpty =>
      references.isEmpty &&
      loras.isEmpty &&
      upscaler == null &&
      upscaleInputs.isEmpty;

  Map<String, Object> toJson() => {
    if (references.isNotEmpty)
      'references': references.map((r) => r.toJson()).toList(),
    if (loras.isNotEmpty) 'loras': loras.map((l) => l.toJson()).toList(),
    if (upscaler case final id?) 'upscaler': id,
    if (upscaleInputs.isNotEmpty) 'upscale_inputs': upscaleInputs,
  };

  String? conflict(LocalComposition? capability, {bool agent = false}) {
    if (isEmpty) return null;
    if (capability == null) return '组合条件不可用';
    if (references.length > capability.referenceLimit) return '参考图数量超限';
    if (loras.length > capability.loraLimit) return 'LoRA 数量超限';
    final ids = <String>{};
    final roles = <String, int>{};
    for (final ref in references) {
      final choice = capability.roles[ref.role];
      if (!ids.add(ref.id) || !_referenceId.hasMatch(ref.id)) {
        return '无效参考图编号：${ref.id}';
      }
      if (choice == null || (agent && !choice.agent)) {
        return '参考用途不可用：${ref.role}';
      }
      if (!choice.accepts(ref.strength)) return '参考强度超限：${choice.name}';
      if (roles.update(ref.role, (count) => count + 1, ifAbsent: () => 1) >
          choice.limit) {
        return '参考图数量超限：${choice.name}';
      }
      switch (ref.image) {
        case Uint8List(isNotEmpty: true):
        case {'resource': String(isNotEmpty: true)}:
          break;
        default:
          return '请重新选择参考图：${choice.name}';
      }
    }
    ids.clear();
    var faceIdSelected = false;
    for (final lora in loras) {
      final choice = capability.loras[lora.id];
      if (!ids.add(lora.id) || choice == null || (agent && !choice.agent)) {
        return 'LoRA 不可用：${lora.id}';
      }
      if (choice.requiredRole == 'subject') {
        if (faceIdSelected) return '最多只能选择一个 FaceID LoRA';
        if (roles['subject'] != 1) {
          return 'FaceID LoRA 需要恰好一张主体参考图：${choice.name}';
        }
        faceIdSelected = true;
      }
      if (!choice.accepts(lora.model) ||
          (choice.clip
              ? lora.clip == null || !choice.accepts(lora.clip!)
              : lora.clip != null) ||
          (lora.model == 0 && (lora.clip ?? 0) == 0)) {
        return 'LoRA 强度无效：${choice.name}';
      }
    }
    if (capability.combinations.isNotEmpty) {
      final matching = capability.combinations
          .where((combo) => combo.supports(this, agent: agent))
          .toList();
      if (matching.isEmpty) {
        return '当前条件组合不可同时使用，请调整参考图、LoRA 或放大选项';
      }
      if (matching.every((combo) => combo.ambiguous)) {
        return '当前操作存在多个同等满足的实现，缺少服务端唯一执行策略';
      }
    }
    return null;
  }
}
