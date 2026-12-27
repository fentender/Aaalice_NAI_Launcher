import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/foundation.dart' show ValueNotifier;

import '../storage/generation_history_box_storage.dart';
import '../data/services/gallery/gallery_path_utils.dart';
import '../../../core/utils/app_logger.dart';
import '../../../infrastructure/gateway/local_image_api.dart';
import '../data/models/gallery/nai_image_metadata.dart';
import '../../prompt/data/models/fixed_tag/fixed_tag_usage_snapshot.dart';
import '../../generation/providers/generation/generation_models.dart';
import '../../artwork/creation_store.dart';

/// Tests and embedders opt in explicitly so independently-created provider
/// containers cannot leak history into one another through a shared Hive box.
final generationSessionPersistenceEnabledProvider = Provider<bool>(
  (ref) => false,
);

final generationHistoryStorageServiceProvider =
    Provider<GenerationHistoryStorageService>(
      (ref) => GenerationHistoryStorageService(
        enabled: ref.watch(generationSessionPersistenceEnabledProvider),
        boxStorage: ref.watch(generationHistoryBoxStorageProvider),
      ),
    );

/// Durable backing store for the bounded generation history.
///
/// Records are stored independently so adding one result does not rewrite the
/// PNG bytes of every older result. A save writes the order after its records.
/// An unusable index is rebuilt from stored records before cleanup.
///
/// The box is lazy: restored images already hold their bytes, and a regular
/// box would read the whole file, dead frames included, into memory on open.
class GenerationHistoryStorageService {
  GenerationHistoryStorageService({
    this.enabled = true,
    GenerationHistoryBoxStorage boxStorage =
        const GenerationHistoryBoxStorage(),
  }) : _boxStorage = boxStorage;

  static const _orderKey = 'generation_history_v1_order';
  static const _recordPrefix = 'generation_history_v1_record_';
  static const _tag = 'GenerationHistory';
  static const maxEntries = 200;
  static const pageSize = 50;
  static const _limitKey = 'temporary_image_limit';
  static const _indexKey = 'generation_history_sizes';
  static const _exportsKey = 'generation_history_exports';

  final usage = ValueNotifier((
    count: 0,
    bytes: 0,
    limit: maxEntries,
    total: 0,
  ));
  final _details = <String, ({int bytes, String? batch, String? path})>{};
  final _exports = <String>{};
  List<String> _order = const [];
  int _limit = maxEntries;
  bool _initialized = false;
  final bool enabled;
  final GenerationHistoryBoxStorage _boxStorage;
  Future<void> _pending = Future<void>.value();
  final Set<String> _knownIds = <String>{};
  final Set<List<String>> _pendingSaveOrders = {};
  late final creations = CreationStore(_boxStorage, enabled: enabled);

  bool get _canAccessBox => enabled && _boxStorage.isOpen;

  bool contains(String id) => _order.contains(id);

  int pageOf(String id) => _order.indexOf(id) ~/ pageSize;

  bool referencesPath(String key, Set<String> removed) => _details.entries.any(
    (entry) =>
        !removed.contains(entry.key) &&
        entry.value.path != null &&
        galleryFilePathKey(entry.value.path!) == key,
  );

  Iterable<String> get recentFileIds =>
      _order.take(5).where((id) => _details[id]?.path != null);

  Future<String?> _savedPath(Object? path) async =>
      path is String && path.isNotEmpty && await File(path).exists()
      ? path
      : null;

