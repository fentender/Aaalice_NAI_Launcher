import 'dart:async';
import 'dart:io';
import 'package:uuid/uuid.dart';
import 'dart:typed_data';

import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/utils/decoded_image_size.dart';
import '../../../infrastructure/storage/local_storage_service.dart';
import '../../../core/utils/app_logger.dart';
import '../../../core/utils/image_share_sanitizer.dart';
import '../../prompt/data/models/fixed_tag/fixed_tag_usage_snapshot.dart';
import '../../../infrastructure/gateway/local_image_api.dart';
import '../data/models/image/image_params.dart';
import '../../library/data/repositories/gallery_folder_repository.dart';
import '../../library/data/services/gallery/gallery_image_file_deleter.dart';
import '../../library/data/services/gallery/gallery_path_utils.dart';
import '../../library/data/services/statistics_cache_service.dart';
import '../../library/services/generation_history_storage_service.dart';
import '../../creation/application/canvas_prompt_state.dart';
import '../../prompt/providers/fixed_tags_provider.dart';
import 'generation/generation_models.dart';
import 'generation/generation_params_notifier.dart';
import 'generation/generation_result_lifecycle_service.dart';
import '../../settings/providers/image_save_settings_provider.dart';
import '../../library/providers/local_gallery_provider.dart';

export 'generation/generation_models.dart';
export 'generation/generation_outcome.dart';
export 'generation/generation_cooldown_provider.dart';
export 'generation/generation_params_notifier.dart';
export 'generation/generation_auxiliary_notifiers.dart';
export 'generation/generation_settings_notifiers.dart';
export 'generation/generation_command.dart';
export 'generation/generation_result_lifecycle_service.dart';
export 'generation/retry_policy_notifier.dart';

part 'image_generation_provider.g.dart';

@Riverpod(keepAlive: true)
class ImageGenerationNotifier extends _$ImageGenerationNotifier {
  Future<void>? _historyRestoreInFlight;
  bool _hasRestoredHistory = false;
  final Map<String, String?> _persistedHistoryFilePaths = <String, String?>{};
  int _page = 0;
  int _pageRevision = 0;
  int _saving = 0;
  String? _sourceId;
  String? _previewId;

  // 删除过的结果不能因保存晚到而重新出现；从历史移出不等同于删除。
  final Set<String> _deletedImageIds = <String>{};
  final Map<String, String?> _confirmedDeletionPaths = <String, String?>{};
  bool _isDisposed = false;
  int _lifecycleEpoch = 0;

  int get historyPage => _page;

  Iterable<String> get recentFileIds => _page == 0
      ? state.history
            .take(5)
            .where((image) => image.filePath != null)
            .map((image) => image.id)
      : ref.read(generationHistoryStorageServiceProvider).recentFileIds;

  Future<List<GeneratedImage>> recentImages() async {
    await ensureGenerationHistoryRestored();
    if (_page == 0) return state.history;
    return ref.read(generationHistoryStorageServiceProvider).page(0);
  }

  @override
  ImageGenerationState build() {
    // 观察实际使用中的画布，不为恢复历史而创建编辑会话。
    ref.listen(generationParamsNotifierProvider, (previous, params) {
      final source = params.sourceImage;
      if (identical(previous?.sourceImage, source)) return;
      final old = _sourceId;
      _sourceId = source == null
          ? null
          : state.mergedPanelImages
                .where((image) => identical(image.bytes, source))
                .firstOrNull
                ?.id;
      if (old != null && old != _sourceId) _trimAfterRelease();
    }, weak: true);
    ref.onDispose(() {
      _isDisposed = true;
      _lifecycleEpoch++;
    });
    return const ImageGenerationState();
  }

  bool _isCurrentLifecycle(int epoch) =>
      !_isDisposed && epoch == _lifecycleEpoch;

