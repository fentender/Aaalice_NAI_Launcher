import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:collection/collection.dart';

import '../../infrastructure/gateway/local_image_api.dart';
import '../../infrastructure/gateway/local_model_resource.dart';
import 'showroom_cache.dart';
import 'workflow_definition.dart';

/// 目录只随版本号变化或成功取得的电脑响应替换，未变更时复用全部内存与磁盘缓存。
final class ModelCatalog {
  ModelCatalog._(
    this.api,
    this.definitions, {
    required this.showcase,
    required this.registry,
    required this.version,
    this.cache,
    this.peerKey,
    LinkedHashMap<String, Uint8List>? initialBytes,
  }) : _bytes =
           initialBytes ??
           <String, Uint8List>{} as LinkedHashMap<String, Uint8List>;

  static const int maxMemorySamples = 160;

  final LocalImageApi? api;

  /// 完整目录供 Agent 及任务重校验；手动展厅继续只显示可手动提交的工作流。
  final List<LocalImageModel> definitions;
  late final List<LocalImageModel> models = List.unmodifiable(
    definitions.where(
      (model) => WorkflowDefinition.fromModel(model).canRunManually,
    ),
  );
  final Map<String, Map<String, dynamic>> showcase;
  final List<LocalModelResource> registry;
  final String version;
  final ShowroomCache? cache;
  final String? peerKey;

  final LinkedHashMap<String, Uint8List> _bytes;
  final _pending = <String, Future<Uint8List>>{};

  static (String, String) _capabilityKey(LocalImageModel model) => (
    model.canvas?.model ?? model.composition?.modelId ?? '#${model.id}',
    model.canvas?.operation ?? model.composition?.operation ?? 'custom',
  );

  static List<LocalImageModel> _reuseDefinitions(
    List<LocalImageModel> all, {
    ModelCatalog? existing,
  }) {
    // 展图和其他模型的变动也会改变目录版本。未变更的能力继续持有原草稿。
    final previous = {
      for (final m in existing?.definitions ?? const <LocalImageModel>[])
        _capabilityKey(m): m,
    };
    final definitions = <LocalImageModel>[];
    for (final model in all) {
      final old = previous[_capabilityKey(model)];
      final unchanged =
          old != null &&
          const DeepCollectionEquality().equals(old.toJson(), model.toJson());
      definitions.add(unchanged ? old : model);
    }
    return List.unmodifiable(definitions);
  }

  /// 仅从本地持久化快照构建只读目录，供启动/重连前秒开展示。
  static Future<ModelCatalog?> fromCache(
    ShowroomCache cache,
    String peerKey,
  ) async {
    final snapshot = await cache.loadCatalog(peerKey);
    if (snapshot == null) return null;
    return ModelCatalog._(
      null,
      _reuseDefinitions(snapshot.models),
      showcase: Map.unmodifiable(snapshot.showcase),
      registry: snapshot.registry,
      version: snapshot.version,
      cache: cache,
      peerKey: peerKey,
    );
  }

