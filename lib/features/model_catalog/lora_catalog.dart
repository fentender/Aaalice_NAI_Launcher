import '../../infrastructure/gateway/local_model_resource.dart';
import '../../infrastructure/gateway/local_image_api.dart';

/// 资源展厅浏览已发布的所有 LoRA，适用底模只影响用户显式选择的筛选。
class LoraCatalog {
  LoraCatalog(Iterable<LocalModelResource> resources)
    : entries = List.unmodifiable(
        resources.where((resource) => resource.kind == 'lora'),
      );

  final List<LocalModelResource> entries;

  /// 回执记录的是实际用到的权重；工作流参数别名不能当作目录身份。
  List<LocalModelResource> sampleTargets(LocalGenerationReceipt? receipt) {
    final used = receipt?.conditions.loras;
    final manual =
        receipt == null ||
        (receipt.imageProofs.isEmpty &&
            (used?.every((lora) => lora.resourceId == null) ?? true));
    return [
      for (final resource in entries)
        if (resource.loraProfile != null &&
            (manual ||
                used!.any(
                  (lora) =>
                      lora.resourceId == resource.id &&
                      lora.resourceVersion == resource.resourceVersion,
                )))
          resource,
    ];
  }

  List<String> get modelIds =>
      {for (final resource in entries) ...resource.models}.toList();

  List<String> get categories => {
    for (final resource in entries) ...?resource.loraProfile?.categories,
  }.toList()..sort();

  List<LocalModelResource> search({
    String query = '',
    String? model,
    String? category,
    Iterable<String>? only,
  }) {
    final words = query.trim().toLowerCase().split(RegExp(r'\s+'));
    final matches = {
      for (final resource in entries)
        if ((model == null || resource.models.contains(model)) &&
            (category == null ||
                (resource.loraProfile?.categories.contains(category) ??
                    false)) &&
            _matches(resource, words))
          resource.id: resource,
    };
    if (only == null) return matches.values.toList();
    return [
      for (final id in only)
        if (matches[id] case final resource?) resource,
    ];
  }

  static bool _matches(LocalModelResource resource, List<String> words) {
    final profile = resource.loraProfile;
    final tips = resource.recommendations;
    final searchable = [
      resource.id,
      resource.name,
      if (profile != null) ...[
        profile.displayName,
        ...profile.tags,
        ...profile.categories,
      ],
      ...?tips?.triggerWords,
    ].join(' ').toLowerCase();
    return words.every(searchable.contains);
  }
}

/// 同步是整份有序样例列表的更新，包括当前权重不再展示的历史项。
List<LoraSampleEdit> editLoraSamples(LoraProfile profile) => [
  for (final sample in profile.samples)
    LoraSampleEdit(id: sample.id, x: sample.x, y: sample.y),
];
