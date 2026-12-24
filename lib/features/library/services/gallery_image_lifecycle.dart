import 'dart:io';

import '../../../core/utils/app_logger.dart';
import '../data/services/gallery/gallery_image_file_deleter.dart';

class SavedFileDeletionResult {
  const SavedFileDeletionResult({
    this.deletedPaths = const [],
    this.missingPaths = const [],
    this.failures = const {},
    this.cleanupFailures = const {},
    this.indexCleanupFailure,
  });

  final List<String> deletedPaths;
  final List<String> missingPaths;
  final Map<String, Object> failures;
  final Map<String, Object> cleanupFailures;
  final Object? indexCleanupFailure;
}

/// 永久删除素材文件，并收尾衍生登记与图库索引。
Future<SavedFileDeletionResult> deleteGalleryOriginals(
  Iterable<String> paths, {
  required Future<bool> Function(String path) deleteFile,
  required Future<void> Function(List<String> paths) removeFromIndex,
  required bool reconcileMissing,
}) async {
  final deleted = <String>[];
  final missing = <String>[];
  final gone = <String>[];
  final failures = <String, Object>{};
  final cleanupFailures = <String, Object>{};
  for (final path in paths.toSet()) {
    try {
      if (await deleteFile(path)) {
        deleted.add(path);
        gone.add(path);
      } else {
        missing.add(path);
        if (reconcileMissing) gone.add(path);
      }
    } on GalleryImageCleanupException catch (error) {
      deleted.add(path);
      gone.add(path);
      cleanupFailures[path] = error.cause;
      AppLogger.w(
        '删除后清理衍生登记失败: ${error.cause.runtimeType}',
        'GalleryImageLifecycle',
      );
    } on FileSystemException catch (error) {
      failures[path] = error;
      AppLogger.w(
        '删除图库文件失败: ${error.runtimeType}',
        'GalleryImageLifecycle',
      );
    }
  }
  Object? indexCleanupFailure;
  if (gone.isNotEmpty) {
    try {
      await removeFromIndex(gone);
    } on Exception catch (error) {
      indexCleanupFailure = error;
    } on StateError catch (error) {
      indexCleanupFailure = error;
    }
  }
  if (indexCleanupFailure != null) {
    AppLogger.w(
      '删除后更新图库记录失败: ${indexCleanupFailure.runtimeType}',
      'GalleryImageLifecycle',
    );
  }
  return SavedFileDeletionResult(
    deletedPaths: List.unmodifiable(deleted),
    missingPaths: List.unmodifiable(missing),
    failures: Map.unmodifiable(failures),
    cleanupFailures: Map.unmodifiable(cleanupFailures),
    indexCleanupFailure: indexCleanupFailure,
  );
}
