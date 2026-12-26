import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/features/queue/storage/replication_queue_blob_store.dart';
import 'package:nai_launcher/features/generation/data/models/image/image_params.dart';
import 'package:nai_launcher/infrastructure/gateway/local_composition.dart';
import 'package:nai_launcher/features/generation/providers/generation/local_workflow_draft.dart';
import 'package:nai_launcher/features/queue/data/models/queue/replication_task.dart';
import 'package:nai_launcher/features/queue/data/models/queue/replication_task_generation_snapshot.dart';
import 'package:nai_launcher/features/queue/data/computer_queue_snapshot.dart';

import '../../../helpers/memory_queue_blob_store.dart';

void main() {
  late MemoryStorageFileSystem files;
  late ReplicationQueueBlobStore store;

  setUp(() {
    files = MemoryStorageFileSystem();
    store = memoryQueueBlobStore(files);
  });

  Future<Map<String, dynamic>> persisted(
    ImageParams params, {
    int? batchSize,
    QueuedFocusedInpaint? focused,
  }) async {
    final interned = await ReplicationTaskGenerationSnapshot.intern([
      await ReplicationTaskGenerationSnapshot.encode(
        params,
        batchSize: batchSize,
        focused: focused,
      ),
    ], store);
    interned.release();
    // 与写入 Hive 后重新读取的形态一致
    return jsonDecode(jsonEncode(interned.snapshots.single))
        as Map<String, dynamic>;
  }

  test('电脑队列冻结能力版本和媒体，编辑提示词时只更新公开字段', () async {
    final image = Uint8List.fromList([0, 130, 255]);
    final mask = Uint8List.fromList([10, 20, 30]);
    const version = (
      model: 'illustrious',
      operation: 'inpaint',
      revision: 'v1',
    );
    final encoded = encodeComputerQueueSnapshot(
      LocalWorkflowRequest(
        workflow: 'retouch',
        version: version,
        strictMask: true,
        inputs: {
          'text_1': '原提示词',
          'seed': 41,
          'images': [image, mask],
        },
        outputs: ['result'],
      ),
      'computer-1',
      const ImageParams(prompt: '原提示词').toJson(),
      {'prompt': 'text_1'},
      agent: true,
      origin: {
        'id': 'parent',
        'project': 'work',
        'revision': 7,
        'positive': '原提示词',
        'negative': '保留',
        'partial': false,
      },
    );
    final stored = await ReplicationTaskGenerationSnapshot.intern([
      encoded,
    ], store);
    addTearDown(stored.release);
    final persisted =
        jsonDecode(jsonEncode(stored.snapshots.single)) as Map<String, dynamic>;
    final edited = ReplicationTaskGenerationSnapshot.withTaskText(
      persisted,
      prompt: '新提示词',
      negativePrompt: '',
    );
    final request = await decodeComputerQueueSnapshot(edited, store);
    expect((edited['computer'] as Map)['target'], 'computer-1');
    expect(edited['computer']['agent'], isTrue);
    expect(edited['computer']['origin'], {
      'id': 'parent',
      'project': 'work',
      'revision': 7,
      'positive': '新提示词',
      'negative': '保留',
      'partial': false,
    });
    expect((edited['computer'] as Map).containsKey('workflow'), isFalse);
    expect(request.version, version);
    expect(request.strictMask, isTrue);
    expect(request.outputs, ['result']);
    expect(request.inputs, {
      'text_1': '新提示词',
      'seed': 41,
      'images': [image, mask],
    });
    expect(ReplicationTaskGenerationSnapshot.blobDigests(edited), hasLength(2));
  });

  test('电脑队列冻结参考顺序、LoRA、操作版本和放大参数，丢图时拒绝恢复', () async {
    final first = Uint8List.fromList([1, 2]);
    final second = Uint8List.fromList([3, 4]);
    final draft = [
      LocalReference('second', 'structure', 0.9, second),
      LocalReference('first', 'style', 0.6, first),
    ];
    const version = (
      model: 'illustrious',
      operation: 'txt2img',
      revision: 'v1',
    );
    final request = LocalWorkflowRequest(
      workflow: 'illustration',
      version: version,
      strictMask: false,
      inputs: {'prompt': 'frozen', 'seed': 0},
      outputs: ['result'],
      conditions: LocalConditions(
        references: draft,
        loras: const [
          LocalLora('detail', 0, 0.6),
          LocalLora('outline', 0.7, null),
        ],
        upscaler: 'realesrgan',
        upscaleInputs: const {'scale': 3},
      ),
    );
    first[0] = 99;
    draft.clear();
    final snapshot = encodeComputerQueueSnapshot(
      request,
      'computer-1',
      {},
      null,
    );
    final stored = await ReplicationTaskGenerationSnapshot.intern([
      snapshot,
    ], store);
    addTearDown(stored.release);
    final reopened =
        jsonDecode(jsonEncode(stored.snapshots.single)) as Map<String, dynamic>;
    final restored = await decodeComputerQueueSnapshot(reopened, store);
    expect(restored.version, version);
    expect(restored.inputs, {'prompt': 'frozen', 'seed': 0});
    expect(restored.conditions.toJson(), {
      'references': [
        {
          'id': 'second',
          'role': 'structure',
          'strength': 0.9,
          'image': [3, 4],
        },
        {
          'id': 'first',
          'role': 'style',
          'strength': 0.6,
          'image': [1, 2],
        },
      ],
      'loras': [
        {'id': 'detail', 'strength_model': 0, 'strength_clip': 0.6},
        {'id': 'outline', 'strength_model': 0.7},
      ],
      'upscaler': 'realesrgan',
      'upscale_inputs': {'scale': 3},
    });
    files.files.clear();
    await expectLater(
      decodeComputerQueueSnapshot(reopened, store),
      throwsFormatException,
    );
  });

  test('重开队列任务后，正负提示词、计费参数、原图和蒙版仍属于同一笔重绘', () async {
    final params = ImageParams(
      prompt: 'portrait',
      negativePrompt: 'blur',
      width: 832,
      height: 1216,
      steps: 31,
      scale: 6.5,
      sampler: 'k_dpmpp_2m',
      seed: 42,
      nSamples: 3,
      action: ImageGenerationAction.infill,
      sourceImage: Uint8List.fromList([1, 2, 3]),
      maskImage: Uint8List.fromList([4, 5, 6]),
      strength: 0.31,
      noise: 0.12,
      inpaintMaskClosingIterations: 2,
      inpaintMaskExpansionIterations: 3,
    ).copyWith(inpaintStrength: 0.81);

    final task = ReplicationTask.create(
      prompt: params.prompt,
      generationSnapshot: await persisted(params, batchSize: 2),
    );
    final reopened = ReplicationTask.fromJson(
      jsonDecode(jsonEncode(task.toJson())) as Map<String, dynamic>,
    );
    final snapshot = reopened.generationSnapshot!;
    final restored = await ReplicationTaskGenerationSnapshot.decode(
      snapshot,
      store,
    );

    expect((restored.prompt, restored.negativePrompt), ('portrait', 'blur'));
    expect((restored.width, restored.height), (832, 1216));
    expect(
      (restored.steps, restored.scale, restored.sampler),
      (31, 6.5, 'k_dpmpp_2m'),
    );
    expect((restored.seed, restored.nSamples), (42, 3));
    expect(restored.action, ImageGenerationAction.infill);
    expect(restored.sourceImage, [1, 2, 3]);
    expect(restored.maskImage, [4, 5, 6]);
    expect(
      (restored.strength, restored.noise, restored.inpaintStrength),
      (0.31, 0.12, 0.81),
    );
    expect(restored.inpaintMaskClosingIterations, 2);
    expect(restored.inpaintMaskExpansionIterations, 3);
    expect(ReplicationTaskGenerationSnapshot.decodeBatchSize(snapshot), 2);
    expect(
      ReplicationTaskGenerationSnapshot.decodeBatchSize(
        ReplicationTaskGenerationSnapshot.clone(snapshot),
      ),
      2,
    );
  });

  test('normalizes malformed transient values to FormatException', () async {
    final snapshot = await persisted(const ImageParams(prompt: 'invalid'));
    (snapshot['transient']
            as Map<String, dynamic>)['inpaintMaskClosingIterations'] =
        'invalid';

    await expectLater(
      ReplicationTaskGenerationSnapshot.decode(snapshot, store),
      throwsFormatException,
    );
  });

  group('focused inpaint state', () {
    const focused = QueuedFocusedInpaint(
      enabled: true,
      contextPadding: 120,
      selectionRect: Rect.fromLTWH(10, 20, 30, 40),
      contextCrop: Rect.fromLTWH(384, 0, 832, 1216),
    );

    void expectFocused(QueuedFocusedInpaint? actual) {
      expect(actual, isNotNull);
      expect(actual!.enabled, isTrue);
      expect(actual.contextPadding, 120);
      expect(actual.selectionRect, const Rect.fromLTWH(10, 20, 30, 40));
      expect(actual.contextCrop, const Rect.fromLTWH(384, 0, 832, 1216));
    }

    test('round-trips through the persisted task JSON', () async {
      final task = ReplicationTask.create(
        prompt: 'focused',
        generationSnapshot: await persisted(
          const ImageParams(prompt: 'focused'),
          focused: focused,
        ),
      );

      final restored = ReplicationTask.fromJson(
        jsonDecode(jsonEncode(task.toJson())) as Map<String, dynamic>,
      );

      expectFocused(
        ReplicationTaskGenerationSnapshot.decodeFocused(
          restored.generationSnapshot!,
        ),
      );
    });

    test('survives clone and prompt edits', () async {
      final snapshot = await persisted(
        const ImageParams(prompt: 'focused'),
        focused: focused,
      );

      expectFocused(
        ReplicationTaskGenerationSnapshot.decodeFocused(
          ReplicationTaskGenerationSnapshot.clone(snapshot),
        ),
      );
      expectFocused(
        ReplicationTaskGenerationSnapshot.decodeFocused(
          ReplicationTaskGenerationSnapshot.withTaskText(
            snapshot,
            prompt: 'edited',
            negativePrompt: 'edited negative',
          ),
        ),
      );
    });

    test('is absent from snapshots written without it', () async {
      final snapshot = await persisted(const ImageParams(prompt: 'legacy'));

      expect(snapshot.containsKey('focused'), isFalse);
      expect(ReplicationTaskGenerationSnapshot.decodeFocused(snapshot), isNull);
      expect(
        ReplicationTaskGenerationSnapshot.decodeFocused(
          ReplicationTaskGenerationSnapshot.clone(snapshot),
        ),
        isNull,
      );
    });

    test('rejects malformed rectangles', () async {
      final snapshot = await persisted(
        const ImageParams(prompt: 'focused'),
        focused: focused,
      );
      (snapshot['focused'] as Map<String, dynamic>)['contextCrop'] = [1, 2];

      expect(
        () => ReplicationTaskGenerationSnapshot.decodeFocused(snapshot),
        throwsFormatException,
      );
    });
  });

  group('image references', () {
    const focused = QueuedFocusedInpaint(
      enabled: true,
      contextPadding: 1.5,
      selectionRect: Rect.fromLTWH(1, 2, 300, 400),
      contextCrop: Rect.fromLTWH(0, 0, 640.5, 480),
    );
    final params = ImageParams(
      prompt: '1girl, "quoted"\n中文 😀',
      negativePrompt: 'bad\tthings',
      seed: 42,
      action: ImageGenerationAction.infill,
      sourceImage: _bytes(300 * 1024, 1),
      maskImage: _bytes(5000, 2),
      inpaintMaskClosingIterations: 2,
      isOutpaint: true,
      upscaledEnhance: true,
    );

    test('keeps the persisted JSON byte-for-byte', () async {
      final snapshot = await persisted(params, batchSize: 2, focused: focused);

      expect(jsonEncode(snapshot), jsonEncode(_persistedFormat(params)));
    });

    test('round-trips images byte-for-byte through the files', () async {
      final snapshot = await persisted(params, batchSize: 2, focused: focused);

      final restored = await ReplicationTaskGenerationSnapshot.decode(
        snapshot,
        store,
      );
      expect(restored.sourceImage, params.sourceImage);
      expect(restored.maskImage, params.maskImage);
      expect(restored.isOutpaint, isTrue);
      expect(restored.upscaledEnhance, isTrue);
    });

    test('clones and edits text without touching image files', () async {
      final snapshot = await persisted(params, batchSize: 2, focused: focused);
      final writes = files.writes;

      expect(
        jsonEncode(ReplicationTaskGenerationSnapshot.clone(snapshot)),
        jsonEncode(snapshot),
      );
      final edited = ReplicationTaskGenerationSnapshot.withTaskText(
        snapshot,
        prompt: 'edited',
        negativePrompt: 'edited negative',
      );
      expect(
        jsonEncode(edited),
        jsonEncode(
          _persistedFormat(
            params.copyWith(
              prompt: 'edited',
              negativePrompt: 'edited negative',
            ),
          ),
        ),
      );
      expect(files.writes, writes);
    });

    test(
      'interning hashes identical bytes once and writes them once',
      () async {
        final first = await ReplicationTaskGenerationSnapshot.encode(params);
        final second = await ReplicationTaskGenerationSnapshot.encode(params);
        final copy = await ReplicationTaskGenerationSnapshot.encode(
          params.copyWith(sourceImage: Uint8List.fromList(params.sourceImage!)),
        );

        final interned = await ReplicationTaskGenerationSnapshot.intern([
          first,
          null,
          second,
          copy,
        ], store);
        interned.release();

        expect(files.writes, 2);
        expect(interned.snapshots[1], isNull);
        expect(
          jsonEncode(interned.snapshots[0]),
          jsonEncode(interned.snapshots[2]),
        );
        expect(
          jsonEncode(interned.snapshots[0]),
          jsonEncode(interned.snapshots[3]),
        );
      },
    );

    test('pending snapshots never serialize', () async {
      final pending = await ReplicationTaskGenerationSnapshot.encode(params);

      expect(ReplicationTaskGenerationSnapshot.isPending(pending), isTrue);
      expect(
        () => jsonEncode(pending),
        throwsA(isA<JsonUnsupportedObjectError>()),
      );
      expect(
        () => ReplicationTaskGenerationSnapshot.checkPersistable([pending]),
        throwsStateError,
      );
      final interned = await ReplicationTaskGenerationSnapshot.intern([
        pending,
      ], store);
      interned.release();
      final stored = interned.snapshots.single!;
      expect(ReplicationTaskGenerationSnapshot.isPending(stored), isFalse);
      ReplicationTaskGenerationSnapshot.checkPersistable([stored, null]);
    });

    test('missing or corrupt image files fail as FormatException', () async {
      final snapshot = await persisted(params);
      final sourcePath = files.files.keys.firstWhere(
        (path) => path.endsWith(sha256.convert(params.sourceImage!).toString()),
      );

      files.files[sourcePath] = _bytes(params.sourceImage!.length, 99);
      await expectLater(
        ReplicationTaskGenerationSnapshot.decode(snapshot, store),
        throwsA(isA<QueueBlobCorruptException>()),
      );

      files.files.remove(sourcePath);
      await expectLater(
        ReplicationTaskGenerationSnapshot.decode(snapshot, store),
        throwsA(isA<QueueBlobMissingException>()),
      );
    });

    test('describes the snapshot from the index alone', () async {
      final snapshot = await persisted(params, batchSize: 2);
      files.files.clear();

      expect(ReplicationTaskGenerationSnapshot.describe(snapshot), {
        'schema_version': 2,
        'index_valid': true,
        'images_verified': false,
        'action': 'infill',
        'model': params.model,
        'width': params.width,
        'height': params.height,
        'steps': params.effectiveSteps,
        'sampler': params.effectiveSampler,
        'scale': params.scale,
        'seed': 42,
        'has_source_image': true,
        'has_mask_image': true,
        'vibe_reference_count': 0,
        'precise_reference_count': 0,
        'character_count': 0,
      });
      expect(
        ReplicationTaskGenerationSnapshot.describe({'schemaVersion': 1}),
        containsPair('index_valid', false),
      );
    });

    test('rejects inline base64 and malformed references', () async {
      final valid = await persisted(params);
      final inline = Map<String, dynamic>.of(valid)
        ..['sourceImage'] = base64Encode(params.sourceImage!);
      final malformed = Map<String, dynamic>.of(valid)
        ..['maskImage'] = {'sha256': 'x', 'length': 1};

      for (final snapshot in [inline, malformed]) {
        await expectLater(
          ReplicationTaskGenerationSnapshot.decode(snapshot, store),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              'Invalid queued image reference',
            ),
          ),
        );
      }
    });

    test('the stored shape keeps 4.3.1 decoders failing safely', () async {
      final snapshot = await persisted(params, batchSize: 2, focused: focused);
      final textOnly = await persisted(const ImageParams(prompt: 'text only'));

      // 不带图片的快照同样写成新版本，旧版本一律按无效快照处理
      expect(textOnly['schemaVersion'], snapshot['schemaVersion']);
      expect(() => _legacyDecodeGuard(textOnly), throwsFormatException);

      // 4.3.1 只认顶层 schemaVersion == 1；图片槽位若是字符串会被当作 base64 读取
      expect(snapshot['schemaVersion'], isA<int>());
      expect(snapshot['schemaVersion'], isNot(1));
      expect(snapshot['params'], isA<Map>());
      for (final slot in [
        snapshot['sourceImage'],
        snapshot['maskImage'],
        for (final item in snapshot['vibeReferences'] as List) ...[
          (item as Map)['rawImageData'],
          item['vibeEncoding'],
        ],
      ]) {
        expect(slot, anyOf(isNull, isA<Map>()));
      }
      expect(() => _legacyDecodeGuard(snapshot), throwsFormatException);
      expect(
        () => _legacyDecodeGuard(
          Map<String, dynamic>.of(snapshot)..['schemaVersion'] = 1,
        ),
        throwsFormatException,
      );
    });
  });
}

