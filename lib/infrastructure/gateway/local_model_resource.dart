import 'lora_showcase.dart';

export 'lora_showcase.dart';

/// 电脑发布的资源说明，与生成请求使用的条件和操作版本分开缓存。
final class LocalModelResource {
  LocalModelResource.fromJson(Map data)
    : id = data['id'] as String,
      name = data['name'] as String,
      kind = data['kind'] as String,
      family = data['family'] as String,
      state = data['state'] as String,
      reason = data['reason'] as String,
      models = List<String>.unmodifiable(data['models'] as List),
      resourceVersion = data['resource_version'] as String?,
      loraProfile = data['profile'] == null
          ? null
          : LoraProfile.fromJson(data['profile'] as Map),
      recommendations = data['recommendations'] == null
          ? null
          : LoraRecommendations.fromJson(data['recommendations'] as Map);

  final String id, name, kind, family, state, reason;
  final List<String> models;
  final String? resourceVersion;
  final LoraProfile? loraProfile;
  final LoraRecommendations? recommendations;

  static List<LocalModelResource> readList(Object? data) => List.unmodifiable(
    (data as List? ?? const []).cast<Map>().map(LocalModelResource.fromJson),
  );

  Map<String, Object> toJson() => {
    'id': id,
    'name': name,
    'kind': kind,
    'family': family,
    'state': state,
    'reason': reason,
    'models': models,
    if (resourceVersion case final value?) 'resource_version': value,
    if (loraProfile case final profile?) 'profile': profile.toJson(),
    if (recommendations != null) 'recommendations': recommendations!.toJson(),
  };
}

/// 每个触发词条保留作者的完整分组，仅显式选择后才参与编辑。
final class LoraRecommendations {
  LoraRecommendations.fromJson(Map data)
    : baseModel = data['base_model'] as String?,
      description = data['description'] as String?,
      sourceUrl = data['source_url'] as String?,
      triggerWords = List<String>.unmodifiable(
        data['trigger_words'] as List? ?? const [],
      ),
      strength = data['strength'] as num?,
      parameters = Map<String, Object>.unmodifiable(
        data['parameters'] as Map? ?? const {},
      );

  final String? baseModel, description, sourceUrl;
  final List<String> triggerWords;
  final num? strength;
  final Map<String, Object> parameters;

  Map<String, Object> toJson() => {
    if (baseModel != null) 'base_model': baseModel!,
    if (description != null) 'description': description!,
    if (sourceUrl != null) 'source_url': sourceUrl!,
    if (triggerWords.isNotEmpty) 'trigger_words': triggerWords,
    if (strength != null) 'strength': strength!,
    if (parameters.isNotEmpty) 'parameters': parameters,
  };
}