  GenerationResultLifecycleService _lifecycle() {
    final gallery = ref.read(localGalleryNotifierProvider.notifier);
    final statistics = ref.read(statisticsCacheServiceProvider);
    final saveSettings = ref.read(imageSaveSettingsNotifierProvider);
    return GenerationResultLifecycleService(
      GenerationResultLifecycleDependencies(
        historyStorage: ref.read(generationHistoryStorageServiceProvider),
        resolveGalleryRootPath: GalleryFolderRepository.instance.getRootPath,
        saveNaming: saveSettings.naming,
        addGalleryImages: gallery.addNewlySavedImages,
        removeGalleryImages: gallery.removeDeletedImages,
        deleteGalleryFile: GalleryImageFileDeleter(
          ref.read(localStorageServiceProvider),
        ).delete,
        incrementStatistics: statistics.incrementImageCount,
      ),
    );
  }

  ImageComparisonSource? _comparisonSourceFor(Uint8List bytes) {
    return ImageComparisonSource.fromBytes(
      bytes,
      reuseCandidates: _retainedComparisonSources(),
    );
  }

  /// Reuses only sources already owned by live results; there is deliberately
  /// no separate cache that could outlive history eviction or display cleanup.
  Iterable<ImageComparisonSource> _retainedComparisonSources() sync* {
    final seen = <ImageComparisonSource>{};
    for (final images in <List<GeneratedImage>>[
      state.currentImages,
      state.history,
      state.displayImages,
    ]) {
      for (final image in images) {
        final source = image.comparisonSource;
        if (source != null && seen.add(source)) yield source;
      }
    }
  }

  Future<void> ensureGenerationHistoryRestored() {
    if (_isDisposed || _hasRestoredHistory) return Future<void>.value();
    final current = _historyRestoreInFlight;
    if (current != null) return current;
    final epoch = _lifecycleEpoch;
    final lifecycle = _lifecycle();
    late final Future<void> restore;
    restore = _restoreGenerationHistory(lifecycle, epoch).whenComplete(() {
      if (_isCurrentLifecycle(epoch) &&
          identical(_historyRestoreInFlight, restore)) {
        _historyRestoreInFlight = null;
      }
    });
    _historyRestoreInFlight = restore;
    return restore;
  }

  Future<void> _restoreGenerationHistory(
    GenerationResultLifecycleService lifecycle,
    int epoch,
  ) async {
    try {
      final restored = await lifecycle.loadHistory();
      if (!_isCurrentLifecycle(epoch)) return;
      _hasRestoredHistory = true;
      if (restored.isEmpty) return;
      final merged = lifecycle.mergeHistory(state.history, restored);
      final restorePreview =
          !state.isGenerating &&
          state.displayImages.isEmpty &&
          merged.isNotEmpty;
      _persistedHistoryFilePaths
        ..clear()
        ..addEntries(
          restored.map((image) => MapEntry(image.id, image.filePath)),
        );
      state = state.copyWith(
        status: state.status == GenerationStatus.idle
            ? GenerationStatus.completed
            : state.status,
        history: merged,
        displayImages: restorePreview ? [merged.first] : state.displayImages,
        displayWidth: restorePreview ? merged.first.width : state.displayWidth,
        displayHeight: restorePreview
            ? merged.first.height
            : state.displayHeight,
      );
      _retainHistoryCaches();
    } catch (error, stackTrace) {
      AppLogger.e('Failed to restore generation history', error, stackTrace);
    }
  }

  /// 等仍在合成的失败快照落地后，把历史写入存储。
  Future<void> flushGenerationHistory() async {
    if (_isDisposed) return;
    final lifecycle = _lifecycle();
    await lifecycle.flushHistory();
  }

  void _retainShareHistoryCache() {
    final retainedIds = <String>{
      for (final image in state.currentImages) image.id,
      for (final image in state.history) image.id,
    };
    unawaited(
      ShareImagePreparationService.instance.retainHistoryImageIds(retainedIds),
    );
  }