  Future<void> _initialize(List<String> order) async {
    if (_initialized) return;
    _details.clear();
    _exports.clear();
    _limit = await _boxStorage.read(_limitKey) as int? ?? maxEntries;
    _exports.addAll(
      (await _boxStorage.read(_exportsKey) as List? ?? const []).cast<String>(),
    );
    final index = await _boxStorage.read(_indexKey) as Map? ?? const {};
    for (final id in order) {
      if (index[id] case [
        final int size,
        final String? batch,
        final String? path,
      ]) {
        _details[id] = (
          bytes: size,
          batch: batch,
          path: await _savedPath(path),
        );
        continue;
      }
      // 首次升级逐条读取旧记录，后续启动只需读取轻量索引和当前页。
      try {
        final record = await _boxStorage.read('$_recordPrefix$id');
        if (record is Map && record['bytes'] is List) {
          final path = record['filePath'];
          _details[id] = (
            bytes: (record['bytes'] as List).length,
            batch: record['batchId'] as String?,
            path: await _savedPath(path),
          );
        }
      } catch (error, stack) {
        AppLogger.e('跳过无法读取的历史图片索引', error, stack, _tag);
      }
    }
    _initialized = true;
    _publish(order);
  }

  bool _saved(String id) => _exports.contains(id) || _details[id]?.path != null;

  void _publish(List<String> order) {
    _order = order;
    final temporary = order.where(
      (id) => _details.containsKey(id) && !_saved(id),
    );
    usage.value = (
      count: temporary.length,
      bytes: temporary.fold<int>(0, (sum, id) => sum + _details[id]!.bytes),
      limit: _limit,
      total: order.length,
    );
  }

  // 历史按批次倒序展示，同批按输出顺序展示。淘汰时只反转批次顺序。
  Set<String> _evictions(
    List<String> order,
    Set<String> protected,
    Set<String>? clear,
  ) {
    final batches = <String, List<String>>{};
    for (final id in order) {
      (batches[_details[id]?.batch ?? id] ??= []).add(id);
    }
    final oldest = batches.values.toList().reversed.expand((batch) => batch);
    final evicted = <String>{};
    for (final saved in [false, true]) {
      final group = oldest.where(
        (id) => _details.containsKey(id) && _saved(id) == saved,
      );
      final eligible = group.where((id) => !protected.contains(id));
      final excess = group.length - (saved ? pageSize : _limit);
      if (excess > 0) evicted.addAll(eligible.take(excess));
      if (!saved && clear != null) {
        evicted.addAll(eligible.where(clear.contains));
      }
    }
    return evicted;
  }

  Set<String> get temporaryIds => _order.where((id) => !_saved(id)).toSet();

  Future<List<GeneratedImage>> page(int number) => _serialized(
    () => _readImages(_order.skip(number * pageSize).take(pageSize)),
  );

  Future<GeneratedImage?> find(String id) => _serialized(
    () async => contains(id) ? (await _readImages([id])).firstOrNull : null,
  );

  // Unindexed records can belong to an in-progress save.
  Future<List<GeneratedImage>> load() => _serialized(_load).then((images) {
    _knownIds.addAll(images.map((image) => image.id));
    return images;
  });

  Future<List<GeneratedImage>> _load() async {
    if (!_canAccessBox) return const [];
    await creations.initialize();

    final order = await _readOrRebuildOrder();
    await _initialize(order);
    final images = await _readImages(order.take(pageSize));

    final indexedKeys = order.map((id) => '$_recordPrefix$id').toSet();
    final staleKeys = _boxStorage
        .keysWithPrefix(_recordPrefix)
        .where((key) => !indexedKeys.contains(key))
        .toList();
    if (staleKeys.isNotEmpty) {
      await _boxStorage.deleteAll(staleKeys);
    }
    return images;
  }

  Future<List<GeneratedImage>> _readImages(Iterable<String> ids) async {
    final images = <GeneratedImage>[];
    for (final id in ids) {
      try {
        final raw = await _boxStorage.read('$_recordPrefix$id');
        if (raw is! Map) continue;
        final image = decodeRecord(id, raw);
        if (image != null) images.add(image);
      } catch (_) {
        AppLogger.w('Skipping invalid persisted generation image', _tag);
      }
    }

    return images;
  }

