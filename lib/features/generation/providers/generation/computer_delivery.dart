import 'dart:convert';
import 'package:uuid/uuid.dart';
import 'dart:typed_data';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../data/datasources/remote/local_image_api.dart';
import '../image_generation_provider.dart';
import 'computer_connection.dart';

final class ComputerDelivery {
  ComputerDelivery(this._ref, this.connection);
  final Ref _ref;
  final ComputerConnection connection;

  // 同一连接内失败的下载和保存可继续。一次显式交付完成后再次选择属于新操作。
  final _pending = <String, String>{};
  final _running = <String, Future<List<GeneratedImage>>>{};

  Future<List<GeneratedImage>> deliverAgent(
    LocalImageApi api,
    List<String> resources, {
    Uint8List? source,
  }) {
    final key = jsonEncode([connection.target, ...resources]);
    return _running.putIfAbsent(key, () async {
      final batch = _pending.putIfAbsent(key, () => const Uuid().v4());
      try {
        final images = await registerImages(
          api,
          resources,
          source: source,
          batchId: batch,
        );
        _pending.remove(key);
        return images;
      } on FormatException {
        _pending.remove(key);
        rethrow;
      } finally {
        _running.remove(key);
      }
    });
  }

  // 收取具名输出。纯图片单组交给画布，其余结果在面板内按输出 ID 分组。
  Future<GenerationRunCompleted> collect(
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
    final images = await registerImages(
      connection.api!,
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

  Future<List<GeneratedImage>> registerImages(
    LocalImageApi api,
    List<String> resources, {
    LocalGenerationReceipt? receipt,
    Uint8List? source,
    String? batchId,
    void Function()? onSaving,
  }) async {
    if (resources.isEmpty) return const [];
    // 全部下载成功后再登记，避免网络中断后恢复任务时重复写入前几张。
    final downloads = <(Uint8List, LocalGenerationReceipt?)>[];
    for (final id in resources) {
      final bytes = await api.resource(id);
      if (api != connection.api) throw const FormatException('已更换电脑连接');
      downloads.add((bytes, receipt ?? connection.receipts[id]));
    }
    onSaving?.call();
    final generation = _ref.read(imageGenerationNotifierProvider.notifier);
    final images = await generation.registerBatch(
      downloads,
      source: source,
      batchId: batchId,
    );
    if (api == connection.api) {
      for (final (index, image) in images.indexed) {
        connection.resources[image.bytes] = resources[index];
      }
    }
    return images;
  }
}
