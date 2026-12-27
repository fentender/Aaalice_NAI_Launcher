import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:hive_ce/hive.dart';
import 'package:synchronized/synchronized.dart';

import '../../../../infrastructure/gateway/local_image_api.dart';
import '../../../../infrastructure/storage/secure_storage_service.dart';

typedef StoredAgentDelivery = ({
  List<String> resources,
  Map<String, dynamic> metadata,
});

/// 任务、候选和待交付各自按键持久化，普通进度查询不改写历史索引。
final class ComputerAgentJobs {
  ComputerAgentJobs(this._storage);

  static const boxName = 'theworld_computer_agent_jobs';
  static const _cipherKey = 'theworld.computerAgentJobsKey';
  static const _legacyDirectory = 'theworld.agentJobDirectory';
  final SecureStorageService _storage;
  static final _lock = Lock();
  Box<String>? _box;

  String _job(String target, String id) => 'job/$target/$id';
  String _receipt(String target, String id) => 'receipt/$target/$id';
  String _candidate(String target, String id) => 'candidate/$target/$id';
  String _delivery(String session, String target, String id) =>
      'delivery/$target/${sha256.convert(utf8.encode(jsonEncode([session, id])))}';

  Future<Box<String>> _open() async {
    if (_box case final opened? when opened.isOpen) return opened;
    var encoded = await _storage.read(_cipherKey);
    if (encoded == null) {
      if (await Hive.boxExists(boxName)) {
        throw const FormatException('电脑任务索引密钥不存在');
      }
      encoded = base64Encode(Hive.generateSecureKey());
      await _storage.write(_cipherKey, encoded);
    }
    final box = await Hive.openBox<String>(
      boxName,
      encryptionCipher: HiveAesCipher(base64Decode(encoded)),
      crashRecovery: false,
    );
    await _migrateLegacy(box);
    return _box = box;
  }

  Future<void> _migrateLegacy(Box<String> box) async {
    final raw = await _storage.read(_legacyDirectory);
    if (raw == null) return;
    final directory = _decode(raw);
    final target = directory['target'] as String;
    for (final request in (directory['jobs'] as List).cast<String>()) {
      final oldKey = 'theworld.agentJob.$request';
      final previous = await _storage.read(oldKey);
      if (previous == null) continue;
      final data = _decode(previous);
      final accepted = data['job'] as String?;
      final key = _job(target, request);
      if (!box.containsKey(key)) {
        await box.putAll({
          key: previous,
          if (accepted != null) _receipt(target, accepted): request,
        });
      }
      if (accepted != null) {
        await _storage.delete('theworld.agentJobReceipt.$target.$accepted');
      }
      await _storage.delete(oldKey);
    }
    await _storage.delete(_legacyDirectory);
  }

  Future<bool> _hasStorage() async =>
      _box != null ||
      await _storage.read(_cipherKey) != null ||
      await _storage.read(_legacyDirectory) != null;

  Future<void> forgetTarget(String target) => _lock.synchronized(() async {
    if (!await _hasStorage()) return;
    final box = await _open();
    final keys = box.keys.cast<String>().where(
      (key) => key.split('/')[1] == target,
    );
    await box.deleteAll(keys.toList());
  });

  Future<void> reserve(
    String target,
    String requestId,
    Map<String, dynamic>? source, {
    String? sessionId,
  }) => _lock.synchronized(() async {
    final box = await _open();
    await box.put(
      _job(target, requestId),
      jsonEncode({
        if (sessionId != null) 'session': sessionId,
        if (source != null) 'source': source,
      }),
    );
  });

  Future<void> accept(String target, String requestId, String id) =>
      _lock.synchronized(() async {
        final box = await _open();
        final key = _job(target, requestId);
        final data = _read(box, key)!;
        await box.putAll({
          key: jsonEncode({...data, 'job': id, 'confirmed': true}),
          _receipt(target, id): requestId,
        });
      });

  Future<ComputerAgentJob?> find(String target, String id) =>
      _lock.synchronized(() async {
        final box = await _open();
        final requestId = box.get(_receipt(target, id)) ?? id;
        final data = _read(box, _job(target, requestId));
        if (data == null) return null;
        return ComputerAgentJob(
          requestId: requestId,
          acceptedId: data['job'] as String?,
          confirmed: data['confirmed'] == true,
          source: data['source'] as Map<String, dynamic>?,
        );
      });