/// 4.3.1 解码器在读取图片前的检查，原样摘录。
void _legacyDecodeGuard(Map<String, dynamic> snapshot) {
  if (snapshot['schemaVersion'] != 1 || snapshot['params'] is! Map) {
    throw const FormatException('Unsupported queue generation snapshot');
  }
  Object? bytes(Object? encoded) {
    if (encoded == null) return null;
    if (encoded is! String) throw const FormatException('Invalid image data');
    return base64Decode(encoded);
  }

  bytes(snapshot['sourceImage']);
  bytes(snapshot['maskImage']);
}

Uint8List _bytes(int length, int seed) => Uint8List.fromList([
  for (var index = 0; index < length; index++) (index * 31 + seed) & 0xff,
]);

Map<String, dynamic> _ref(Uint8List bytes) => {
  'sha256': sha256.convert(bytes).toString(),
  'length': bytes.length,
};

// 持久化格式的独立描述，键序与取值都必须与写入的索引一致
Map<String, dynamic> _persistedFormat(ImageParams params) => {
  'schemaVersion': 2,
  'batchSize': 2,
  'focused': {
    'enabled': true,
    'contextPadding': 1.5,
    'selectionRect': [1.0, 2.0, 300.0, 400.0],
    'contextCrop': [0.0, 0.0, 640.5, 480.0],
  },
  'params': params.toJson(),
  'transient': {
    'omitQualityTagHint': params.omitQualityTagHint,
    'omitUcPresetTagHint': params.omitUcPresetTagHint,
    'upscaledEnhance': params.upscaledEnhance,
    'isEnhanceRequest': params.isEnhanceRequest,
    'inpaintMaskClosingIterations': params.inpaintMaskClosingIterations,
    'inpaintMaskExpansionIterations': params.inpaintMaskExpansionIterations,
    'isOutpaint': params.isOutpaint,
  },
  'sourceImage': _ref(params.sourceImage!),
  'maskImage': _ref(params.maskImage!),
  'vibeReferences': const [],
  'characters': const [],
};