  void _retainHistoryCaches() {
    if (_isDisposed) return;
    // 后台快照由存储层记录错误，显式登记直接等待这一笔写入。
    unawaited(_persistHistory().catchError((Object _) {}));
  }

  Future<GeneratedImage?> findHistoryImage(String id) async {
    await ensureGenerationHistoryRestored();
    final visible = state.findImageById(id);
    if (visible != null) return visible;
    return ref.read(generationHistoryStorageServiceProvider).find(id);
  }

  Future<void> revealHistoryImage(String id) async {
    await ensureGenerationHistoryRestored();
    if (state.findImageById(id) != null) return;
    final storage = ref.read(generationHistoryStorageServiceProvider);
    if (storage.contains(id)) await showHistoryPage(storage.pageOf(id));
  }

  Future<void> showHistoryPage(int number) async {
    final revision = ++_pageRevision;
    final storage = ref.read(generationHistoryStorageServiceProvider);
    final page = await storage.page(number);
    if (_isDisposed || revision != _pageRevision) return;
    _page = number;
    _persistedHistoryFilePaths
      ..clear()
      ..addEntries(page.map((image) => MapEntry(image.id, image.filePath)));
    state = state.copyWith(history: page);
    _retainShareHistoryCache();
  }

  Future<void> manageTemporaryImages({
    int? limit,
    Set<String>? clear,
    Set<String> exported = const {},
  }) async {
    if (_isDisposed) return;
    final storage = ref.read(generationHistoryStorageServiceProvider);
    if (exported.isNotEmpty &&
        !exported.any(storage.contains) &&
        !state.history.any((image) => exported.contains(image.id))) {
      return;
    }
    await ensureGenerationHistoryRestored();
    if (_isDisposed) return;
    await _persistHistory(limit: limit, clear: clear, exported: exported);
  }

  void protectPreview(String? id) {
    final previous = _previewId;
    _previewId = id;
    if (previous != null && previous != id) _trimAfterRelease();
  }

  void _trimAfterRelease() {
    final usage = ref.read(generationHistoryStorageServiceProvider).usage.value;
    if (usage.count > usage.limit ||
        usage.total - usage.count > GenerationHistoryStorageService.pageSize) {
      _retainHistoryCaches();
    }
  }

  Future<void> _persistHistory({
    Set<String> removed = const {},
    int? limit,
    Set<String>? clear,
    Set<String> exported = const {},
    List<GeneratedImage> added = const [],
  }) {
    final storage = ref.read(generationHistoryStorageServiceProvider);
    final revision = ++_pageRevision;
    _retainShareHistoryCache();
    final visible = {
      for (final image in [...state.history, ...added]) image.id: image,
    };
    final changed = visible.values
        .where(
          (image) =>
              !_persistedHistoryFilePaths.containsKey(image.id) ||
              _persistedHistoryFilePaths[image.id] != image.filePath,
        )
        .toList();
    final historyIds = state.history.map((image) => image.id).toSet();
    final epoch = _lifecycleEpoch;
    return storage
        .savePage(
          changedImages: changed,
          order: {...added.map((image) => image.id), ...historyIds}.toList(),
          removed: removed,
          protected: {
            ?_sourceId,
            ?_previewId,
            for (final image in [
              ...state.currentImages,
              ...state.displayImages,
            ])
              image.id,
          },
          deferTrim: _saving > 0,
          clearTemporary: clear,
          exported: exported,
          limit: limit,
        )
        .then((_) async {
          if (!_isCurrentLifecycle(epoch) || revision != _pageRevision) return;
          _persistedHistoryFilePaths
            ..removeWhere((id, _) => !historyIds.contains(id))
            ..addEntries(
              changed.map((image) => MapEntry(image.id, image.filePath)),
            );
          if (storage.enabled &&
              (_page != 0 && (added.isNotEmpty || changed.isNotEmpty) ||
                  state.history.any((image) => !storage.contains(image.id)))) {
            await showHistoryPage(0);
          }
        });
  }