  /// 拉取目录，支持 `If-None-Match` / `304` 与内容哈希比对；未变化时复用原目录与全部图片缓存。
  static Future<ModelCatalog> load(
    LocalImageApi api, {
    ModelCatalog? existing,
    ShowroomCache? cache,
    String? peerKey,
  }) async {
    final effectiveCache = cache ?? existing?.cache;
    final effectivePeer = peerKey ?? existing?.peerKey;
    final ifNoneMatch = existing != null && existing.version.isNotEmpty
        ? existing.version
        : null;
    final response = await api.fetchModels(ifNoneMatch: ifNoneMatch);

    if (response.notModified && existing != null) {
      api.showcase = Map<String, Map<String, dynamic>>.from(existing.showcase);
      return ModelCatalog._(
        api,
        existing.definitions,
        showcase: existing.showcase,
        registry: existing.registry,
        version: response.version?.isNotEmpty == true
            ? response.version!
            : existing.version,
        cache: effectiveCache,
        peerKey: effectivePeer,
        initialBytes: existing._bytes,
      );
    }

    final version = response.version ?? '';
    final sameContent =
        existing != null &&
        existing.version.isNotEmpty &&
        existing.version == version;
    final carriedBytes =
        <String, Uint8List>{} as LinkedHashMap<String, Uint8List>;
    if (existing != null) {
      carriedBytes.addAll(existing._bytes);
    }

    final next = ModelCatalog._(
      api,
      sameContent
          ? existing.definitions
          : _reuseDefinitions(response.models, existing: existing),
      showcase: sameContent
          ? existing.showcase
          : Map.unmodifiable(response.showcase),
      registry: sameContent ? existing.registry : response.registry,
      version: version,
      cache: effectiveCache,
      peerKey: effectivePeer,
      initialBytes: carriedBytes,
    );
    api.showcase = Map<String, Map<String, dynamic>>.from(next.showcase);

    if (!sameContent &&
        effectiveCache != null &&
        effectivePeer != null &&
        effectivePeer.isNotEmpty) {
      unawaited(
        effectiveCache.saveCatalog(
          effectivePeer,
          version: next.version,
          models: next.definitions,
          showcase: next.showcase,
          registry: next.registry,
        ),
      );
    }
    return next;
  }

  void _storeBytes(String resource, Uint8List bytes) {
    _bytes.remove(resource);
    _bytes[resource] = bytes;
    while (_bytes.length > maxMemorySamples) {
      _bytes.remove(_bytes.keys.first);
    }
  }

  /// 同步命中内存 LRU，供首帧直接渲染 `Image.memory` 消除灰占位闪烁。
  Uint8List? sampleSync(String resource) {
    final hit = _bytes.remove(resource);
    if (hit == null) return null;
    _bytes[resource] = hit;
    return hit;
  }

  /// 加载顺序：内存 LRU → 本地磁盘缓存（回填内存）→ 电脑端网络拉取并异步落盘。
  Future<Uint8List> sample(String resource) => _sample(resource, resource);

  Uint8List? loraSampleSync(
    LoraProfile profile,
    LoraSample sample, {
    required bool thumbnail,
  }) => sampleSync(_loraKey(profile, sample, thumbnail));

  Future<Uint8List> loraSample(
    LoraProfile profile,
    LoraSample sample, {
    required bool thumbnail,
  }) => _sample(
    thumbnail ? sample.thumbnail : sample.image,
    _loraKey(profile, sample, thumbnail),
  );

  String _loraKey(LoraProfile profile, LoraSample sample, bool thumbnail) {
    final scope = showroomPeerScope(peerKey ?? '');
    if (sample.resourceVersion != profile.resourceVersion) {
      throw StateError('LoRA sample belongs to another resource version');
    }
    return loraSampleCacheKey(
      scope,
      profile,
      sample,
      thumbnail ? sample.thumbnail : sample.image,
    );
  }

  Future<Uint8List> _sample(String resource, String key) {
    final hit = sampleSync(key);
    if (hit != null) return Future<Uint8List>.value(hit);
    final inflight = _pending[key];
    if (inflight != null) return inflight;

    final loader = _loadSample(resource, key);
    _pending[key] = loader;
    unawaited(
      loader.then<void>(
        (_) {
          _pending.remove(key);
        },
        onError: (Object _, StackTrace _) {
          _pending.remove(key);
        },
      ),
    );
    return loader;
  }

  Future<Uint8List> _loadSample(String resource, String key) async {
    final disk = await cache?.readSample(key);
    if (disk != null) {
      _storeBytes(key, disk);
      return disk;
    }
    final liveApi = api;
    if (liveApi == null) {
      throw StateError('Model catalog is offline');
    }
    final downloaded = await liveApi.resource(resource);
    _storeBytes(key, downloaded);
    unawaited(cache?.writeSample(key, downloaded));
    return downloaded;
  }