  Future<List<String>> _readOrRebuildOrder() async {
    final Object? raw;
    try {
      raw = await _boxStorage.read(_orderKey);
    } catch (_) {
      return _rebuildOrder(_boxStorage.keysWithPrefix(_recordPrefix));
    }
    if (raw is List) return raw.whereType<String>().toList(growable: false);
    final recordKeys = _boxStorage.keysWithPrefix(_recordPrefix);
    if (raw == null && recordKeys.isEmpty) return const [];
    return _rebuildOrder(recordKeys);
  }

  Future<List<String>> _rebuildOrder(List<String> recordKeys) async {
    final datedRecords = <({String id, DateTime createdAt})>[];
    final undatedIds = <String>[];
    for (final key in recordKeys) {
      final id = key.substring(_recordPrefix.length);
      final createdAt = await _readRecordCreatedAt(key);
      if (createdAt == null) {
        undatedIds.add(id);
      } else {
        datedRecords.add((id: id, createdAt: createdAt));
      }
    }
    datedRecords.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final order = [for (final record in datedRecords) record.id, ...undatedIds];
    await _boxStorage.put(_orderKey, order);
    AppLogger.e('Invalid persisted generation history order', null, null, _tag);
    return order;
  }

  Future<DateTime?> _readRecordCreatedAt(String key) async {
    try {
      final raw = await _boxStorage.read(key);
      final createdAt = raw is Map ? raw['createdAt'] : null;
      return createdAt is String ? DateTime.tryParse(createdAt) : null;
    } catch (_) {
      AppLogger.w('Skipping unreadable generation history record date', _tag);
      return null;
    }
  }

  Future<void> persistImages({
    required Iterable<GeneratedImage> changedImages,
    required List<String> order,
  }) => _write(changedImages: changedImages, order: order);

  Future<void> savePage({
    required List<GeneratedImage> changedImages,
    required List<String> order,
    required Set<String> protected,
    Set<String> removed = const {},
    Set<String>? clearTemporary,
    Set<String> exported = const {},
    int? limit,
    bool deferTrim = false,
  }) {
    if (!enabled) {
      return persistImages(changedImages: changedImages, order: order);
    }
    return _write(
      changedImages: changedImages,
      order: order,
      removed: removed,
      protected: protected,
      clearTemporary: clearTemporary,
      exported: exported,
      limit: limit,
      deferTrim: deferTrim,
    );
  }

