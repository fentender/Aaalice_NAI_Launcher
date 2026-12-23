import 'dart:async';
import 'dart:io';
import 'package:uuid/uuid.dart';
import 'dart:typed_data';

import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/utils/decoded_image_size.dart';
import '../../../core/platform/platform_capabilities.dart';
import '../../../core/services/system_gallery_publisher.dart';
import '../../../core/storage/local_storage_service.dart';
import '../../../core/utils/app_logger.dart';
import '../../gallery/utils/image_save_utils.dart';
import '../../../core/utils/image_share_sanitizer.dart';
import '../utils/nai_resolution_adapter.dart';
import '../../prompt/data/models/fixed_tag/fixed_tag_usage_snapshot.dart';
import '../data/datasources/remote/local_image_api.dart';
import '../../gallery/data/models/gallery/nai_image_metadata.dart';
import '../data/models/image/image_params.dart';
import '../data/models/image/image_stream_chunk.dart';
import '../../gallery/data/repositories/gallery_folder_repository.dart';
import '../../gallery/data/services/gallery/gallery_image_file_deleter.dart';
import '../../gallery/data/services/statistics_cache_service.dart';
import '../../gallery/services/generation_history_storage_service.dart';
import '../../prompt/services/prompt_formatting_policy.dart';
import '../../prompt/providers/fixed_tags_provider.dart';
import 'generation/generation_models.dart';
import 'generation/generation_outcome.dart';
import 'generation/generation_params_notifier.dart';
import '../../queue/providers/queued_generation_request.dart';
import 'generation/generation_result_lifecycle_service.dart';
import 'generation/image_workflow_controller.dart';
import 'generation/pending_failed_snapshots.dart';
import 'generation/stream_preview_decode.dart';
import 'generation/stream_preview_publication.dart';
import 'generation/stream_preview_snapshot.dart';
import 'generation/stream_snapshot_composition.dart';
import '../../settings/providers/image_save_settings_provider.dart';
import '../../gallery/providers/local_gallery_provider.dart';
import '../../prompt/providers/prompt_config_provider.dart';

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
  Completer<GenerationRunEnded?>? _generationInvocationSettled;
  _GenerationInvocation? _activeInvocation;
  bool get generatingArtwork => _activeInvocation?.artwork == true;
  String? get creationTask => _activeInvocation?.task.creation;
  int _runCounter = 0;
  int _activeRunId = 0;
  final Map<String, String?> _persistedHistoryFilePaths = <String, String?>{};

  // 清空历史或超出上限只移出记录、保留文件；只有用户删过的结果，晚到的保存要连文件一起清掉。
  final Set<String> _deletedImageIds = <String>{};
  final StreamPreviewSnapshotStore _streamPreviews =
      StreamPreviewSnapshotStore();
  late StreamPreviewPublication _previewPublication;
  final Set<String> _failedSnapshotKeys = {};
  final PendingFailedSnapshots _pendingFailedSnapshots =
      PendingFailedSnapshots();
  ImageComparisonSource? _activeComparisonSource;
  FixedTagUsageSnapshot? _activeFixedTagUsageSnapshot;
  bool _isDisposed = false;
  int _lifecycleEpoch = 0;

  @override
  ImageGenerationState build() {
    _previewPublication = StreamPreviewPublication(
      resolve: ref.read(streamPreviewImageResolverProvider),
      lifecycle: ref.read(streamPreviewLifecycleReaderProvider),
    );
    ref.onDispose(() {
      _isDisposed = true;
      _lifecycleEpoch++;
      _activeComparisonSource = null;
      _previewPublication.clear();
      _streamPreviews.clear();
      _pendingFailedSnapshots.discardAll();
      final invocationSettled = _generationInvocationSettled;
      _generationInvocationSettled = null;
      if (invocationSettled != null && !invocationSettled.isCompleted) {
        invocationSettled.complete();
      }
    });
    return const ImageGenerationState();
  }

  bool _isCurrentLifecycle(int epoch) =>
      !_isDisposed && epoch == _lifecycleEpoch;

  /// copyWith 省略 errorMessage 等于清空，切换提交标志时必须原样带回。
  void _setSubmitting(bool value) {
    if (state.isSubmitting == value) return;
    state = state.copyWith(
      isSubmitting: value,
      errorMessage: state.errorMessage,
    );
  }

  GenerationResultLifecycleService _lifecycle() {
    final gallery = ref.read(localGalleryNotifierProvider.notifier);
    final statistics = ref.read(statisticsCacheServiceProvider);
    final saveSettings = ref.read(imageSaveSettingsNotifierProvider);
    final systemGallery = SystemGalleryPublisher(
      syncEnabled: saveSettings.syncToSystemGallery,
      capabilities: PlatformCapabilities.operatingSystem,
    );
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
        publishToSystemGallery: systemGallery.isActive
            ? (sourcePath, fileName) async {
                final outcome = await systemGallery.publishFile(
                  sourcePath: sourcePath,
                  fileName: fileName,
                  mimeType: 'image/png',
                );
                outcome.throwIfFailed();
              }
            : null,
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
    final active = _activeComparisonSource;
    if (active != null && seen.add(active)) yield active;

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
      _pendingFailedSnapshots.placeBelowAll(restored.map((image) => image.id));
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
    await _pendingFailedSnapshots.settled();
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

  Future<void> _persistHistory() {
    _retainShareHistoryCache();
    final changed = state.history
        .where(
          (image) =>
              !_persistedHistoryFilePaths.containsKey(image.id) ||
              _persistedHistoryFilePaths[image.id] != image.filePath,
        )
        .toList();
    final historyIds = state.history.map((image) => image.id).toSet();
    final epoch = _lifecycleEpoch;
    return _lifecycle()
        .persistHistory(
          changedImages: changed,
          order: state.history.map((image) => image.id).toList(),
        )
        .then((_) {
          if (!_isCurrentLifecycle(epoch)) return;
          _persistedHistoryFilePaths
            ..removeWhere((id, _) => !historyIds.contains(id))
            ..addEntries(
              changed.map((image) => MapEntry(image.id, image.filePath)),
            );
        });
  }

  Future<GenerationRunEnded?> waitUntilGenerationInvocationSettled() =>
      _generationInvocationSettled?.future ?? Future.value();

  /// [bypassRandomPrompt]：智能体、MCP 等外部提交方显式给出的提示词不被随机模式替换。
  ///
  /// 返回这次调用自己的结局；准备阶段抛出的异常照常抛出，此时没有进入生成。
  Future<GenerationOutcome> generate(
    ImageParams params, {
    int? batchSizeOverride,
    bool preserveCharacterSnapshot = false,
    GenerationFocusedSnapshot? focusedOverride,
    bool bypassRandomPrompt = false,
    GenerationTask? task,
  }) => _generate(
    params,
    task: task ?? GenerationTask(GenerationChannel.novelAI),
    batchSizeOverride: batchSizeOverride,
    preserveCharacterSnapshot: preserveCharacterSnapshot,
    focusedOverride: focusedOverride,
    bypassRandomPrompt: bypassRandomPrompt,
  );

  /// 作品重新生成使用审核过的一份作品快照，仍经过鉴权、尺寸检查、冷却和同一任务生命周期。
  Future<GenerationOutcome> generateArtwork(
    ImageParams params,
    FixedTagUsageSnapshot fixed, {
    required GenerationTask task,
  }) => _generate(
    params,
    batchSizeOverride: 1,
    task: task,
    preserveCharacterSnapshot: true,
    focusedOverride: const ImageWorkflowState().focusedSnapshot,
    bypassRandomPrompt: true,
    artworkTags: fixed,
  );

  Future<GenerationOutcome> _generate(
    ImageParams params, {
    required GenerationTask task,
    required int? batchSizeOverride,
    required bool preserveCharacterSnapshot,
    required GenerationFocusedSnapshot? focusedOverride,
    required bool bypassRandomPrompt,
    FixedTagUsageSnapshot? artworkTags,
  }) async {
    if (_isDisposed) return task.finish(const GenerationDisposed());
    if (state.isBusy) return task.finish(const GenerationBusy());
    final invocationSettled = Completer<GenerationRunEnded?>();
    _generationInvocationSettled = invocationSettled;
    final invocation = _GenerationInvocation(
      _lifecycleEpoch,
      task,
      artwork: artworkTags != null,
    );
    _activeInvocation = invocation;
    task.bindCancel(() {
      if (identical(_activeInvocation, invocation) &&
          invocation.ended == null) {
        cancel();
      }
    });
    _setSubmitting(true);
    _previewPublication.clear();
    GenerationResultLifecycleService? lifecycle;

    try {
      lifecycle = _lifecycle();
      return task.finish(const GenerationRejected('已移除 NovelAI 云端生图，请使用电脑本地生图'));
    } finally {
      // 归属判断不可省：被取消后新一次提交已经接管标志，这里不能替它复位。
      if (_isCurrentLifecycle(invocation.epoch) &&
          identical(_activeInvocation, invocation)) {
        _activeInvocation = null;
        _setSubmitting(false);
        _activeComparisonSource = null;
        _activeFixedTagUsageSnapshot = null;
      }
      if (!invocationSettled.isCompleted) {
        invocationSettled.complete(null);
      }
      if (identical(_generationInvocationSettled, invocationSettled)) {
        _generationInvocationSettled = null;
      }
      try {
        await lifecycle?.flushHistory();
      } catch (error, stackTrace) {
        AppLogger.e(
          'Failed to flush generation history after generation',
          error,
          stackTrace,
        );
      }
    }
  }

  String _snapshotKey(int runId, int imageNumber) => '$runId:$imageNumber';

  /// 为取消、跳过或失败那一刻各槽位的最后一帧留下只读快照。
  ///
  /// 需要贴回源图的重绘快照交给后台合成，这里只预留它在历史中的位置。
  void _appendFailedSnapshots(int runId) {
    final numbers = state.streamPreviewSlots.isNotEmpty
        ? state.streamPreviewSlots.map((slot) => slot.imageNumber).toList()
        : state.currentImage > 0
        ? [state.currentImage]
        : const <int>[];
    final fixedTagUsage = _activeFixedTagUsageSnapshot;
    final capturedAt = DateTime.now();
    for (final number in numbers.reversed) {
      final key = _snapshotKey(runId, number);
      final preview = _streamPreviews.preview(runId, number);
      if (preview == null || !_failedSnapshotKeys.add(key)) continue;
      _streamPreviews.release(runId, number);
      final frame = StreamPreviewFrame(
        bytes: preview.bytes,
        placement: preview.focusedPreviewPlacement,
      );
      if (streamSnapshotPlacement(frame) == null) {
        final snapshot = _failedSnapshot(
          frame.bytes,
          preview.params,
          fixedTagUsage,
          createdAt: capturedAt,
        );
        _commitHistory([snapshot, ...state.history]);
        continue;
      }
      final id = _pendingFailedSnapshots.reserve(state.history);
      _pendingFailedSnapshots.track(
        _landFailedSnapshot(
          id,
          frame,
          compose: ref.read(streamSnapshotComposerProvider),
          params: preview.params,
          fixedTagUsage: fixedTagUsage,
          capturedAt: capturedAt,
          epoch: _lifecycleEpoch,
        ),
      );
    }
    _retainHistoryCaches();
  }

  Future<void> _landFailedSnapshot(
    String id,
    StreamPreviewFrame frame, {
    required StreamSnapshotComposer compose,
    required ImageParams params,
    required FixedTagUsageSnapshot? fixedTagUsage,
    required DateTime capturedAt,
    required int epoch,
  }) async {
    Uint8List bytes;
    try {
      bytes = await compose(frame);
    } catch (error, stackTrace) {
      AppLogger.e(
        'Failed to compose stream snapshot; keeping the raw preview',
        error,
        stackTrace,
      );
      bytes = frame.bytes;
    }
    if (!_isCurrentLifecycle(epoch)) return;
    final floor = _pendingFailedSnapshots.take(id);
    if (floor == null) return;
    final snapshot = _failedSnapshot(
      bytes,
      params,
      fixedTagUsage,
      id: id,
      createdAt: capturedAt,
    );
    _commitHistory(
      PendingFailedSnapshots.insert(state.history, snapshot, floor),
    );
    _retainHistoryCaches();
  }

  GeneratedImage _failedSnapshot(
    Uint8List bytes,
    ImageParams params,
    FixedTagUsageSnapshot? fixedTagUsage, {
    required DateTime createdAt,
    String? id,
  }) {
    final size =
        NaiResolutionAdapter.readImageSize(bytes) ??
        (params.width, params.height);
    return GeneratedImage.create(
      bytes,
      id: id,
      createdAt: createdAt,
      width: size.$1,
      height: size.$2,
      kind: GeneratedImageKind.failedStreamSnapshot,
      fixedTagUsageSnapshot: fixedTagUsage,
      metadata: _metadataFromParams(
        params,
        outputWidth: size.$1,
        outputHeight: size.$2,
        fixedTagUsageSnapshot: fixedTagUsage,
      ),
    );
  }

  /// 快照可能在失败状态写入之后才落地，copyWith 省略 errorMessage 会把错误清掉。
  void _commitHistory(List<GeneratedImage> history) {
    state = state.copyWith(
      history: history
          .take(GenerationResultLifecycleService.historyLimit)
          .toList(),
      errorMessage: state.errorMessage,
    );
  }

  void skipCurrentRequest() {
    cancel();
  }

  void cancel() {
    if (_isDisposed) return;
    _previewPublication.clear();
        // 状态里的终态可能是上一次运行留下的；只有这次运行确实已经结束（只剩落盘收尾）
    // 或根本没有运行时才保留它，仍在提交、准备或生成中的一律改为已取消
    final invocation = _activeInvocation;
    final settled = invocation == null
        ? !state.isGenerating
        : invocation.ended != null;
    if (!settled && invocation != null) {
      invocation.cancelled = true;
      // 准备阶段由恢复执行的调用区分单独取消和随后被新调用接管。
      if (invocation.entered) {
        invocation.task.finish(const GenerationRunCancelled());
      }
    }
    final runId = _activeRunId;
    _activeInvocation = null;
    _activeComparisonSource = null;
    _appendFailedSnapshots(runId);
    _streamPreviews.clear();
    _activeRunId = ++_runCounter;
    state = state.copyWith(
      status: settled ? state.status : GenerationStatus.cancelled,
      progress: settled ? state.progress : 0,
      currentImage: 0,
      totalImages: 0,
      clearStreamPreview: true,
      isSubmitting: false,
      preparationCancelled: !settled && state.isPreparing,
      errorMessage: settled ? state.errorMessage : null,
    );
  }

  /// Registers a result produced outside the normal generation stream.
  ///
  /// [comparisonSourceImage] is supplied by single-source transformations such
  /// as NovelAI upscale and local upscale so their result can be compared.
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
      if (known[id] case final existing?) {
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
    await _persistHistory();
    ensureAvailable();
    if (!autoSave) return images;
    final missing = images.where((image) => image.filePath == null).toList();
    if (missing.isEmpty) return images;
    final result = await _saveImages(missing, epoch: epoch);
    ensureAvailable();
    await _persistHistory();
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
    _retainHistoryCaches();
    if (saveToLocal) {
      final result = await _saveImages(
        [image],
        epoch: epoch,
        directoryPath: saveDirectoryPath,
        syncToGalleryIndex: syncToGalleryIndex,
      );
      _retainHistoryCaches();
      return result.images.firstOrNull;
    }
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
    final orphanedPaths = <String>[];
    for (final image in result.images) {
      final path = image.filePath;
      if (path == null) continue;
      if (_deletedImageIds.contains(image.id)) {
        orphanedPaths.add(path);
      } else {
        replacements[image.id] = image;
      }
    }
    if (replacements.isNotEmpty) _replaceImages(replacements);
    if (orphanedPaths.isNotEmpty) {
      await lifecycle.deleteSavedFiles(orphanedPaths);
    }
    return GenerationSaveResult(
      result.images
          .where((image) => !_deletedImageIds.contains(image.id))
          .toList(),
      result.savedPaths.where((path) => !orphanedPaths.contains(path)).toList(),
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
    _pendingFailedSnapshots.discardAll();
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

  /// 从当前批次、历史与中央预览移除这些结果，并永久删除它们关联的图库文件。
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
    _activeInvocation?.images.removeWhere(
      (image) => removed.containsKey(image.id),
    );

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
    _retainHistoryCaches();

    final referencedPaths = <String?>{
      for (final image in [
        ...state.currentImages,
        ...state.history,
        ...state.displayImages,
      ])
        image.filePath,
    };
    final paths = <String>[
      for (final image in removed.values)
        if (image.filePath case final String path
            when path.isNotEmpty && !referencedPaths.contains(path))
          path,
    ];
    final files = paths.isEmpty
        ? const SavedFileDeletionResult()
        : await _lifecycle().deleteSavedFiles(paths);
    return GeneratedImageRemovalResult(
      removedCount: removed.length,
      files: files,
    );
  }

  void updateDisplayImages(List<GeneratedImage> images) {
    state = state.copyWith(displayImages: images);
  }

  void updateImageFilePath(String imageId, String filePath) {
    if (_deletedImageIds.contains(imageId)) {
      unawaited(_lifecycle().deleteSavedFiles([filePath]));
      return;
    }
    final image = state.findImageById(imageId);
    if (image == null) return;
    _replaceImages({imageId: image.copyWithFilePath(filePath)});
    _retainHistoryCaches();
  }


  Future<String> generateAndApplyRandomPrompt({
    int? seed,
    String? model,
  }) async {
    if (_isDisposed) return '';
    final epoch = _lifecycleEpoch;
    final params = ref.read(generationParamsNotifierProvider);
    final selectedModel = model ?? params.model;
    final result = await ref
        .read(promptConfigNotifierProvider.notifier)
        .generateRandomPrompt(model: selectedModel, seed: seed);
    if (!_isCurrentLifecycle(epoch)) return result.mainPrompt;
    final policy = ref.read(promptFormattingPolicyProvider);
    String format(String prompt) =>
        policy.apply(prompt, convertSdSyntax: false);
    final formatted = format(result.mainPrompt);
    ref.read(generationParamsNotifierProvider.notifier).updatePrompt(formatted);
    return formatted;
  }


  NaiImageMetadata _metadataFromParams(
    ImageParams params, {
    required int outputWidth,
    required int outputHeight,
    required FixedTagUsageSnapshot? fixedTagUsageSnapshot,
  }) {
    final effective = params.resolveFixedSettings().copyWith(
      width: outputWidth,
      height: outputHeight,
    );
    final comment = ImageSaveUtils.buildCommentJson(
      params: effective,
      actualSeed: effective.seed,
    );
    final textFields = ImageSaveUtils.buildMetadata(
      commentJson: comment,
      params: effective,
    );
    final metadata = NaiImageMetadata.fromNaiComment(
      textFields,
      rawJson: textFields['Comment'] as String,
    );
    // 快照不再进 PNG，内存元数据仍要带上供历史面板与详情页判定固定词。
    return fixedTagUsageSnapshot == null
        ? metadata
        : metadata.withFixedTagUsageData(fixedTagUsageSnapshot.toJson());
  }
}

// 一次 generate() 调用的运行记录，结局只从这里得出，不读可能属于上一次运行的状态
class _GenerationInvocation {
  _GenerationInvocation(this.epoch, this.task, {required this.artwork});
  final bool artwork;

  final GenerationTask task;
  final String batchId = const Uuid().v4();
  final images = <GeneratedImage>[];

  final int epoch;

  /// 本次运行的 GenerationStarted 已归约，状态进入过 generating。
  bool entered = false;

  /// 本次运行最后一个终态事件。
  GenerationRunEnded? ended;

  /// cancel() 在本次运行结束前到达。
  bool cancelled = false;
}