  /// Registers a result produced by an external image operation.
  ///
  /// [comparisonSourceImage] is supplied by single-source transformations such
  /// as local upscale so their result can be compared.
  /// [fileNameSuffix] stays on the entry and is appended to the name produced
  /// by the save naming rule on every save, so sibling outputs of one
  /// operation stay distinguishable.
  /// [createdAt] defaults to now; sibling outputs of one operation pass the
  /// same instant so time-based file names keep them grouped.
  Future<String?> registerExternalImage(
    Uint8List imageBytes, {
    required ImageParams params,
    int? width,
    int? height,
    Uint8List? comparisonSourceImage,
    bool saveToLocal = false,
    String? saveDirectoryPath,
    bool syncToGalleryIndex = true,
    bool addToDisplay = false,
    bool replaceCurrentDisplay = false,
    bool embedNaiMetadata = true,
    String fileNameSuffix = '',
    DateTime? createdAt,
  }) async {
    final image = await registerExternalImageEntry(
      imageBytes,
      params: params,
      width: width,
      height: height,
      comparisonSourceImage: comparisonSourceImage,
      saveToLocal: saveToLocal,
      saveDirectoryPath: saveDirectoryPath,
      syncToGalleryIndex: syncToGalleryIndex,
      addToDisplay: addToDisplay,
      replaceCurrentDisplay: replaceCurrentDisplay,
      embedNaiMetadata: embedNaiMetadata,
      fileNameSuffix: fileNameSuffix,
      createdAt: createdAt,
    );
    return image?.filePath;
  }

  /// 全部图片准备成功后一次登记。恢复同一网关任务时复用稳定身份及已保存路径。
  Future<List<GeneratedImage>> registerBatch(
    List<(Uint8List, LocalGenerationReceipt?)> entries, {
    String? batchId,
    Uint8List? source,
  }) async {
    if (entries.isEmpty) return const [];
    final batch = batchId ?? const Uuid().v4();
    final autoSave = ref.read(imageSaveSettingsNotifierProvider).autoSave;
    await ensureGenerationHistoryRestored();
    final epoch = _lifecycleEpoch;
    final lifecycle = _lifecycle();
    final images = <GeneratedImage>[];
    final comparison = source == null ? null : _comparisonSourceFor(source);
    void ensureAvailable() {
      if (!_isCurrentLifecycle(epoch) ||
          images.any((image) => _deletedImageIds.contains(image.id))) {
        throw const FormatException('Image is no longer available');
      }
    }

    final known = {
      for (final image in [...state.history, ...state.currentImages])
        image.id: image,
    };
    for (final (index, entry) in entries.indexed) {
      final (bytes, receipt) = entry;
      final size = DecodedImageSize.readDeclaredSize(bytes);
      if (size == null) throw const FormatException('Invalid image resource');
      final (width, height) = size;
      final id = batchId == null
          ? null
          : const Uuid().v5(Namespace.url.value, '$batchId/$index');
      final existing =
          known[id] ??
          (id == null
              ? null
              : await ref
                    .read(generationHistoryStorageServiceProvider)
                    .find(id));
      if (existing != null) {
        images.add(existing);
        continue;
      }
      final prepared = await lifecycle.prepareExternalImage(
        bytes,
        id: id,
        batchId: batch,
        params: ImageParams(width: width, height: height),
        width: width,
        height: height,
        computerReceipt: receipt,
        comparisonSource: comparison,
        embedNaiMetadata: false,
      );
      images.add(prepared.image);
    }
    ensureAvailable();
    final origin = entries.first.$2?.origin;
    final project = origin?.project;
    if (project != null) {
      await ref
          .read(generationHistoryStorageServiceProvider)
          .creations
          .append(origin!.id, project, origin.revision!, images);
      ensureAvailable();
    }
    final ids = images.map((image) => image.id).toSet();
    state = state.copyWith(
      currentImages: project == null ? images : null,
      displayImages: project == null ? images : null,
      displayWidth: project == null ? images.first.width : null,
      displayHeight: project == null ? images.first.height : null,
      history: [
        ...images,
        ...state.history.where((old) => !ids.contains(old.id)),
      ].take(GenerationResultLifecycleService.historyLimit).toList(),
    );
    final missing = images.where((image) => image.filePath == null).toList();
    if (!autoSave || missing.isEmpty) {
      await _persistHistory(added: images);
      ensureAvailable();
      return images;
    }
    final GenerationSaveResult result;
    _saving++;
    try {
      await _persistHistory(added: images);
      ensureAvailable();
      result = await _saveImages(missing, epoch: epoch);
      ensureAvailable();
    } finally {
      _saving--;
    }
    await _persistHistory(added: result.images);
    ensureAvailable();
    if (result.images.length != missing.length ||
        result.images.any((image) => image.filePath == null)) {
      throw const FileSystemException('自动保存失败');
    }
    final saved = {for (final image in result.images) image.id: image};
    return [for (final image in images) saved[image.id] ?? image];
  }