  Future<void> observe(
    String target,
    String requestId,
    Map<String, dynamic> result,
  ) => _lock.synchronized(() async {
    final box = await _open();
    final key = _job(target, requestId);
    final data = _read(box, key);
    if (data == null) return;
    final status = result['status'];
    final alreadyTerminal = data['terminal'] == true;
    if (alreadyTerminal &&
        (data.containsKey('resources') || status != 'completed')) {
      return;
    }
    final terminal =
        status == 'completed' || status == 'failed' || status == 'cancelled';
    if (terminal &&
        (status != 'completed' ||
            (!alreadyTerminal && data['ownerReleased'] == true))) {
      // 终态已经交给当前查询，失败或已放弃的任务没有候选可供恢复。
      await box.deleteAll(_jobKeys(box, target, requestId));
      return;
    }
    if (!terminal && data['confirmed'] == true) return;
    data['confirmed'] = true;
    final updates = <String, String>{};
    if (terminal) {
      data['terminal'] = true;
      final source = data.remove('source');
      if (status == 'completed') {
        final resources = <String>[];
        final candidates = <String>[];
        for (final group in (result['outputs'] as Map).values) {
          for (final item in group as List) {
            if (item case {
              'type': 'image' || 'mask' || 'video',
              'resource': final String id,
            }) {
              resources.add(id);
              if (item['type'] != 'video') candidates.add(id);
            }
          }
        }
        data['resources'] = resources;
        for (final id in resources) {
          updates[_candidate(target, id)] = requestId;
        }
        if (candidates.isNotEmpty) {
          data['candidates'] = candidates;
          final hasIdentity =
              (result['model_id'] is String && result['operation'] is String) ||
              result.containsKey('workflow');
          if (!data.containsKey('receipt') && hasIdentity) {
            data['receipt'] = LocalGenerationReceipt.fromJson({
              ...result,
              if (source != null) 'upscaleSource': source,
            }).toJson();
          }
        }
      }
    }
    updates[key] = jsonEncode(data);
    await box.putAll(updates);
  });

  Map<String, dynamic>? _resourceOwner(
    Box<String> box,
    String target,
    String id,
  ) {
    final alias = box.get(_candidate(target, id));
    return alias == null ? null : _read(box, _job(target, alias));
  }

  Future<void> checkResources(String target, Set<String> resources) async {
    if (resources.isEmpty) return;
    await _lock.synchronized(() async {
      final box = await _open();
      if (resources.any((id) => _resourceOwner(box, target, id) == null)) {
        throw const FormatException('包含不属于当前配对的助手资源');
      }
    });
  }

  Future<void> linkImages(String target, Map<String, String> images) =>
      _lock.synchronized(() async {
        final box = await _open();
        for (final entry in images.entries) {
          final alias = box.get(_candidate(target, entry.key));
          if (alias == null) continue;
          final key = _job(target, alias);
          final owner = _read(box, key)!;
          (owner['localImages'] ??= <String, dynamic>{})[entry.key] =
              entry.value;
          await box.put(key, jsonEncode(owner));
        }
      });

  Future<String?> localImage(String target, String resource) =>
      _lock.synchronized(() async {
        final owner = _resourceOwner(await _open(), target, resource);
        return owner?['localImages']?[resource] as String?;
      });

  Future<Map<String, LocalGenerationReceipt?>> candidateReceipts(
    String target,
    Iterable<String> resources,
  ) => _lock.synchronized(() async {
    final box = await _open();
    final receipts = <String, LocalGenerationReceipt?>{};
    for (final id in resources) {
      final owner = _resourceOwner(box, target, id);
      if (owner == null ||
          (owner['candidates'] as List?)?.contains(id) != true) {
        continue;
      }
      final receipt = owner['receipt'] as Map<String, dynamic>?;
      receipts[id] = receipt == null
          ? null
          : LocalGenerationReceipt.fromJson(receipt);
    }
    return receipts;
  });

  Future<void> forget(String target, String requestId) =>
      _lock.synchronized(() async {
        final box = await _open();
        await box.deleteAll(_jobKeys(box, target, requestId));
      });

  List<String> _jobKeys(Box<String> box, String target, String id) {
    final key = _job(target, id);
    final data = _read(box, key);
    if (data == null) return const [];
    return [
      if (data['job'] case final String accepted) _receipt(target, accepted),
      for (final resource
          in (data['resources'] as List? ??
                  data['candidates'] as List? ??
                  const [])
              .cast<String>())
        _candidate(target, resource),
      key,
    ];
  }

  Future<void> rememberDelivery(
    String session,
    String target,
    String id,
    List<String> resources,
    Map<String, dynamic> metadata, {
    void Function()? ensureCurrent,
  }) => _lock.synchronized(() async {
    final box = await _open();
    ensureCurrent?.call();
    final key = _delivery(session, target, id);
    if (resources.isEmpty ||
        resources.any(
          (id) =>
              (_resourceOwner(box, target, id)?['candidates'] as List?)
                  ?.contains(id) !=
              true,
        )) {
      throw const FormatException('包含尚未查收的助手候选资源');
    }
    final existing = _read(box, key);
    if (existing != null) {
      if (existing['completed'] == true) {
        throw const FormatException('这次交付已经完成');
      }
      if (jsonEncode(existing['resources']) != jsonEncode(resources)) {
        throw const FormatException('交付重试不能替换候选资源');
      }
    }
    await box.put(
      key,
      jsonEncode({
        'session': session,
        'resources': resources,
        'metadata': metadata,
      }),
    );
  });

