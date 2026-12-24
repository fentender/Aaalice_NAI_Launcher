/// 电脑发布的资源说明，仅用于浏览和定位关联的画布模型。
final class LocalModelResource {
  LocalModelResource.fromJson(Map data)
    : id = data['id'] as String,
      name = data['name'] as String,
      kind = data['kind'] as String,
      family = data['family'] as String,
      state = data['state'] as String,
      reason = data['reason'] as String,
      models = List<String>.unmodifiable(data['models'] as List);

  final String id, name, kind, family, state, reason;
  final List<String> models;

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
  };
}
