import 'dart:convert';

import 'package:uuid/uuid.dart';

import '../../../../core/storage/secure_storage_service.dart';
import '../../../model_catalog/model_catalog.dart';
import '../../data/datasources/remote/local_image_api.dart';

final class ComputerConnection {
  ComputerConnection(this.storage);
  final SecureStorageService Function() storage;
  static const _key = 'theworld.connection';
  String address = '';
  String code = '';
  String? target;
  ModelCatalog? catalog;
  LocalImageApi? get api => catalog?.api;
  final receipts = <String, LocalGenerationReceipt>{};
  // 仅复用本次连接签发且仍由客户端持有的图片。
  var resources = Expando<String>();
  final agentJobs = <String, Map<String, dynamic>?>{};
  bool _closed = false;

  Future<String?> saved() => storage().read(_key);

  Future<void> reconnect(String saved) async {
    final data = jsonDecode(saved) as Map<String, dynamic>;
    address = data['address'] as String;
    code = data['code'] as String;
    target = data['target'] as String?;
    await _open(address, code);
    if (_closed) return;
    if (target == null) await _save(const Uuid().v4());
  }

  Future<bool> connect(String nextAddress, String nextCode) async {
    final changed = address != nextAddress || code != nextCode;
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
    try {
      final loaded = await ModelCatalog.load(next);
      if (_closed) return;
      api?.close();
      receipts.clear();
      resources = Expando<String>();
      if (address != nextAddress || code != nextCode) agentJobs.clear();
      catalog = loaded;
      address = nextAddress;
      code = nextCode;
    } finally {
      if (api != next) next.close();
    }
  }

  Future<void> refresh() async {
    catalog = await ModelCatalog.load(api!);
  }

  void close() {
    _closed = true;
    api?.close();
  }
}