  /// 同步展图成功后局部更新内存与本地快照，避免全量重拉；清空 version 确保下次主动刷新可同步他端变更。
  ModelCatalog withUpdatedCard(Map<String, dynamic> card) {
    final id = card['id'] as String;
    final nextShowcase = Map<String, Map<String, dynamic>>.unmodifiable({
      ...showcase,
      id: card,
    });
    api?.showcase = Map<String, Map<String, dynamic>>.from(nextShowcase);
    return _withUpdatedDisplay(nextShowcase, registry);
  }

  ModelCatalog withUpdatedLoraProfile(LoraProfile profile) =>
      _withUpdatedDisplay(
        showcase,
        List.unmodifiable([
          for (final resource in registry)
            if (resource.id == profile.resourceId)
              LocalModelResource.fromJson({
                ...resource.toJson(),
                'profile': profile.toJson(),
              })
            else
              resource,
        ]),
      );

  ModelCatalog _withUpdatedDisplay(
    Map<String, Map<String, dynamic>> nextShowcase,
    List<LocalModelResource> nextRegistry,
  ) {
    final updated = ModelCatalog._(
      api,
      definitions,
      showcase: nextShowcase,
      registry: nextRegistry,
      version: '',
      cache: cache,
      peerKey: peerKey,
      initialBytes: _bytes,
    );
    if (cache != null && peerKey != null && peerKey!.isNotEmpty) {
      unawaited(
        cache!.saveCatalog(
          peerKey!,
          version: '',
          models: updated.definitions,
          showcase: updated.showcase,
          registry: nextRegistry,
        ),
      );
    }
    return updated;
  }

  Map<String, String> get choices => {
    for (final model in models)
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
        if (((item['model_id'] == id && item['operation'] == 'txt2img') ||
                (item['workflow'] != null &&
                    sources.contains(item['workflow']))) &&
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

  /// 前 3 位固定对应三个标准场景位（软约束 + 默认样片兜底）。
  static const List<String> sceneThemes = ['portrait', 'landscape', 'city'];

  final String id;
  final String name;
  final Map profile;
  final Map<String, dynamic>? snapshot;
  bool get editable => snapshot?['version'] is String && featured.length >= 3;
  final List<Map?> featured;
  final List<Map> samples;

  bool get hasFeatured => featured.any((slot) => slot != null);

  /// 取得指定固定场景位（0..2）的默认标准样片。
  Map? defaultSampleFor(int slot) {
    if (slot < 0 || slot >= 3) return null;
    final theme = sceneThemes[slot];
    final byTheme = samples.where((s) => s['theme'] == theme).firstOrNull;
    if (byTheme != null) return byTheme;
    // 若样片均无标准主题标签（例如旧数据或测试桩），按位置回退避免留空。
    final hasStandardThemes = samples.any(
      (s) => sceneThemes.contains(s['theme']),
    );
    return hasStandardThemes ? null : samples.elementAtOrNull(slot);
  }

  bool isSceneDefault(int slot) =>
      slot >= 0 && slot < 3 && featured.elementAtOrNull(slot) == null;

  /// 展厅展示列表：前 3 位固定为场景位（为空自动回退默认标准样片），其后紧接任意数量的自由自定义展图。
  List<Map?> get display => [
    for (var i = 0; i < 3; i++)
      featured.elementAtOrNull(i) ?? defaultSampleFor(i),
    for (var i = 3; i < featured.length; i++)
      if (featured[i] case final slot?) slot,
  ];

  final List<LocalImageModel> workflows;
  late final double? averageMs;
  late final int measuredCount;

  Set<String> get operations =>
      workflows.map((w) => w.canvas?.operation).whereType<String>().toSet();
  String get family =>
      [architecture, profile['series']].whereType<String>().join(' · ');
  String? get architecture {
    final raw =
        profile['family'] as String? ??
        workflows.firstOrNull?.composition?.family;
    return raw == null || raw.isEmpty || raw == 'workflow' ? null : raw;
  }

  Set<String> get styles => {
    if (profile['style'] case final String style) style,
    for (final s in samples)
      if (s['category'] case final String category) category,
  };

  bool matches(String query) =>
      [name, architecture, ...profile.values, ...styles]
          .whereType<String>()
          .join(' ')
          .toLowerCase()
          .contains(query.trim().toLowerCase());
}