  Future<StoredAgentDelivery?> findDelivery(
    String session,
    String target,
    String id,
  ) => _lock.synchronized(() async {
    final box = await _open();
    final data = _read(box, _delivery(session, target, id));
    if (data == null || data['completed'] == true) return null;
    return (
      resources: List<String>.unmodifiable(
        (data['resources'] as List).cast<String>(),
      ),
      metadata: Map<String, dynamic>.unmodifiable(
        data['metadata'] as Map<String, dynamic>,
      ),
    );
  });

  Future<List<String>> finishDelivery(
    String session,
    String target,
    String id,
  ) => _lock.synchronized(() async {
    final box = await _open();
    final key = _delivery(session, target, id);
    final data = _read(box, key);
    if (data == null || data['completed'] == true) return <String>[];
    final resources = (data['resources'] as List).cast<String>();
    // 完成交付只保留调用去重标记，释放媒体引用和导出信息。
    await box.put(key, jsonEncode({'session': session, 'completed': true}));
    final aliases = resources
        .map((resource) => box.get(_candidate(target, resource)))
        .whereType<String>()
        .toSet();
    final releasedOwners = <String, List<String>>{};
    for (final alias in aliases) {
      final job = _read(box, _job(target, alias));
      if (job == null ||
          job['terminal'] != true ||
          job['ownerReleased'] != true) {
        continue;
      }
      releasedOwners[alias] = (job['candidates'] as List).cast<String>();
    }
    final retained = {
      for (final other in box.keys.cast<String>().where(
        (key) => key.startsWith('delivery/$target/'),
      ))
        ...(_read(box, other)!['resources'] as List? ?? const [])
            .cast<String>(),
    };
    final released = <String>[];
    final finished = resources.where((id) => !retained.contains(id)).toSet();
    for (final MapEntry(key: alias, value: candidates)
        in releasedOwners.entries) {
      if (!candidates.any(retained.contains)) {
        finished.addAll(candidates);
        released.addAll(_jobKeys(box, target, alias));
      }
    }
    await box.deleteAll(released);
    return finished.toList();
  });

  Future<Map<String, List<String>>> forgetSession(String session) =>
      _lock.synchronized(() async {
        final finished = <String, List<String>>{};
        if (!await _hasStorage()) return finished;
        final box = await _open();
        final keys = box.keys.cast<String>().toList();
        final removals = <String>[];
        final retained = <(String, String)>{};
        final pending = <String, String>{};
        for (final key in keys.where((key) => key.startsWith('delivery/'))) {
          final data = _read(box, key)!;
          if (data['session'] == session) {
            removals.add(key);
          } else if (data['completed'] != true) {
            final target = key.split('/')[1];
            for (final resource in (data['resources'] as List).cast<String>()) {
              retained.add((target, resource));
            }
          }
        }
        for (final key in keys.where((key) => key.startsWith('job/'))) {
          final data = _read(box, key)!;
          final alreadyReleased = data['ownerReleased'] == true;
          if (data['session'] != session && !alreadyReleased) continue;
          if (data['terminal'] != true) {
            if (!alreadyReleased) {
              pending[key] = jsonEncode({...data, 'ownerReleased': true});
            }
            continue;
          }
          final [_, target, id] = key.split('/');
          final references = (data['candidates'] as List? ?? const [])
              .cast<String>();
          if (references.any(
            (resource) => retained.contains((target, resource)),
          )) {
            if (!alreadyReleased) {
              pending[key] = jsonEncode({...data, 'ownerReleased': true});
            }
            continue;
          }
          (finished[target] ??= []).addAll(references);
          removals.addAll(_jobKeys(box, target, id));
        }
        await box.putAll(pending);
        await box.deleteAll(removals);
        return finished;
      });

  static Map<String, dynamic> _decode(String value) =>
      jsonDecode(value) as Map<String, dynamic>;

  static Map<String, dynamic>? _read(Box<String> box, String key) {
    final value = box.get(key);
    return value == null ? null : _decode(value);
  }
}

final class ComputerAgentJob {
  const ComputerAgentJob({
    required this.requestId,
    required this.acceptedId,
    required this.confirmed,
    required this.source,
  });
  final String requestId;
  final String? acceptedId;
  final bool confirmed;
  final Map<String, dynamic>? source;
  String get lookupId => acceptedId ?? requestId;
}
