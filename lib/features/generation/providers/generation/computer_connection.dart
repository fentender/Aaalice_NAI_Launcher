import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

import '../../../../infrastructure/storage/secure_storage_service.dart';
import '../../../model_catalog/model_catalog.dart';
import '../../../model_catalog/showroom_cache.dart';
import '../../../../infrastructure/gateway/local_image_api.dart';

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
  // 仅复用本次连接签发且仍由客户端持有的图片。
  var _resources = Expando<String>();
  bool _closed = false;

  String _peerKeyFor(String addr, String secret) =>
      sha256.convert(utf8.encode(jsonEncode([addr.trim(), secret]))).toString();

  String? resourceFor(Uint8List bytes) => _resources[bytes];

  void checkCurrent(LocalImageApi connection) {
    if (_closed || api != connection) {
      throw const FormatException('已更换电脑连接');
    }
  }

  void rememberResources(
    LocalImageApi connection,
    Iterable<(Uint8List, String)> resources,
  ) {
    if (_closed || api != connection) return;
    for (final (bytes, id) in resources) {
      // 临时资源交付后随时可能被回收。已有原图时直接随下一次请求上传。
      if (id.startsWith('fifo_')) continue;
      _resources[bytes] = id;
    }
  }

  Future<String?> saved() => storage().read(_key);

  static String _pairingKey(String address, String code) => sha256
      .convert(utf8.encode(jsonEncode([address.trim(), code])))
      .toString();

  static Map<String, String> _savedTargets(Map<String, dynamic>? data) {
    if (data == null) return {};
    final targets = Map<String, String>.from(
      data['targets'] as Map? ?? const {},
    );
    // 已配对的旧记录没有索引，继续使用它已分配的身份。
    if (data case {
      'address': final String address,
      'code': final String code,
      'target': final String target,
    }) {
      targets[_pairingKey(address, code)] = target;
    }
    return targets;
  }

  Future<void> reconnect(String saved, {void Function()? onCached}) async {
    final data = jsonDecode(saved) as Map<String, dynamic>;
    address = data['address'] as String;
    code = data['code'] as String;
    target = data['target'] as String?;
    // 重连期间先挂上本地目录快照，保证模型展厅秒开且无需等网络。
    cachedCatalog ??= await ModelCatalog.fromCache(
      _cache,
      _peerKeyFor(address, code),
    );
    if (cachedCatalog != null) onCached?.call();
    final targets = _savedTargets(data);
    final id =
        target ??
        targets.putIfAbsent(_pairingKey(address, code), const Uuid().v4);
    await _open(
      address,
      code,
      id,
      saveTargets: target == null ? targets : null,
    );
  }

  Future<void> connect(String nextAddress, String nextCode) async {
    final previous = await saved();
    final targets = _savedTargets(
      previous == null ? null : jsonDecode(previous) as Map<String, dynamic>,
    );
    final id = targets.putIfAbsent(
      _pairingKey(nextAddress, nextCode),
      const Uuid().v4,
    );
    await _open(nextAddress, nextCode, id, saveTargets: targets);
  }

  Future<void> _open(
    String nextAddress,
    String nextCode,
    String nextTarget, {
    Map<String, String>? saveTargets,
  }) async {
    final next = LocalImageApi(nextAddress, nextCode);
    final peerKey = _peerKeyFor(nextAddress, nextCode);
    final samePeer = address == nextAddress && code == nextCode;
    try {
      // 换电脑时等待新连接成功后再替换目录，失败不能污染原电脑的离线快照。
      final baseline = samePeer
          ? activeCatalog
          : await ModelCatalog.fromCache(_cache, peerKey);
      final loaded = await ModelCatalog.load(
        next,
        existing: baseline,
        cache: _cache,
        peerKey: peerKey,
      );
      if (_closed) return;
      if (saveTargets != null) {
        await storage().write(
          _key,
          jsonEncode({
            'address': nextAddress,
            'code': nextCode,
            'target': nextTarget,
            'targets': saveTargets,
          }),
        );
        if (_closed) return;
      }
      api?.close();
      _resources = Expando<String>();
      catalog = loaded;
      cachedCatalog = null;
      address = nextAddress;
      code = nextCode;
      target = nextTarget;
    } finally {
      if (api != next) next.close();
    }
  }

  Future<void> refresh() async {
    final connection = api!;
    final next = await ModelCatalog.load(
      connection,
      existing: catalog,
      cache: _cache,
      peerKey: _peerKeyFor(address, code),
    );
    checkCurrent(connection);
    catalog = next;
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
    _resources = Expando<String>();
  }
}
