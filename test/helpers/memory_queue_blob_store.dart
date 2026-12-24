import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:nai_launcher/features/queue/storage/replication_queue_blob_store.dart';
import 'package:nai_launcher/infrastructure/storage/storage_file_system.dart';
import 'package:path/path.dart' as p;
import 'package:nai_launcher/features/generation/data/models/image/image_params.dart';
import 'package:nai_launcher/features/generation/providers/generation/local_workflow_draft.dart';
import 'package:nai_launcher/features/queue/data/computer_queue_snapshot.dart';
import 'package:nai_launcher/features/queue/data/models/queue/replication_task.dart';

/// 只存在于内存的文件系统，供队列图片存储的 provider 测试使用。
class MemoryStorageFileSystem extends StorageFileSystem {
  final Map<String, Uint8List> files = {};
  int writes = 0;
  int deletes = 0;
  bool failWrites = false;

  /// 列目录时在交出全部条目之后、结束之前等待，用来卡住清扫的时序。
  Completer<void>? listGate;

  @override
  Future<void> createDirectory(String path) async {}

  @override
  Future<void> writeBytes(String path, Uint8List bytes) async {
    if (failWrites) throw FileSystemException('injected write failure', path);
    writes++;
    files[path] = Uint8List.fromList(bytes);
  }

  @override
  Future<Uint8List> readBytes(String path) async =>
      files[path] ?? (throw PathNotFoundException(path, const OSError()));

  @override
  Future<int> length(String path) async => (await readBytes(path)).length;

  @override
  Future<bool> exists(String path) async => files.containsKey(path);

  @override
  Future<void> delete(String path) async {
    if (files.remove(path) == null) {
      throw PathNotFoundException(path, const OSError());
    }
    deletes++;
  }

  @override
  Future<void> rename(String from, String to) async {
    files[to] =
        files.remove(from) ??
        (throw PathNotFoundException(from, const OSError()));
  }

  @override
  Stream<FileSystemEntity> list(String directory) async* {
    final paths = [
      for (final path in files.keys)
        if (p.dirname(path) == directory) path,
    ];
    for (final path in paths) {
      yield File(path);
    }
    await listGate?.future;
  }
}

const String memoryQueueBlobDirectory = '/queue-blobs';

ReplicationQueueBlobStore memoryQueueBlobStore([
  MemoryStorageFileSystem? fileSystem,
]) => ReplicationQueueBlobStore(
  resolveDirectory: () async => memoryQueueBlobDirectory,
  fileSystem: fileSystem ?? MemoryStorageFileSystem(),
  worker: <T>(FutureOr<T> Function() task, {String? debugName}) async => task(),
);

/// 构造与电脑入队入口一致的索引和待落盘媒体。
Map<String, dynamic> computerQueueSnapshotFixture(ImageParams params) {
  final operation = params.maskImage != null
      ? 'inpaint'
      : params.sourceImage != null
      ? 'img2img'
      : 'txt2img';
  return encodeComputerQueueSnapshot(
    LocalWorkflowRequest(
      workflow: operation,
      version: (model: 'fixture-model', operation: operation, revision: 'v1'),
      strictMask: false,
      inputs: {
        'positive': params.prompt,
        'negative': params.negativePrompt,
        if (params.sourceImage case final image?) 'image': image,
        if (params.maskImage case final mask?) 'mask': mask,
        if (params.sourceImage != null) 'strength': params.strength,
        if (params.sourceImage != null) 'noise': params.noise,
      },
      outputs: ['result'],
    ),
    'pc',
    ImageParams(
      prompt: params.prompt,
      negativePrompt: params.negativePrompt,
    ).toJson(),
    const {'prompt': 'positive', 'negative_prompt': 'negative'},
  );
}

ReplicationTask computerQueueTask({
  required String prompt,
  String negativePrompt = '',
  bool applyNegativePrompt = false,
  List<ReplicationCharacterPromptSnapshot>? characterPrompts,
  Map<String, dynamic>? generationSnapshot,
}) => ReplicationTask.create(
  prompt: prompt,
  negativePrompt: negativePrompt,
  applyNegativePrompt: applyNegativePrompt,
  characterPrompts: characterPrompts,
  generationSnapshot:
      generationSnapshot ??
      computerQueueSnapshotFixture(
        ImageParams(prompt: prompt, negativePrompt: negativePrompt),
      ),
);
