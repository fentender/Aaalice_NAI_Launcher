import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../../../core/save_naming/image_save_naming.dart';
import '../../../library/save_naming/save_name_context.dart';
import '../../../../core/utils/app_logger.dart';
import '../../../library/utils/image_save_utils.dart';
import '../../utils/nai_resolution_adapter.dart';
import '../../../library/data/models/gallery/gallery_index_admission.dart';
import '../../../../infrastructure/gateway/local_image_api.dart';
import '../../data/models/image/image_params.dart';
import '../../../prompt/data/models/fixed_tag/fixed_tag_usage_snapshot.dart';
import '../../../library/data/services/image_metadata_service.dart';
import '../../../library/data/services/metadata/local_generation_metadata.dart';
import '../../../library/data/services/metadata/unified_metadata_parser.dart';
import '../../../library/services/gallery_image_lifecycle.dart';
import '../../../library/services/generation_history_storage_service.dart';
import 'generation_models.dart';

export '../../../library/services/gallery_image_lifecycle.dart'
    show SavedFileDeletionResult;

class GenerationResultLifecycleDependencies {
  const GenerationResultLifecycleDependencies({
    required this.historyStorage,
    required this.resolveGalleryRootPath,
    required this.saveNaming,
    required this.addGalleryImages,
    required this.removeGalleryImages,
    required this.deleteGalleryFile,
    required this.incrementStatistics,
    this.publishToSystemGallery,
  });

  final GenerationHistoryStorageService historyStorage;
  final Future<String?> Function() resolveGalleryRootPath;
  final ImageSaveNaming saveNaming;
  final Future<GalleryIndexAdmission> Function(List<String> paths)
  addGalleryImages;
  final Future<void> Function(List<String> paths) removeGalleryImages;

  /// 文件已不存在时返回 `false`。
  final Future<bool> Function(String path) deleteGalleryFile;
  final Future<void> Function(int count) incrementStatistics;
  final Future<void> Function(String sourcePath, String fileName)?
  publishToSystemGallery;
}

class GenerationSaveResult {
  const GenerationSaveResult(
    this.images,
    this.savedPaths, {
    this.systemGalleryExportFailureCount = 0,
  });

  final List<GeneratedImage> images;
  final List<String> savedPaths;
  final int systemGalleryExportFailureCount;
}

class GeneratedImageRemovalResult {
  const GeneratedImageRemovalResult({
    this.removedCount = 0,
    this.files = const SavedFileDeletionResult(),
  });

  final int removedCount;
  final SavedFileDeletionResult files;
}

class ExternalImagePreparationResult {
  const ExternalImagePreparationResult({
    required this.image,
    required this.params,
  });

  final GeneratedImage image;
  final ImageParams params;
}

/// Handles durable/result-side effects. It never reads Ref and never mutates
/// ImageGenerationState; callers apply its typed results through the reducer.
class GenerationResultLifecycleService {
  const GenerationResultLifecycleService(this.dependencies);

  static const int historyLimit = 50;

  final GenerationResultLifecycleDependencies dependencies;

  Future<List<GeneratedImage>> loadHistory() =>
      dependencies.historyStorage.load();

  Future<void> persistHistory({
    required Iterable<GeneratedImage> changedImages,
    required List<String> order,
  }) => dependencies.historyStorage.persistImages(
    changedImages: changedImages,
    order: order,
  );

  Future<void> flushHistory() => dependencies.historyStorage.flush();

  List<GeneratedImage> mergeHistory(
    List<GeneratedImage> current,
    List<GeneratedImage> restored,
  ) {
    final seen = <String>{};
    return <GeneratedImage>[
      for (final image in current)
        if (seen.add(image.id)) image,
      for (final image in restored)
        if (seen.add(image.id)) image,
    ].take(historyLimit).toList(growable: false);
  }

