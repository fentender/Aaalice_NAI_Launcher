import 'dart:convert';
import 'dart:typed_data';

import 'package:uuid/uuid.dart';

import '../../../../infrastructure/gateway/local_image_api.dart';
import 'computer_connection.dart';
import 'generation_models.dart';
import 'generation_outcome.dart';

typedef RegisterComputerBatch =
    Future<List<GeneratedImage>> Function(
      List<(Uint8List, LocalGenerationReceipt?)> images, {
      String? batchId,
      Uint8List? source,
    });

final class ComputerDelivery {
  ComputerDelivery(this._connection, this._register, this._localImage);

  final ComputerConnection _connection;
  final RegisterComputerBatch _register;
  final Future<Uint8List?> Function(String) _localImage;

  final _running = <String, Future<List<GeneratedImage>>>{};

  Future<List<GeneratedImage>> deliverAgent(
    LocalImageApi api,
    List<String> resources, {
    required String deliveryId,
    Uint8List? source,
    required Map<String, LocalGenerationReceipt?> receipts,
  }) {
    // 显式交付只能使用通过本机助手任务查收的候选；下载重试仍使用本次选择。
    final selected = List<String>.unmodifiable(resources);
    _connection.checkCurrent(api);
    if (!selected.every(receipts.containsKey)) {
      throw const FormatException('包含尚未查收的助手候选资源');
    }
    final selection = jsonEncode([_connection.target, deliveryId, ...selected]);
    // 同一交付重试使用原批次，新调用可再次选择相同候选。
    final batch = const Uuid().v5(Namespace.url.value, 'agent/$selection');
    return _running.putIfAbsent(batch, () async {
      try {
        return await _downloadAndRegister(
          api,
          selected,
          source: source,
          batchId: batch,
          candidateReceipts: receipts,
        );
      } finally {
        _running.remove(batch);
      }
    });
  }

  // 收取具名输出。纯图片单组交给画布，其余结果在面板内按输出 ID 分组。
  Future<GenerationRunCompleted> collect(
    LocalImageApi api,
    Map<String, dynamic> outputs,
    Map<String, dynamic> names,
    LocalGenerationReceipt? receipt,
    Uint8List? source,
    String batchId, {
    void Function()? onSaving,
  }) async {
    // 输出名称取自本次任务，工作流重新发布或下架后仍能恢复同一组结果。
    final groups = outputs.map(
      (key, value) => MapEntry(
        '${names[key] as String} ($key)',
        (value as List).cast<Object>(),
      ),
    );
    final resources = <String>[];
    for (final item in groups.values.expand((items) => items)) {
      if (item case {'resource': final String id, 'type': 'image' || 'mask'}) {
        resources.add(id);
      }
    }
    final images = await _downloadAndRegister(
      api,
      batchId: batchId,
      resources,
      receipt: receipt,
      source: source,
      onSaving: onSaving,
    );
    if (groups.length == 1 && images.length == groups.values.single.length) {
      return GenerationRunCompleted(images: images);
    }
    var index = 0;
    final grouped = Map<String, List<Object>>.unmodifiable(
      groups.map(
        (key, items) => MapEntry(
          key,
          List<Object>.unmodifiable([
            for (final item in items)
              switch (item) {
                {'type': 'image' || 'mask'} => images[index++],
                {
                  'type': 'video',
                  'resource': final String resource,
                  'filename': final String filename,
                } =>
                  (resource: resource, filename: filename),
                _ => item,
              },
          ]),
        ),
      ),
    );
    return GenerationRunCompleted(images: images, outputs: grouped);
  }

  Future<List<GeneratedImage>> _downloadAndRegister(
    LocalImageApi api,
    List<String> resources, {
    LocalGenerationReceipt? receipt,
    Uint8List? source,
    required String batchId,
    void Function()? onSaving,
    Map<String, LocalGenerationReceipt?> candidateReceipts = const {},
  }) async {
    if (resources.isEmpty) return const [];
    // 全部下载成功后再登记，避免网络中断后恢复任务时重复写入前几张。
    final downloads = <(Uint8List, LocalGenerationReceipt?)>[];
    for (final id in resources) {
      _connection.checkCurrent(api);
      final bytes =
          (candidateReceipts.containsKey(id) ? await _localImage(id) : null) ??
          await api.resource(id);
      _connection.checkCurrent(api);
      downloads.add((bytes, receipt ?? candidateReceipts[id]));
    }
    onSaving?.call();
    _connection.checkCurrent(api);
    final images = await _register(downloads, source: source, batchId: batchId);
    _connection.rememberResources(
      api,
      images.indexed.map((pair) => (pair.$2.bytes, resources[pair.$1])),
    );
    return images;
  }
}