  Future<void> _write({
    required Iterable<GeneratedImage> changedImages,
    required List<String> order,
    Set<String>? removed,
    Set<String> protected = const {},
    Set<String>? clearTemporary,
    Set<String> exported = const {},
    int? limit,
    bool deferTrim = false,
  }) {
    final records = <String, Map<String, dynamic>>{
      for (final image in changedImages)
        '$_recordPrefix${image.id}': encodeRecord(image),
    };
    final requestedOrder = List<String>.unmodifiable(order.toSet());
    // Capture what the caller could see before a queued restore finishes.
    final knownIdsAtSubmission = <String>{
      ..._knownIds,
      for (final pendingOrder in _pendingSaveOrders) ...pendingOrder,
    };
    _pendingSaveOrders.add(requestedOrder);

    return _enqueue(() async {
      if (!enabled) return;
      if (!_boxStorage.isOpen) throw const FileSystemException('历史存储未打开');
      await creations.initialize();

      final previousOrder = await _readOrRebuildOrder();
      await _initialize(previousOrder);
      if (limit != null) {
        if (limit < 1) throw ArgumentError.value(limit);
        await _boxStorage.put(_limitKey, limit);
        _limit = limit;
      }
      // 分页调用只提交新增和明确删除的项，翻页和保存都不能改变原顺序。
      final candidates = removed == null
          ? <String>{
              ...requestedOrder,
              ...previousOrder.where(
                (id) => !knownIdsAtSubmission.contains(id),
              ),
            }.toList()
          : [
              ...requestedOrder.where(
                (id) =>
                    records.containsKey('$_recordPrefix$id') &&
                    !previousOrder.contains(id),
              ),
              ...previousOrder.where((id) => !removed.contains(id)),
            ];
      if (records.isNotEmpty) {
        await _boxStorage.putAll(records);
      }
      for (final image in changedImages) {
        _details[image.id] = (
          bytes: image.bytes.length,
          batch: image.batchId,
          path: await _savedPath(image.filePath),
        );
      }
      _exports.addAll(exported.where(candidates.contains));
      final expired = deferTrim && clearTemporary == null
          ? <String>{}
          : _evictions(candidates, protected, clearTemporary);
      final boundedOrder = candidates
          .where((id) => !expired.contains(id))
          .toList();
      await _boxStorage.put(_orderKey, boundedOrder);

      final retained = boundedOrder.toSet();
      _details.removeWhere((id, _) => !retained.contains(id));
      _exports.retainAll(retained);
      if (_exports.isNotEmpty ||
          exported.isNotEmpty ||
          _boxStorage.keysWithPrefix(_exportsKey).isNotEmpty) {
        await _boxStorage.put(_exportsKey, _exports.toList());
      }
      if (boundedOrder.length > pageSize ||
          _boxStorage.keysWithPrefix(_indexKey).isNotEmpty) {
        await _boxStorage.put(_indexKey, {
          for (final entry in _details.entries)
            entry.key: [entry.value.bytes, entry.value.batch, entry.value.path],
        });
      }
      _publish(boundedOrder);
      _knownIds
        ..addAll(requestedOrder)
        ..retainAll(retained);
      final evictedKeys = {
        ...previousOrder,
        ...expired,
      }.difference(retained).map((id) => '$_recordPrefix$id').toList();
      if (evictedKeys.isNotEmpty) {
        await _boxStorage.deleteAll(evictedKeys);
        if (clearTemporary != null || limit != null) {
          await _boxStorage.compact();
        }
      }
    }).whenComplete(() {
      _pendingSaveOrders.remove(requestedOrder);
    });
  }

  Future<void> clear() => _enqueue(() async {
    if (!_canAccessBox) return;
    await creations.initialize();
    await _boxStorage.put(_orderKey, const <String>[]);
    await _boxStorage.deleteAll([_indexKey, _exportsKey]);
    _details.clear();
    _exports.clear();
    _publish(const []);
    _knownIds.clear();
    final keys = _boxStorage.keysWithPrefix(_recordPrefix);
    if (keys.isNotEmpty) await _boxStorage.deleteAll(keys);
  });

  /// 用 [remap] 改写已保存记录里的 `filePath`，返回被改写的条数。
  ///
  /// 只更新路径发生变化的记录，不触碰其余记录的图片字节。
  Future<int> remapFilePaths(String Function(String filePath) remap) {
    var changed = 0;
    return _serialized(() async {
      if (!_canAccessBox) return;
      final updates = <String, Object?>{};
      for (final key in _boxStorage.keysWithPrefix(_recordPrefix)) {
        final raw = await _boxStorage.read(key);
        if (raw is! Map) continue;
        final filePath = raw['filePath'];
        if (filePath is! String || filePath.isEmpty) continue;
        final remapped = remap(filePath);
        if (remapped == filePath) continue;
        updates[key] = <dynamic, dynamic>{...raw, 'filePath': remapped};
      }
      if (updates.isNotEmpty) {
        await _boxStorage.putAll(updates);
        await _boxStorage.deleteAll([_indexKey]);
        _initialized = false;
      }
      changed = updates.length;
    }).then((_) => changed);
  }

  Future<void> flush() => _pending;

  // 仅记录已经结算、电脑尚未确认收到回执的编号。重连绝不重发生成请求。
  Future<List<String>> pendingReceipts(String target, List<String> delivered) =>
      _serialized(() async {
        if (!_canAccessBox) return <String>[];
        final prefix = 'delivery/$target/';
        if (delivered.isNotEmpty) {
          await _boxStorage.putAll({
            for (final id in delivered) '$prefix$id': true,
          });
        }
        return _boxStorage
            .keysWithPrefix(prefix)
            .map((key) => key.substring(prefix.length))
            .toList();
      });

