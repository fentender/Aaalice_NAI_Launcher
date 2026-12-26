import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce_flutter/hive_ce_flutter.dart';
import 'package:image/image.dart' as img;
import 'package:mocktail/mocktail.dart';
import 'package:nai_launcher/infrastructure/gateway/local_image_api.dart';
import 'package:nai_launcher/features/library/utils/image_save_utils.dart';
import 'package:nai_launcher/core/constants/storage_keys.dart';
import 'package:nai_launcher/features/library/data/models/gallery/gallery_index_admission.dart';
import 'package:nai_launcher/features/library/data/models/gallery/nai_image_metadata.dart';
import 'package:nai_launcher/features/library/data/services/metadata/unified_metadata_parser.dart';
import 'package:nai_launcher/features/generation/data/models/image/image_params.dart';
import 'package:nai_launcher/features/generation/providers/generation/stream_preview_decode.dart';
import 'package:nai_launcher/features/generation/providers/image_generation_provider.dart';
import 'package:nai_launcher/features/settings/providers/image_save_settings_provider.dart';
import 'package:nai_launcher/features/library/providers/local_gallery_provider.dart';
import 'package:nai_launcher/features/library/services/generation_history_storage_service.dart';
import 'package:nai_launcher/features/library/storage/generation_history_box_storage.dart';
import 'package:nai_launcher/features/generation/providers/generation/preview_selection_provider.dart';
import 'package:path/path.dart' as p;

import '../../helpers/controlled_preview_images.dart';


ProviderContainer _createAuthenticatedContainer({
  List<Override> overrides = const [],
}) {
  return ProviderContainer(
    overrides: [
      streamPreviewImageResolverProvider.overrideWithValue(
        resolvedPreviewImage,
      ),
      ...overrides,
    ],
  );
}


class TestLocalGalleryNotifier extends LocalGalleryNotifier {
  @override
  LocalGalleryState build() => const LocalGalleryState(isInitialized: true);

  @override
  Future<GalleryIndexAdmission> addNewlySavedImages(
    List<String> filePaths,
  ) async => GalleryIndexAdmission.added;
}

