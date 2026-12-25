import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../infrastructure/gateway/local_image_api.dart';
import '../../infrastructure/gateway/local_model_resource.dart';

String showroomPeerScope(String peerKey) =>
    sha256.convert(utf8.encode(peerKey)).toString().substring(0, 24);

String loraSampleCacheKey(
  String peerScope,
  LoraProfile profile,
  LoraSample sample,
  String asset,
) =>
    'lora_${sha256.convert(utf8.encode(jsonEncode([peerScope, profile.resourceId, profile.resourceVersion, profile.version, sample.id, sample.resourceVersion, asset])))}';

class CachedCatalogSnapshot {
  const CachedCatalogSnapshot({
    required this.version,
    required this.models,
    required this.showcase,
    required this.registry,
  });

  final String version;
  final List<LocalImageModel> models;
  final Map<String, Map<String, dynamic>> showcase;
  final List<LocalModelResource> registry;

  Iterable<String> referencedResources(String peerScope) sync* {
    for (final card in showcase.values) {
      for (final key in ['samples', 'featured']) {
        for (final slot in (card[key] as List? ?? const []).whereType<Map>()) {
          if (slot['image'] case final String id) yield id;
          if (slot['thumbnail'] case final String id) yield id;
        }
      }
    }
    for (final resource in registry) {
      final profile = resource.loraProfile;
      if (profile == null) continue;
      for (final sample in profile.samples) {
        if (sample.resourceVersion != profile.resourceVersion) continue;
        yield loraSampleCacheKey(peerScope, profile, sample, sample.image);
        yield loraSampleCacheKey(peerScope, profile, sample, sample.thumbnail);
      }
    }
  }
}

/// 模型展厅本地持久化缓存（目录快照 + 内容寻址样片/展图字节）。
class ShowroomCache {
  ShowroomCache({Future<Directory> Function()? directoryProvider})
    : _directoryProvider = directoryProvider ?? _defaultDirectory;

  static final ShowroomCache instance = ShowroomCache();

  static Future<Directory> _defaultDirectory() async {
    final base = await getApplicationSupportDirectory();
    return Directory(p.join(base.path, 'showroom_cache'));
  }

  static final _safeId = RegExp(r'^[a-zA-Z0-9_-]+$');

  final Future<Directory> Function() _directoryProvider;
  Directory? _root;

  Future<Directory?> _ensureRoot() async {
    if (_root != null) return _root;
    try {
      final dir = await _directoryProvider();
      await dir.create(recursive: true);
      _root = dir;
      return dir;
    } on Object {
      // 无插件平台（如未 mock path_provider 的纯单元测试）优雅降级为纯内存。
      return null;
    }
  }

  Future<Directory?> _ensureSamplesDir() async {
    final root = await _ensureRoot();
    if (root == null) return null;
    try {
      final dir = Directory(p.join(root.path, 'samples'));
      await dir.create(recursive: true);
      return dir;
    } on FileSystemException {
      return null;
    }
  }

  String _catalogFileName(String peerKey) =>
      'catalog_${showroomPeerScope(peerKey)}.json';

  Future<bool> _writeAtomic(File target, List<int> bytes) async {
    final temp = File(
      '${target.path}.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    try {
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(target.path);
      return true;
    } on FileSystemException {
      if (await temp.exists()) {
        await temp.delete().catchError((_) => temp);
      }
      return false;
    }
  }

  Future<CachedCatalogSnapshot?> loadCatalog(String peerKey) async {
    if (peerKey.isEmpty) return null;
    final root = await _ensureRoot();
    if (root == null) return null;
    return _readCatalog(File(p.join(root.path, _catalogFileName(peerKey))));
  }

  Future<CachedCatalogSnapshot?> _readCatalog(File file) async {
    try {
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded case {
        'models': final List rawModels,
        'showcase': final Map rawShowcase,
      }) {
        final models = List<LocalImageModel>.unmodifiable(
          rawModels.map(LocalImageModel.fromJson),
        );
        final showcase = <String, Map<String, dynamic>>{
          for (final entry in rawShowcase.entries)
            if (entry.key is String && entry.value is Map)
              entry.key as String: Map<String, dynamic>.from(
                entry.value as Map,
              ),
        };
        // 旧快照仅持久化手动可见项。保留离线显示，但联网时需补齐完整目录。
        final version = decoded['complete_definitions'] == true
            ? (decoded['version'] as String?) ?? ''
            : '';
        return CachedCatalogSnapshot(
          version: version,
          models: models,
          showcase: showcase,
          registry: LocalModelResource.readList(decoded['registry']),
        );
      }
      return null;
    } on Object {
      return null;
    }
  }

  Future<void> saveCatalog(
    String peerKey, {
    required String version,
    required List<LocalImageModel> models,
    required Map<String, Map<String, dynamic>> showcase,
    List<LocalModelResource> registry = const [],
  }) async {
    if (peerKey.isEmpty) return;
    final root = await _ensureRoot();
    if (root == null) return;
    final file = File(p.join(root.path, _catalogFileName(peerKey)));
    final payload = jsonEncode({
      'complete_definitions': true,
      'version': version,
      'models': [for (final m in models) m.toJson()],
      'showcase': showcase,
      if (registry.isNotEmpty)
        'registry': registry.map((item) => item.toJson()).toList(),
    });
    if (await _writeAtomic(file, utf8.encode(payload))) {
      await _pruneSamples(root);
    }
  }

  Future<Uint8List?> readSample(String resource) async {
    if (!_safeId.hasMatch(resource)) return null;
    final dir = await _ensureSamplesDir();
    if (dir == null) return null;
    final file = File(p.join(dir.path, resource));
    try {
      if (!await file.exists()) return null;
      final bytes = await file.readAsBytes();
      return bytes.isEmpty ? null : bytes;
    } on FileSystemException {
      return null;
    }
  }

  Future<void> writeSample(String resource, Uint8List bytes) async {
    if (!_safeId.hasMatch(resource) || bytes.isEmpty) return;
    final dir = await _ensureSamplesDir();
    if (dir == null) return;
    final file = File(p.join(dir.path, resource));
    await _writeAtomic(file, bytes);
  }

  /// 样片按内容在电脑间共享，所有目录快照都不再引用时才能清理。
  Future<void> _pruneSamples(Directory root) async {
    final dir = await _ensureSamplesDir();
    if (dir == null) return;
    try {
      final keep = <String>{};
      await for (final file in root.list(followLinks: false)) {
        if (file is! File ||
            !p.basename(file.path).startsWith('catalog_') ||
            !file.path.endsWith('.json')) {
          continue;
        }
        final snapshot = await _readCatalog(file);
        if (snapshot == null) return;
        final peerScope = p.basenameWithoutExtension(file.path).substring(8);
        keep.addAll(snapshot.referencedResources(peerScope));
      }
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        if (name.endsWith('.tmp') || keep.contains(name)) continue;
        await entity.delete().catchError((_) => entity);
      }
    } on FileSystemException {
      // 忽略并发清理或临时 IO 异常，下次刷新时继续回收。
    }
  }
}