  /// Same as [registerExternalImage], but returns the registered history entry
  /// so callers can address the result by its stable id.
  ///
  /// Returns null when the generation lifecycle ended or the entry was deleted
  /// before registration finished.
  Future<GeneratedImage?> registerExternalImageEntry(
    Uint8List imageBytes, {
    required ImageParams params,
    LocalGenerationReceipt? computerReceipt,
    int? width,
    int? height,
    Uint8List? comparisonSourceImage,
    bool saveToLocal = false,
    String? saveDirectoryPath,
    bool syncToGalleryIndex = true,
    bool addToDisplay = false,
    bool replaceCurrentDisplay = false,
    bool embedNaiMetadata = true,
    String fileNameSuffix = '',
    DateTime? createdAt,
  }) async {
    assert(!addToDisplay || !replaceCurrentDisplay);
    if (_isDisposed) return null;
    final epoch = _lifecycleEpoch;
    final lifecycle = _lifecycle();
    final prepared = await lifecycle.prepareExternalImage(
      imageBytes,
      params: params,
      computerReceipt: computerReceipt,
      width: width,
      height: height,
      comparisonSource: comparisonSourceImage == null
          ? null
          : _comparisonSourceFor(comparisonSourceImage),
      fixedTagUsageSnapshot: embedNaiMetadata
          ? FixedTagUsageSnapshot.capture(
              ref.read(fixedTagsNotifierProvider).entries,
            )
          : null,
      embedNaiMetadata: embedNaiMetadata,
      fileNameSuffix: fileNameSuffix,
      createdAt: createdAt,
    );
    if (!_isCurrentLifecycle(epoch)) return null;
    final image = prepared.image;
    final shouldDisplay = addToDisplay || replaceCurrentDisplay;
    state = state.copyWith(
      currentImages: replaceCurrentDisplay
          ? [image]
          : addToDisplay
          ? [image, ...state.currentImages]
          : state.currentImages,
      history: [
        image,
        ...state.history,
      ].take(GenerationResultLifecycleService.historyLimit).toList(),
      displayImages: replaceCurrentDisplay
          ? [image]
          : addToDisplay
          ? [image, ...state.displayImages]
          : state.displayImages,
      displayWidth: shouldDisplay ? image.width : state.displayWidth,
      displayHeight: shouldDisplay ? image.height : state.displayHeight,
    );
    if (saveToLocal) {
      final GenerationSaveResult result;
      _saving++;
      try {
        _retainHistoryCaches();
        result = await _saveImages(
          [image],
          epoch: epoch,
          directoryPath: saveDirectoryPath,
          syncToGalleryIndex: syncToGalleryIndex,
        );
      } finally {
        _saving--;
      }
      if (_isCurrentLifecycle(epoch)) {
        await _persistHistory(added: result.images);
      }
      return result.images.firstOrNull;
    }
    _retainHistoryCaches();
    return image;
  }