void main() {
  late Directory hiveTempDir;
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    registerFallbackValue(const ImageParams());
    registerFallbackValue(Uint8List(0));
    hiveTempDir = await Directory.systemTemp.createTemp('nai_launcher_hive_');
    Hive.init(hiveTempDir.path);
    await Hive.openBox(StorageKeys.settingsBox);
    await Hive.openLazyBox<dynamic>(StorageKeys.historyBox);
    await Hive.openBox(StorageKeys.statisticsCacheBox);
  });

  tearDownAll(() async {
    await Hive.close();
    if (!await hiveTempDir.exists()) return;

    const attempts = 50;
    for (var attempt = 1; attempt <= attempts; attempt++) {
      try {
        await hiveTempDir.delete(recursive: true);
        return;
      } on FileSystemException {
        if (attempt == attempts) {
          // Windows 可能在关闭后仍持有句柄；hosted runner 用完即弃，交给系统回收
          if (Platform.isWindows) return;
          rethrow;
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  });

  group('ImageGenerationNotifier', () {
    late ProviderContainer container;

    setUp(() {
      container = _createAuthenticatedContainer(
      );
    });

    tearDown(() async {
      container.dispose();
      await Hive.box(StorageKeys.settingsBox).clear();
    });

    test(
      'GeneratedImage should prefer encoded dimensions over request hints',
      () {
        final image = GeneratedImage.create(
          _validImageBytes(width: 640, height: 960),
          width: 1792,
          height: 896,
        );

        expect(image.width, equals(640));
        expect(image.height, equals(960));
      },
    );

    test('image comparison source accepts enhance grid rounding', () {
      final sourceBytes = _validImageBytes(width: 832, height: 1216);
      final source = ImageComparisonSource.fromBytes(sourceBytes);

      expect(source, isNotNull);
      expect(source!.bytes, orderedEquals(sourceBytes));
      expect(source.bytes, isNot(same(sourceBytes)));

      final compatible = GeneratedImage.create(
        _validImageBytes(width: 1280, height: 1792),
        width: 1280,
        height: 1792,
        comparisonSource: source,
      );
      final incompatible = GeneratedImage.create(
        _validImageBytes(width: 1280, height: 2048),
        width: 1280,
        height: 2048,
        comparisonSource: source,
      );

      expect(compatible.canCompareWithSource, isTrue);
      expect(incompatible.canCompareWithSource, isFalse);
      expect(
        compatible.copyWithFilePath('C:/tmp/result.png').comparisonSource,
        same(source),
      );
    });

    test('failed stream snapshot images should be read-only', () {
      const metadata = NaiImageMetadata(
        prompt: '1girl',
        negativePrompt: 'bad anatomy',
        width: 512,
        height: 768,
      );
      final image = GeneratedImage.create(
        _validImageBytes(width: 512, height: 768),
        width: 512,
        height: 768,
        kind: GeneratedImageKind.failedStreamSnapshot,
        metadata: metadata,
      );

      expect(image.kind, GeneratedImageKind.failedStreamSnapshot);
      expect(image.metadata, same(metadata));
      expect(image.isFailedStreamSnapshot, isTrue);
      expect(image.canSave, isFalse);
      expect(image.canFavorite, isFalse);
      expect(image.canUseAsGenerationInput, isFalse);
      expect(image.canBulkSelect, isFalse);
      expect(image.canDrag, isFalse);

      final savedCopy = image.copyWithFilePath('C:/tmp/should-not-happen.png');
      expect(savedCopy.kind, GeneratedImageKind.failedStreamSnapshot);
      expect(savedCopy.metadata, same(metadata));
      expect(savedCopy.canSave, isFalse);
    });

    test('登记写入失败可感知，重试同一个批次复用原记录', () async {
      final storage = _PausedHistory();
      final scoped = _createAuthenticatedContainer(
        overrides: [
          generationHistoryStorageServiceProvider.overrideWithValue(storage),
        ],
      );
      addTearDown(scoped.dispose);
      await scoped
          .read(imageSaveSettingsNotifierProvider.notifier)
          .setAutoSave(false);
      final notifier = scoped.read(imageGenerationNotifierProvider.notifier);
      final bytes = _validImageBytes(width: 16, height: 16);
      Future<List<GeneratedImage>> register() =>
          notifier.registerBatch([(bytes, null)], batchId: 'retry');
      final check = expectLater(
        register(),
        throwsA(isA<FileSystemException>()),
      );
      final id = await storage.registered.future.timeout(
        const Duration(seconds: 5),
      );
      storage.release.completeError(const FileSystemException('disk full'));
      await check;
      expect((await register()).single.id, id);
      expect(
        scoped.read(imageGenerationNotifierProvider).history.single.id,
        id,
      );
    });

    test('等待文件写入时移除图片，不返回已删除的文件', () async {
      final scoped = _createAuthenticatedContainer(
        overrides: [
          localGalleryNotifierProvider.overrideWith(
            TestLocalGalleryNotifier.new,
          ),
        ],
      );
      addTearDown(scoped.dispose);
      final dir = await Directory.systemTemp.createTemp('nai_deleted_output_');
      addTearDown(() => dir.delete(recursive: true));
      final notifier = scoped.read(imageGenerationNotifierProvider.notifier);
      final removed = Completer<void>();
      scoped.listen(imageGenerationNotifierProvider, (_, next) {
        if (next.history.isEmpty || removed.isCompleted) return;
        final id = next.history.single.id;
        removed.complete(
          Future.microtask(() async {
            await notifier.removeImages([id]);
          }),
        );
      });
      final image = await notifier.registerExternalImageEntry(
        _validImageBytes(width: 32, height: 32),
        params: scoped.read(generationParamsNotifierProvider),
        saveToLocal: true,
        saveDirectoryPath: dir.path,
        syncToGalleryIndex: false,
      );
      await removed.future.timeout(const Duration(seconds: 5));
      expect(image, isNull);
      expect(scoped.read(imageGenerationNotifierProvider).history, isEmpty);
      expect(dir.listSync(recursive: true).whereType<File>(), isEmpty);
    });

    test('等待历史写入时删除，交付必须失败且不能回填删除项', () async {
      final storage = _PausedHistory();
      final scoped = _createAuthenticatedContainer(
        overrides: [
          generationHistoryStorageServiceProvider.overrideWithValue(storage),
          localGalleryNotifierProvider.overrideWith(
            TestLocalGalleryNotifier.new,
          ),
        ],
      );
      addTearDown(scoped.dispose);
      final notifier = scoped.read(imageGenerationNotifierProvider.notifier);
      final batch = notifier.registerBatch([
        (_validImageBytes(width: 16, height: 16), null),
      ], batchId: 'removed');
      final check = expectLater(batch, throwsFormatException);
      try {
        final id = await storage.registered.future.timeout(
          const Duration(seconds: 5),
        );
        await notifier.removeImages([id]);
      } finally {
        storage.release.complete();
      }
      await check;
      expect(scoped.read(imageGenerationNotifierProvider).history, isEmpty);
    });

    test('电脑作品交付只追加作品版本，画布交付替换旧预览', () async {
      final storage = GenerationHistoryStorageService(
        boxStorage: _MemoryGenerationHistoryBox(),
      );
      final scoped = _createAuthenticatedContainer(
        overrides: [
          generationHistoryStorageServiceProvider.overrideWithValue(storage),
        ],
      );
      addTearDown(scoped.dispose);
      await scoped
          .read(imageSaveSettingsNotifierProvider.notifier)
          .setAutoSave(false);
      final notifier = scoped.read(imageGenerationNotifierProvider.notifier);
      final bytes = _validImageBytes(width: 16, height: 16);
      final history = (await notifier.registerBatch([(bytes, null)])).single;
      final oldBatch = (await notifier.registerBatch([(bytes, null)])).single;
      final selection = scoped.read(
        generationPreviewSelectionProvider.notifier,
      );
      selection.select(history.id);

      await storage.creations.addProjects([history]);
      final artwork = storage.creations.find(history.id)!;
      final receipt = LocalGenerationReceipt.fromJson({
        'workflow': 'artwork',
        'inputs': <String, dynamic>{},
        'output_names': {'image': 'result.png'},
        'studioOrigin': LocalImageOrigin(
          history.id,
          '',
          '',
          false,
          project: artwork.token,
          revision: artwork.revision,
        ).toJson(),
      });
      final version = (await notifier.registerBatch([(bytes, receipt)])).single;

      ImageGenerationState state() =>
          scoped.read(imageGenerationNotifierProvider);
      expect(storage.creations.find(version.id)?.id, artwork.id);
      expect(state().displayImages.single.id, oldBatch.id);
      expect(state().history.map((image) => image.id), contains(version.id));
      expect(scoped.read(generationPreviewSelectionProvider), history.id);

      final canvas = (await notifier.registerBatch([(bytes, null)])).single;
      expect(state().displayImages.single.id, canvas.id);
      expect(state().history.map((image) => image.id), contains(version.id));
      expect(scoped.read(generationPreviewSelectionProvider), isNull);
    });

    test('同一批恢复复用记录，删除后旧批不能复活，新交付独立登记', () async {
      final notifier = container.read(imageGenerationNotifierProvider.notifier);
      final bytes = _validImageBytes(width: 16, height: 16);
      await container
          .read(imageSaveSettingsNotifierProvider.notifier)
          .setAutoSave(false);
      Future<List<GeneratedImage>> deliver(String id) =>
          notifier.registerBatch([(bytes, null), (bytes, null)], batchId: id);
      final original = await deliver('job');
      final restored = await deliver('job');
      expect(restored.first.id, original.first.id);
      expect(
        container.read(imageGenerationNotifierProvider).history,
        hasLength(2),
      );
      await notifier.removeImages([original.first.id]);
      await expectLater(deliver('job'), throwsFormatException);
      final fresh = await deliver('new');
      expect(fresh.first.id, isNot(original.first.id));
      expect(
        container
            .read(imageGenerationNotifierProvider)
            .findImageById(original.first.id),
        isNull,
      );
    });

    test(
      'registerExternalImage should prepend external result to history',
      () async {
        final notifier = container.read(
          imageGenerationNotifierProvider.notifier,
        );
        final params = container.read(generationParamsNotifierProvider);

        await notifier.registerExternalImage(
          _validImageBytes(width: 640, height: 960),
          params: params,
        );

        final state = container.read(imageGenerationNotifierProvider);

        expect(state.history, hasLength(1));
        expect(state.history.first.width, equals(640));
        expect(state.history.first.height, equals(960));
        expect(state.currentImages, isEmpty);
        expect(state.displayImages, isEmpty);
      },
    );

    test(
      'registerExternalImage should attach comparison source to transforms',
      () async {
        final notifier = container.read(
          imageGenerationNotifierProvider.notifier,
        );
        final params = container.read(generationParamsNotifierProvider);
        final source = _validImageBytes(width: 640, height: 960);

        await notifier.registerExternalImage(
          _validImageBytes(width: 1280, height: 1920),
          params: params,
          comparisonSourceImage: source,
        );

        final image = container
            .read(imageGenerationNotifierProvider)
            .history
            .single;
        expect(image.comparisonSource, isNotNull);
        expect(image.comparisonSource!.bytes, orderedEquals(source));
        expect(image.comparisonSource!.bytes, isNot(same(source)));
        expect(
          () => image.comparisonSource!.bytes[0] = 0,
          throwsA(isA<UnsupportedError>()),
        );
        expect(image.canCompareWithSource, isTrue);
      },
    );

    test(
      'consecutive external transforms reuse the same comparison source',
      () async {
        final notifier = container.read(
          imageGenerationNotifierProvider.notifier,
        );
        final params = container.read(generationParamsNotifierProvider);
        final source = _validImageBytes(width: 64, height: 96, colorValue: 1);
        final result = _validImageBytes(width: 128, height: 192);

        await notifier.registerExternalImage(
          result,
          params: params,
          comparisonSourceImage: source,
        );
        await notifier.registerExternalImage(
          result,
          params: params,
          comparisonSourceImage: Uint8List.fromList(source),
        );

        final history = container.read(imageGenerationNotifierProvider).history;
        expect(history, hasLength(2));
        expect(
          history.first.comparisonSource,
          same(history.last.comparisonSource),
        );
      },
    );

    test('different sources are never reused across transforms', () async {
      final notifier = container.read(imageGenerationNotifierProvider.notifier);
      final params = container.read(generationParamsNotifierProvider);
      final result = _validImageBytes(width: 128, height: 192);

      await notifier.registerExternalImage(
        result,
        params: params,
        comparisonSourceImage: _validImageBytes(
          width: 64,
          height: 96,
          colorValue: 1,
        ),
      );
      await notifier.registerExternalImage(
        result,
        params: params,
        comparisonSourceImage: _validImageBytes(
          width: 64,
          height: 96,
          colorValue: 2,
        ),
      );

      final history = container.read(imageGenerationNotifierProvider).history;
      expect(history, hasLength(2));
      expect(
        history.first.comparisonSource,
        isNot(same(history.last.comparisonSource)),
      );
    });

    test(
      'evicted and cleared histories do not retain comparison sources',
      () async {
        final notifier = container.read(
          imageGenerationNotifierProvider.notifier,
        );
        final params = container.read(generationParamsNotifierProvider);
        final result = _validImageBytes(width: 128, height: 192);
        final originalSourceBytes = _validImageBytes(
          width: 64,
          height: 96,
          colorValue: 1,
        );

        await notifier.registerExternalImage(
          result,
          params: params,
          comparisonSourceImage: originalSourceBytes,
          embedNaiMetadata: false,
        );
        final evictedSource = container
            .read(imageGenerationNotifierProvider)
            .history
            .single
            .comparisonSource;

        for (
          var index = 0;
          index < GenerationResultLifecycleService.historyLimit;
          index++
        ) {
          await notifier.registerExternalImage(
            result,
            params: params,
            comparisonSourceImage: _validImageBytes(
              width: 64,
              height: 96,
              colorValue: index + 2,
            ),
            embedNaiMetadata: false,
          );
        }

        expect(
          container.read(imageGenerationNotifierProvider).history,
          hasLength(GenerationResultLifecycleService.historyLimit),
        );
        await notifier.registerExternalImage(
          result,
          params: params,
          comparisonSourceImage: originalSourceBytes,
          embedNaiMetadata: false,
        );
        final sourceAfterEviction = container
            .read(imageGenerationNotifierProvider)
            .history
            .first
            .comparisonSource;
        expect(sourceAfterEviction, isNot(same(evictedSource)));

        notifier.clearHistory();
        final clearedState = container.read(imageGenerationNotifierProvider);
        expect(clearedState.currentImages, isEmpty);
        expect(clearedState.history, isEmpty);
        expect(clearedState.displayImages, isEmpty);

        await notifier.registerExternalImage(
          result,
          params: params,
          comparisonSourceImage: originalSourceBytes,
          embedNaiMetadata: false,
        );
        final sourceAfterClear = container
            .read(imageGenerationNotifierProvider)
            .history
            .single
            .comparisonSource;
        expect(sourceAfterClear, isNot(same(sourceAfterEviction)));
        await notifier.flushGenerationHistory();
      },
    );

    test(
      'clearHistory removes unreadable and queued records before new saves',
      () async {
        final box = Hive.lazyBox<dynamic>(StorageKeys.historyBox);
        const orderKey = 'generation_history_v1_order';
        const recordPrefix = 'generation_history_v1_record_';
        final bytes = _validImageBytes(width: 64, height: 64);
        final raw = {'bytes': bytes, 'width': 64, 'height': 64};
        await box.putAll({
          orderKey: ['kept', 'unreadable'],
          '${recordPrefix}kept': raw,
          '${recordPrefix}unreadable': {...raw, 'kind': 42},
        });

        final storage = GenerationHistoryStorageService();
        final historyContainer = _createAuthenticatedContainer(
          overrides: [
            generationHistoryStorageServiceProvider.overrideWithValue(storage),
            localGalleryNotifierProvider.overrideWith(
              TestLocalGalleryNotifier.new,
            ),
          ],
        );
        addTearDown(() async {
          historyContainer.dispose();
          await storage.flush();
          await box.clear();
        });
        final notifier = historyContainer.read(
          imageGenerationNotifierProvider.notifier,
        );
        await notifier.ensureGenerationHistoryRestored();
        expect(
          historyContainer
              .read(imageGenerationNotifierProvider)
              .history
              .single
              .id,
          'kept',
        );

        final earlierSave = storage.persistImages(
          changedImages: [
            GeneratedImage(id: 'queued', bytes: bytes, width: 64, height: 64),
          ],
          order: const ['queued', 'kept'],
        );
        notifier.clearHistory();
        await earlierSave;
        await notifier.flushGenerationHistory();
        expect(box.keys.toSet(), {orderKey});
        expect(await box.get(orderKey), isEmpty);

        await notifier.registerExternalImage(
          bytes,
          params: const ImageParams(),
          embedNaiMetadata: false,
        );
        await notifier.flushGenerationHistory();
        final newImage = historyContainer
            .read(imageGenerationNotifierProvider)
            .history
            .single;
        expect(await box.get(orderKey), [newImage.id]);
        expect(box.keys.toSet(), {orderKey, '$recordPrefix${newImage.id}'});
      },
    );

    test(
      'registerExternalImage should save image locally when requested',
      () async {
        final notifier = container.read(
          imageGenerationNotifierProvider.notifier,
        );
        final params = container.read(generationParamsNotifierProvider);
        final tempDir = await Directory.systemTemp.createTemp(
          'nai_launcher_director_',
        );
        addTearDown(() => tempDir.delete(recursive: true));

        await notifier.registerExternalImage(
          _validImageBytes(width: 512, height: 768),
          params: params,
          saveToLocal: true,
          saveDirectoryPath: tempDir.path,
          syncToGalleryIndex: false,
        );

        final savedImage = container
            .read(imageGenerationNotifierProvider)
            .history
            .first;
        expect(savedImage.filePath, isNotNull);
        expect(File(savedImage.filePath!).existsSync(), isTrue);
      },
    );

    test(
      'registerExternalImage with a shared createdAt names sibling outputs identically except the suffix',
      () async {
        final notifier = container.read(
          imageGenerationNotifierProvider.notifier,
        );
        final params = container.read(generationParamsNotifierProvider);
        final tempDir = await Directory.systemTemp.createTemp(
          'nai_launcher_director_siblings_',
        );
        addTearDown(() => tempDir.delete(recursive: true));
        final createdAt = DateTime(2026, 1, 2, 3, 4, 5);
        const suffixes = <String>['_blend', '_generated', '_masked'];

        final savedPaths = <String>[];
        for (final suffix in suffixes) {
          final savedPath = await notifier.registerExternalImage(
            _validImageBytes(width: 512, height: 768),
            params: params,
            saveToLocal: true,
            saveDirectoryPath: tempDir.path,
            syncToGalleryIndex: false,
            fileNameSuffix: suffix,
            createdAt: createdAt,
          );
          savedPaths.add(savedPath!);
        }

        final history = container
            .read(imageGenerationNotifierProvider)
            .history
            .take(suffixes.length);
        expect(history.map((image) => image.createdAt).toSet(), {createdAt});
        expect(
          {for (final image in history) image.filePath: image.fileNameSuffix},
          {
            for (final (index, path) in savedPaths.indexed)
              path: suffixes[index],
          },
        );
        final stems = savedPaths.map(p.basenameWithoutExtension).toList();
        final sharedStems = <String>{
          for (final (index, stem) in stems.indexed)
            stem.substring(0, stem.length - suffixes[index].length),
        };
        for (final (index, stem) in stems.indexed) {
          expect(stem, endsWith(suffixes[index]));
        }
        expect(sharedStems, hasLength(1));
        expect(sharedStems.single, startsWith('03-04-05'));
        expect(savedPaths.map(p.dirname).toSet(), hasLength(1));
      },
    );

    test(
      'registerExternalImage should preserve original bytes when metadata embedding is disabled',
      () async {
        final notifier = container.read(
          imageGenerationNotifierProvider.notifier,
        );
        final params = container.read(generationParamsNotifierProvider);
        final comfyPrompt = jsonEncode({
          '1': {
            'class_type': 'LoadImage',
            'inputs': {'image': 'launcher_input.png'},
          },
          '2': {
            'class_type': 'SaveImage',
            'inputs': {'filename_prefix': 'SeedVR2'},
          },
        });
        final originalBytes = UnifiedMetadataParser.embedTextChunkOnly(
          _validImageBytes(width: 512, height: 768),
          'prompt',
          comfyPrompt,
        );
        final tempDir = await Directory.systemTemp.createTemp(
          'nai_launcher_seedvr2_raw_',
        );
        addTearDown(() => tempDir.delete(recursive: true));

        await notifier.registerExternalImage(
          originalBytes,
          params: params,
          saveToLocal: true,
          saveDirectoryPath: tempDir.path,
          syncToGalleryIndex: false,
          embedNaiMetadata: false,
        );

        final savedImage = container
            .read(imageGenerationNotifierProvider)
            .history
            .first;
        final savedBytes = await File(savedImage.filePath!).readAsBytes();

        expect(savedImage.preserveOriginalBytesOnSave, isTrue);
        expect(savedImage.bytes, orderedEquals(originalBytes));
        expect(savedBytes, orderedEquals(originalBytes));
        final textData = UnifiedMetadataParser.extractPngTextData(savedBytes);
        expect(textData['prompt'], comfyPrompt);
        expect(textData, isNot(contains('Comment')));
      },
    );

    test(
      'registerExternalImage should prepend external result to current display',
      () async {
        final notifier = container.read(
          imageGenerationNotifierProvider.notifier,
        );
        final params = container.read(generationParamsNotifierProvider);
        final existing = GeneratedImage.create(
          _validImageBytes(width: 640, height: 960),
          width: 640,
          height: 960,
        );

        notifier.state = notifier.state.copyWith(
          currentImages: [existing],
          history: [existing],
          displayImages: [existing],
        );

        await notifier.registerExternalImage(
          _validImageBytes(width: 1280, height: 1920),
          params: params,
          width: 1280,
          height: 1920,
          addToDisplay: true,
        );

        final state = container.read(imageGenerationNotifierProvider);

        expect(state.currentImages, hasLength(2));
        expect(state.currentImages.first.width, equals(1280));
        expect(state.currentImages.first.height, equals(1920));
        expect(state.currentImages[1].id, equals(existing.id));
        expect(state.history.first.id, equals(state.currentImages.first.id));
        expect(
          state.displayImages.first.id,
          equals(state.currentImages.first.id),
        );
        expect(state.displayWidth, equals(1280));
        expect(state.displayHeight, equals(1920));
      },
    );

    test(
      'registerExternalImage should replace current display for upscale results',
      () async {
        final notifier = container.read(
          imageGenerationNotifierProvider.notifier,
        );
        final params = container.read(generationParamsNotifierProvider);
        final existing = GeneratedImage.create(
          _validImageBytes(width: 640, height: 960),
          width: 640,
          height: 960,
        );

        notifier.state = notifier.state.copyWith(
          currentImages: [existing],
          history: [existing],
          displayImages: [existing],
        );

        await notifier.registerExternalImage(
          _validImageBytes(width: 1280, height: 1920),
          params: params,
          width: 1280,
          height: 1920,
          replaceCurrentDisplay: true,
        );

        final state = container.read(imageGenerationNotifierProvider);

        expect(state.currentImages, hasLength(1));
        expect(state.displayImages, hasLength(1));
        expect(state.currentImages.single.width, equals(1280));
        expect(state.currentImages.single.height, equals(1920));
        expect(
          state.displayImages.single.id,
          equals(state.currentImages.single.id),
        );
        expect(state.history, hasLength(2));
        expect(state.history.first.id, equals(state.currentImages.single.id));
        expect(state.history.last.id, equals(existing.id));
        expect(state.displayWidth, equals(1280));
        expect(state.displayHeight, equals(1920));
      },
    );

    test(
      'registerExternalImage should rewrite embedded metadata resolution',
      () async {
        final notifier = container.read(
          imageGenerationNotifierProvider.notifier,
        );
        final params = container
            .read(generationParamsNotifierProvider)
            .copyWith(
              prompt: 'source prompt',
              negativePrompt: 'source negative',
              width: 640,
              height: 960,
              seed: 123456,
              qualityToggle: false,
              ucPreset: 3,
            );
        final upscaledBytes = await _buildImageWithEmbeddedMetadata(
          imageWidth: 1280,
          imageHeight: 1920,
          metadataWidth: 640,
          metadataHeight: 960,
          prompt: 'source prompt',
          negativePrompt: 'source negative',
          seed: 123456,
          qualityToggle: false,
          ucPreset: 3,
        );

        await notifier.registerExternalImage(
          upscaledBytes,
          params: params,
          width: 1280,
          height: 1920,
        );

        final storedBytes = container
            .read(imageGenerationNotifierProvider)
            .history
            .first
            .bytes;
        final parsed = UnifiedMetadataParser.parseFromPng(storedBytes);

        expect(parsed.success, isTrue);
        expect(parsed.metadata?.width, equals(1280));
        expect(parsed.metadata?.height, equals(1920));
        expect(parsed.metadata?.prompt, equals('source prompt'));
      },
    );

  });
}

Uint8List _validImageBytes({
  required int width,
  required int height,
  int? colorValue,
}) {
  final image = img.Image(width: width, height: height);
  if (colorValue != null) {
    img.fill(
      image,
      color: img.ColorRgb8(
        colorValue % 256,
        (colorValue * 3) % 256,
        (colorValue * 7) % 256,
      ),
    );
  }
  return Uint8List.fromList(img.encodePng(image));
}

Future<Uint8List> _buildImageWithEmbeddedMetadata({
  required int imageWidth,
  required int imageHeight,
  required int metadataWidth,
  required int metadataHeight,
  required String prompt,
  required String negativePrompt,
  required int seed,
  bool qualityToggle = false,
  int ucPreset = 3,
}) async {
  final params = ImageParams(
    prompt: prompt,
    negativePrompt: negativePrompt,
    width: metadataWidth,
    height: metadataHeight,
    seed: seed,
    qualityToggle: qualityToggle,
    ucPreset: ucPreset,
  );

  return ImageSaveUtils.rebuildImageBytesWithMetadata(
    imageBytes: _validImageBytes(width: imageWidth, height: imageHeight),
    params: params,
    actualSeed: seed,
  );
}

final class _MemoryGenerationHistoryBox extends GenerationHistoryBoxStorage {
  final _values = <String, Object?>{};

  @override
  bool get isOpen => true;

  @override
  Future<Object?> read(String key) async => _values[key];

  @override
  List<String> keysWithPrefix(String prefix) =>
      _values.keys.where((key) => key.startsWith(prefix)).toList();

  @override
  Future<void> put(String key, Object? value) async => _values[key] = value;

  @override
  Future<void> putAll(Map<String, Object?> entries) async =>
      _values.addAll(entries);

  @override
  Future<void> deleteAll(Iterable<String> keys) async {
    for (final key in keys) {
      _values.remove(key);
    }
  }
}

final class _PausedHistory extends GenerationHistoryStorageService {
  _PausedHistory() : super(enabled: false);
  final registered = Completer<String>();
  final release = Completer<void>();

  @override
  Future<void> persistImages({
    required Iterable<GeneratedImage> changedImages,
    required List<String> order,
  }) async {
    if (order.isNotEmpty && !registered.isCompleted) {
      registered.complete(order.single);
      await release.future.timeout(const Duration(seconds: 5));
    }
  }
}
