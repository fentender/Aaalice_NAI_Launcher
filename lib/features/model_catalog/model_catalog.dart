import 'dart:typed_data';

import '../generation/data/datasources/remote/local_image_api.dart';

/// 目录只随成功取得的电脑响应替换，刷新时淘汰旧资源。
final class ModelCatalog {
  ModelCatalog._(this.api, this.models);
  final LocalImageApi api;
  final List<LocalImageModel> models;
  final _samples = <String, Future<Uint8List>>{};

  static Future<ModelCatalog> load(LocalImageApi api) async {
    final all = await api.models();
    return ModelCatalog._(
      api,
      List.unmodifiable(
        all.where(
          (model) => !model.inputs.any(
            (field) =>
                field['required'] == true && field['display'] == 'hidden',
          ),
        ),
      ),
    );
  }

  Future<Uint8List> sample(String resource) {
    if (!_samples.containsKey(resource) && _samples.length >= 36) {
      _samples.remove(_samples.keys.first);
    }
    return _samples.putIfAbsent(resource, () => api.resource(resource));
  }

  Map<String, String> get choices => {
    for (final model in models)
      if (model.canvas?.operation != 'upscale' ||
          models.every((m) => m.canvas?.operation == 'upscale'))
        model.canvas?.model ?? '#${model.id}': model.canvas?.name ?? model.name,
  };
}

/// 同一模型的所有操作共用一张卡，主题只影响浏览。
class ShowroomModel {
  ShowroomModel(
    this.id,
    String title,
    Map<String, dynamic>? card,
    Iterable<LocalImageModel> models,
  ) : profile = card?['profile'] as Map? ?? const {},
      name = card?['profile']?['name'] as String? ?? title,
      workflows = models
          .where((m) => (m.canvas?.model ?? '#${m.id}') == id)
          .toList(),
      snapshot = card,
      featured = (card?['featured'] as List? ?? const []).cast<Map?>(),
      samples = (card?['samples'] as List? ?? const []).cast<Map>() {
    final sources = workflows
        .where((m) => m.canvas?.operation == 'txt2img')
        .map((m) => m.id)
        .toSet();
    final times = [
      for (final item in samples)
        if (sources.contains(item['workflow']) &&
            item['source'] == 'standard' &&
            item['scope'] == 'general')
          if (item['elapsed_ms'] case final num ms when ms.isFinite && ms > 0)
            ms,
    ];
    measuredCount = times.length;
    averageMs = times.isEmpty
        ? null
        : times.reduce((a, b) => a + b) / times.length;
  }

  final String id;
  final String name;
  final Map profile;
  final Map<String, dynamic>? snapshot;
  bool get editable => snapshot?['version'] is String && featured.length == 3;
  final List<Map?> featured;
  final List<Map> samples;

  bool get hasFeatured => featured.any((slot) => slot != null);

  // 精选只占用显式设置的位置，主题和计时始终读取标准样片。
  List<Map?> get display => [
    for (var i = 0; i < 3; i++)
      featured.elementAtOrNull(i) ?? samples.elementAtOrNull(i),
  ];
  final List<LocalImageModel> workflows;
  late final double? averageMs;
  late final int measuredCount;

  Set<String> get operations =>
      workflows.map((w) => w.canvas?.operation).whereType<String>().toSet();
  String get family =>
      [profile['family'], profile['series']].whereType<String>().join(' · ');
  Set<String> get styles => {
    if (profile['style'] case final String style) style,
    for (final s in samples)
      if (s['category'] case final String category) category,
  };

  bool matches(String query) => [name, ...profile.values, ...styles]
      .whereType<String>()
      .join(' ')
      .toLowerCase()
      .contains(query.trim().toLowerCase());
}