  Future<GenerationSaveResult> _saveImages(
    List<GeneratedImage> images, {
    required int epoch,
    String? directoryPath,
    bool syncToGalleryIndex = true,
  }) async {
    if (!_isCurrentLifecycle(epoch)) {
      return GenerationSaveResult(images, const []);
    }
    final lifecycle = _lifecycle();
    final result = await lifecycle.saveImages(
      images,
      directoryPath: directoryPath,
      syncToGalleryIndex: syncToGalleryIndex,
    );
    if (!_isCurrentLifecycle(epoch)) return const GenerationSaveResult([], []);
    final replacements = <String, GeneratedImage>{};
    final removedPaths = <String>{};
    final orphanedPaths = <String, String>{};
    for (final image in result.images) {
      final path = image.filePath;
      if (path == null) continue;
      if (_deletedImageIds.contains(image.id)) {
        removedPaths.add(path);
        if (_canDeleteImagePath(image.id, path)) {
          orphanedPaths[galleryFilePathKey(path)] = path;
        }
      } else {
        replacements[image.id] = image;
      }
    }
    if (replacements.isNotEmpty) _replaceImages(replacements);
    final unreferencedPaths = orphanedPaths.values
        .where((path) => !_isImagePathReferenced(path))
        .toList();
    if (unreferencedPaths.isNotEmpty) {
      await lifecycle.deleteSavedFiles(unreferencedPaths);
    }
    return GenerationSaveResult(
      result.images
          .where((image) => !_deletedImageIds.contains(image.id))
          .toList(),
      result.savedPaths.where((path) => !removedPaths.contains(path)).toList(),
      systemGalleryExportFailureCount: result.systemGalleryExportFailureCount,
    );
  }

  void _replaceImages(Map<String, GeneratedImage> replacements) {
    List<GeneratedImage> updated(List<GeneratedImage> images) => [
      for (final image in images) replacements[image.id] ?? image,
    ];
    state = state.copyWith(
      currentImages: updated(state.currentImages),
      history: updated(state.history),
      displayImages: updated(state.displayImages),
    );
  }

  void clearCurrent() {
    state = state.copyWith(
      currentImages: [],
      status: GenerationStatus.idle,
      completionPreviews: const {},
    );
    _retainHistoryCaches();
  }

  void clearError() {
    if (state.status == GenerationStatus.error) {
      state = state.copyWith(status: GenerationStatus.idle, errorMessage: null);
    }
  }

  void clearHistory() {
    _pageRevision++;
    _page = 0;
    final epoch = _lifecycleEpoch;
    ref.read(generationHistoryStorageServiceProvider).clear().then((_) {
      if (_isCurrentLifecycle(epoch)) _persistedHistoryFilePaths.clear();
    }).ignore();
    state = state.copyWith(
      currentImages: [],
      history: [],
      completionPreviews: const {},
    );
    _retainShareHistoryCache();
  }

  /// 从历史交互删除结果，仅删除确认时与各结果关联的图库文件。
  Future<GeneratedImageRemovalResult> removeConfirmedImages(
    Map<String, String?> confirmedPaths,
  ) {
    for (final MapEntry(key: id, value: path) in confirmedPaths.entries) {
      if (state.findImageById(id) != null) _confirmedDeletionPaths[id] = path;
    }
    return removeImages(confirmedPaths.keys);
  }

