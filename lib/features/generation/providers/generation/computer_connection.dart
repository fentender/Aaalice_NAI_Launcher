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
  final _candidateReceipts = <String, LocalGenerationReceipt?>{};
  bool _closed = false;

  String _peerKeyFor(String addr, String secret) =>
      sha256.convert(utf8.encode(jsonEncode([addr.trim(), secret]))).toString();

  String? resourceFor(Uint8List bytes) => _resources[bytes];

  LocalGenerationReceipt? receiptFor(String resource) =>
      _candidateReceipts[resource];

  void checkCurrent(LocalImageApi connection) {
    if (_closed || api != connection) {
      throw const FormatException('已更换电脑连接');
    }
  }

  void checkCandidates(LocalImageApi connection, Iterable<String> resources) {
    checkCurrent(connection);
    if (!resources.every(_candidateReceipts.containsKey)) {
      throw const FormatException('包含尚未查收的助手候选资源');
    }
  }

  void rememberResources(
    LocalImageApi connection,
    Iterable<(Uint8List, String)> resources,
  ) {
    if (_closed || api != connection) return;
    for (final (bytes, id) in resources) {
      _resources[bytes] = id;
    }
  }

  void rememberAgentOutputs(
    LocalImageApi connection,
    Map<String, dynamic> result, {
    Map<String, dynamic>? source,
  }) {
    checkCurrent(connection);
    if (result['status'] != 'completed') return;
    final receipt =
        result.containsKey('workflow') &&
            (result['canvas'] as Map?)?['operation'] != 'img2video'
        ? LocalGenerationReceipt.fromJson({
            ...result,
            if (source != null) 'upscaleSource': source,
          })
        : null;
    for (final group in (result['outputs'] as Map).values) {
      for (final item in group as List) {
        if (item case {
          'resource': final String id,
          'type': 'image' || 'mask',
        }) {
          _candidateReceipts[id] = receipt;
        }
      }
    }
  }

  Future<String?> saved() => storage().read(_key);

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
    await _open(
      address,
      code,
      target ?? const Uuid().v4(),
      persist: target == null,
    );
  }

  Future<bool> connect(String nextAddress, String nextCode) async {
    final changed = address != nextAddress || code != nextCode;
    await _open(
      nextAddress,
      nextCode,
      changed ? const Uuid().v4() : target ?? const Uuid().v4(),
      persist: true,
    );
    return !_closed && changed;
  }

  Future<void> _open(
    String nextAddress,
    String nextCode,
    String nextTarget, {
    required bool persist,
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
      if (persist) {
        await storage().write(
          _key,
          jsonEncode({
            'address': nextAddress,
            'code': nextCode,
            'target': nextTarget,
          }),
        );
        if (_closed) return;
      }
      api?.close();
      _candidateReceipts.clear();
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
    _candidateReceipts.clear();
    _resources = Expando<String>();
  }
}