  Future<void> confirmReceipts(String target, List<String> resources) =>
      _serialized(
        () => _boxStorage.deleteAll([
          for (final id in resources) 'delivery/$target/$id',
        ]),
      );

  Future<void> _enqueue(Future<void> Function() operation) => _serialized(
    operation,
    onError: (error, _) => AppLogger.e(
      'Failed to persist generation history (${error.runtimeType})',
      null,
      null,
      _tag,
    ),
  );

  Future<T> _serialized<T>(
    Future<T> Function() operation, {
    void Function(Object error, StackTrace stackTrace)? onError,
  }) {
    final next = _pending.then((_) => operation());
    _pending = next.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        onError?.call(error, stackTrace);
      },
    );
    return next;
  }

  static Map<String, dynamic> encodeRecord(GeneratedImage image) {
    return <String, dynamic>{
      'bytes': image.bytes,
      'width': image.width,
      'height': image.height,
      'createdAt': image.createdAt.toIso8601String(),
      if (image.batchId case final batch?) 'batchId': batch,
      'kind': image.kind.name,
      'metadata': image.metadata == null
          ? null
          : jsonEncode(image.metadata!.toJson()),
      if (image.computerReceipt case final receipt?)
        'computerReceipt': jsonEncode(receipt.toJson()),
      'fixedTagUsageSnapshot': image.fixedTagUsageSnapshot == null
          ? null
          : jsonEncode(image.fixedTagUsageSnapshot!.toJson()),
      'preserveOriginalBytesOnSave': image.preserveOriginalBytesOnSave,
      'fileNameSuffix': image.fileNameSuffix,
      'filePath': image.filePath,
    };
  }

  static GeneratedImage? decodeRecord(String id, Map<dynamic, dynamic> raw) {
    final rawBytes = raw['bytes'];
    final bytes = rawBytes is Uint8List
        ? rawBytes
        : rawBytes is List<int>
        ? Uint8List.fromList(rawBytes)
        : null;
    if (bytes == null || bytes.isEmpty) return null;

    final width = raw['width'];
    final height = raw['height'];
    if (width is! int || width <= 0 || height is! int || height <= 0) {
      return null;
    }

    final createdAt =
        DateTime.tryParse(raw['createdAt'] as String? ?? '') ?? DateTime.now();
    final kindName = raw['kind'] as String?;
    final kind = GeneratedImageKind.values.firstWhere(
      (value) => value.name == kindName,
      orElse: () => GeneratedImageKind.completed,
    );

    return GeneratedImage(
      id: id,
      bytes: bytes,
      width: width,
      height: height,
      createdAt: createdAt,
      batchId: raw['batchId'] as String?,
      kind: kind,
      metadata: _decodeOptionalJson(raw, 'metadata', NaiImageMetadata.fromJson),
      computerReceipt: _decodeOptionalJson(
        raw,
        'computerReceipt',
        LocalGenerationReceipt.fromJson,
      ),
      fixedTagUsageSnapshot: _decodeOptionalJson(
        raw,
        'fixedTagUsageSnapshot',
        FixedTagUsageSnapshot.fromJson,
      ),
      preserveOriginalBytesOnSave:
          raw['preserveOriginalBytesOnSave'] as bool? ?? false,
      fileNameSuffix: raw['fileNameSuffix'] as String? ?? '',
      filePath: raw['filePath'] as String?,
    );
  }

  static T? _decodeOptionalJson<T>(
    Map<dynamic, dynamic> raw,
    String field,
    T Function(Map<String, dynamic>) decode,
  ) {
    final value = raw[field];
    if (value is! String || value.isEmpty) return null;
    try {
      final decoded = jsonDecode(value);
      return decoded is Map<String, dynamic> ? decode(decoded) : null;
    } catch (_) {
      AppLogger.w('Invalid optional generation history field $field', _tag);
      return null;
    }
  }
}