  Future<ExternalImagePreparationResult> prepareExternalImage(
    Uint8List bytes, {
    required ImageParams params,
    String? id,
    String? batchId,
    LocalGenerationReceipt? computerReceipt,
    int? width,
    int? height,
    ImageComparisonSource? comparisonSource,
    FixedTagUsageSnapshot? fixedTagUsageSnapshot,
    required bool embedNaiMetadata,
    String fileNameSuffix = '',
    DateTime? createdAt,
  }) async {
    final size =
        _resolveImageSize(bytes, width: width, height: height) ??
        (params.width, params.height);
    final effectiveParams = params.copyWith(width: size.$1, height: size.$2);
    final Uint8List normalized;
    if (embedNaiMetadata) {
      final metadata = await ImageMetadataService().getMetadataFromBytes(bytes);
      normalized = await ImageSaveUtils.rebuildImageBytesWithMetadata(
        imageBytes: bytes,
        params: effectiveParams,
        actualSeed: metadata?.seed,
      );
    } else {
      normalized = computerReceipt == null
          ? bytes
          : LocalGenerationMetadata.embed(bytes, computerReceipt);
    }
    return ExternalImagePreparationResult(
      image: GeneratedImage.create(
        normalized,
        id: id,
        batchId: batchId,
        width: size.$1,
        height: size.$2,
        createdAt: createdAt,
        metadata: !embedNaiMetadata && computerReceipt == null
            ? UnifiedMetadataParser.parseFromImageWithoutPixelDecode(
                normalized,
              )?.metadata
            : null,
        computerReceipt: computerReceipt,
        comparisonSource: comparisonSource,
        fixedTagUsageSnapshot: fixedTagUsageSnapshot,
        preserveOriginalBytesOnSave: !embedNaiMetadata,
        fileNameSuffix: fileNameSuffix,
      ),
      params: effectiveParams,
    );
  }

  Future<GenerationSaveResult> saveImages(
    List<GeneratedImage> images, {
    String? directoryPath,
    bool syncToGalleryIndex = true,
  }) async {
    String? rootPath;
    try {
      rootPath = directoryPath ?? await dependencies.resolveGalleryRootPath();
    } catch (error, stackTrace) {
      AppLogger.e('自动保存失败', error, stackTrace);
      return GenerationSaveResult(images, const []);
    }
    if (rootPath == null) return GenerationSaveResult(images, const []);
    final directory = Directory(rootPath);
    try {
      if (!await directory.exists()) await directory.create(recursive: true);
    } catch (error, stackTrace) {
      AppLogger.e('自动保存失败', error, stackTrace);
      return GenerationSaveResult(images, const []);
    }

    final updated = <GeneratedImage>[];
    final paths = <String>[];
    var systemGalleryExportFailureCount = 0;
    for (final (index, image) in images.indexed) {
      try {
        final saved = await ImageSaveUtils.saveResultImage(
          rootPath: rootPath,
          imageBytes: image.bytes,
          preserveOriginalBytes: image.preserveOriginalBytesOnSave,
          naming: dependencies.saveNaming,
          context: SaveNameContext(
            createdAt: image.createdAt,
            imageId: image.id,
            index: index,
            width: image.width,
            height: image.height,
            fileNameSuffix: image.fileNameSuffix,
          ),
          metadata: image.metadata,
          fixedTagUsageSnapshot: image.fixedTagUsageSnapshot,
        );
        final path = saved.path;
        paths.add(path);
        updated.add(image.copyWithFilePath(path));
        final publishToSystemGallery = dependencies.publishToSystemGallery;
        if (publishToSystemGallery != null) {
          try {
            await publishToSystemGallery(path, p.basename(path));
          } catch (error, stackTrace) {
            systemGalleryExportFailureCount++;
            AppLogger.e('自动保存到系统相册失败', error, stackTrace);
          }
        }
      } catch (error, stackTrace) {
        AppLogger.e('自动保存图像失败', error, stackTrace);
        updated.add(image);
      }
    }

    if (paths.isNotEmpty) {
      if (syncToGalleryIndex) {
        try {
          // 收录失败已由图库服务按单张重试并记录，全量重扫修不了单张写不进去的图
          await dependencies.addGalleryImages(paths);
        } catch (error, stackTrace) {
          AppLogger.e('自动保存图库索引更新失败', error, stackTrace);
        }
      }
      try {
        await dependencies.incrementStatistics(paths.length);
      } catch (error) {
        AppLogger.w('统计缓存增量更新失败: $error', 'AutoSave');
      }
    }
    return GenerationSaveResult(
      updated,
      paths,
      systemGalleryExportFailureCount: systemGalleryExportFailureCount,
    );
  }

  /// 生成历史不拥有已不存在的路径，只清理本次实际删除的文件索引。
  Future<SavedFileDeletionResult> deleteSavedFiles(Iterable<String> paths) =>
      deleteGalleryOriginals(
        paths,
        deleteFile: dependencies.deleteGalleryFile,
        removeFromIndex: dependencies.removeGalleryImages,
        reconcileMissing: false,
      );

  (int, int)? _resolveImageSize(Uint8List bytes, {int? width, int? height}) {
    final encoded = NaiResolutionAdapter.readImageSize(bytes);
    if (encoded != null) return encoded;
    if (width != null && height != null) return (width, height);
    return null;
  }
}