  /// 从当前批次、历史与中央预览移除这些结果，并删除范围内的图库文件。
  ///
  /// 仍被其他结果引用的文件不会删除。
  Future<GeneratedImageRemovalResult> removeImages(
    Iterable<String> imageIds,
  ) async {
    if (_isDisposed) return const GeneratedImageRemovalResult();
    final ids = imageIds.toSet();
    final removed = <String, GeneratedImage>{
      for (final image in [
        ...state.currentImages,
        ...state.history,
        ...state.displayImages,
      ])
        if (ids.contains(image.id)) image.id: image,
    };
    if (removed.isEmpty) return const GeneratedImageRemovalResult();
    _deletedImageIds.addAll(removed.keys);

    bool retained(GeneratedImage image) => !removed.containsKey(image.id);
    final displayImages = state.displayImages.where(retained).toList();
    state = state.copyWith(
      currentImages: state.currentImages.where(retained).toList(),
      history: state.history.where(retained).toList(),
      displayImages: displayImages,
      displayWidth: displayImages.isEmpty ? null : displayImages.first.width,
      displayHeight: displayImages.isEmpty ? null : displayImages.first.height,
      completionPreviews: {
        for (final entry in state.completionPreviews.entries)
          if (!removed.containsKey(entry.key)) entry.key: entry.value,
      },
      errorMessage: state.errorMessage,
    );
    unawaited(
      _persistHistory(removed: removed.keys.toSet()).catchError((Object _) {}),
    );

    final paths = <String, String>{
      for (final image in removed.values)
        if (image.filePath case final String path
            when _canDeleteImagePath(image.id, path) &&
                !_isImagePathReferenced(path))
          galleryFilePathKey(path): path,
    };
    final files = paths.isEmpty
        ? const SavedFileDeletionResult()
        : await _lifecycle().deleteSavedFiles(paths.values);
    return GeneratedImageRemovalResult(
      removedCount: removed.length,
      files: files,
    );
  }

  bool _canDeleteImagePath(String imageId, String path) {
    if (path.isEmpty) return false;
    if (!_confirmedDeletionPaths.containsKey(imageId)) return true;
    final confirmedPath = _confirmedDeletionPaths[imageId];
    return confirmedPath != null &&
        galleryFilePathKey(confirmedPath) == galleryFilePathKey(path);
  }

  bool _isImagePathReferenced(String path) {
    final key = galleryFilePathKey(path);
    bool referencesPath(GeneratedImage image) {
      final filePath = image.filePath;
      return filePath != null && galleryFilePathKey(filePath) == key;
    }

    return state.currentImages.any(referencesPath) ||
        state.history.any(referencesPath) ||
        state.displayImages.any(referencesPath) ||
        ref
            .read(generationHistoryStorageServiceProvider)
            .referencesPath(key, _deletedImageIds);
  }

  void updateDisplayImages(List<GeneratedImage> images) {
    state = state.copyWith(displayImages: images);
    _trimAfterRelease();
  }

  Future<void> updateImageFilePath(String imageId, String filePath) async {
    if (_deletedImageIds.contains(imageId)) {
      if (_canDeleteImagePath(imageId, filePath) &&
          !_isImagePathReferenced(filePath)) {
        unawaited(_lifecycle().deleteSavedFiles([filePath]));
      }
      return;
    }
    final storage = ref.read(generationHistoryStorageServiceProvider);
    final visible = state.findImageById(imageId);
    if (visible == null && !storage.contains(imageId)) return;
    final image = visible ?? await storage.find(imageId);
    if (image == null || _isDisposed || _deletedImageIds.contains(imageId)) {
      return;
    }
    final saved = image.copyWithFilePath(filePath);
    _replaceImages({imageId: saved});
    if (storage.contains(imageId)) {
      await _persistHistory(added: [saved]);
    } else if (state.history.any((item) => item.id == imageId)) {
      // 记录仍在首次登记中，沿用历史快照的串行写入，不阻塞作品自身的图库关联。
      _retainHistoryCaches();
    }
  }

  Future<String> generateAndApplyRandomPrompt({
    int? seed,
    String? model,
    bool Function()? current,
  }) async {
    if (_isDisposed) return '';
    final epoch = _lifecycleEpoch;
    return await ref
            .read(canvasPromptProvider.notifier)
            .drawRandom(
              seed: seed,
              model: model,
              current: () =>
                  _isCurrentLifecycle(epoch) && (current == null || current()),
            ) ??
        '';
  }
}
