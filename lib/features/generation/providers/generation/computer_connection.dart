import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

import '../../../../core/storage/secure_storage_service.dart';
import '../../../model_catalog/model_catalog.dart';
import '../../../model_catalog/showroom_cache.dart';
import '../../data/datasources/remote/local_image_api.dart';

final class ComputerConnection {
  ComputerConnection(this.storage, {ShowroomCache? cache})
    : _cache = cache ?? ShowroomCache.instance;

  final SecureStorageService Function() storage;
  final ShowroomCache _cache;
  static const _key = 'theworld.connection';
  String address = '';
  String code = '';
  String? target;
  ModelCatalog? catalog;
  ModelCatalog? cachedCatalog;
  LocalImageApi? get api => catalog?.api;
  ModelCatalog? get activeCatalog => catalog ?? cachedCatalog;
  final receipts = <String, LocalGenerationReceipt>{};
  // 仅复用本次连接签发且仍由客户端持有的图片。
  var resources = Expando<String>();
  final agentJobs = <String, Map<String, dynamic>?>{};
  bool _closed = false;

  String _peerKeyFor(String addr, String secret) =>
      sha256.convert(utf8.encode(jsonEncode([addr.trim(), secret]))).toString();

  Future<String?> saved() => storage().read(_key);

  Future<void> reconnect(String saved, {void Function()? onCached}) async {
    final data = jsonDecode(saved) as Map<String, dynamic>;
    address = data['address'] as String;
    code = data['code'] as String;
    target = data['target'] as String?;
    // 重连期间先挂上本地目录快照，保证模型展厅秒开且无需等网络。
    cachedCatalog = await ModelCatalog.fromCache(
      _cache,
      _peerKeyFor(address, code),
    );
    if (cachedCatalog != null) onCached?.call();
    await _open(address, code);
    if (_closed) return;
    if (target == null) await _save(const Uuid().v4());
  }

  Future<bool> connect(String nextAddress, String nextCode) async {
    final changed = address != nextAddress || code != nextCode;
    if (changed) {
      cachedCatalog = await ModelCatalog.fromCache(
        _cache,
        _peerKeyFor(nextAddress, nextCode),
      );
    }
    await _open(nextAddress, nextCode);
    if (_closed) return false;
    await _save(changed ? const Uuid().v4() : target ?? const Uuid().v4());
    return changed;
  }

  Future<void> _save(String id) async {
    target = id;
    await storage().write(
      _key,
      jsonEncode({'address': address, 'code': code, 'target': id}),
    );
  }

  Future<void> _open(String nextAddress, String nextCode) async {
    final next = LocalImageApi(nextAddress, nextCode);
    final peerKey = _peerKeyFor(nextAddress, nextCode);
    final samePeer = address == nextAddress && code == nextCode;
    final baseline = samePeer
        ? (catalog ?? cachedCatalog)
        : (cachedCatalog?.peerKey == peerKey ? cachedCatalog : null);
    try {
      final loaded = await ModelCatalog.load(
        next,
        existing: baseline,
        cache: _cache,
        peerKey: peerKey,
      );
      if (_closed) return;
      api?.close();
      receipts.clear();
      resources = Expando<String>();
      if (!samePeer) agentJobs.clear();
      catalog = loaded;
      cachedCatalog = null;
      address = nextAddress;
      code = nextCode;
    } finally {
      if (api != next) next.close();
    }
  }

  Future<void> refresh() async {
    catalog = await ModelCatalog.load(
      api!,
      existing: catalog,
      cache: _cache,
      peerKey: _peerKeyFor(address, code),
    );
  }

  void patchCard(Map<String, dynamic> card) {
    final current = catalog;
    if (current != null) {
      catalog = current.withUpdatedCard(card);
    }
  }

  void close() {
    _closed = true;
    api?.close();
  }
}
