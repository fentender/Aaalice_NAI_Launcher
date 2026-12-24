import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../../infrastructure/storage/local_storage_service.dart';
import '../../../shared/utils/localization_extension.dart';
import '../data/services/gallery/gallery_image_file_deleter.dart';
import '../providers/local_gallery_provider.dart';
import '../../../design_system/feedback/app_toast.dart';
import '../services/gallery_image_lifecycle.dart';

enum GalleryImageDeleteResult {
  deleted,
  cancelled,
  failed,
  alreadyMissing;

  bool get fileIsGone => this == deleted || this == alreadyMissing;
}

Future<List<GalleryImageDeleteResult>> deleteConfirmedGalleryImages(
  WidgetRef ref,
  List<String> paths,
) async {
  final context = ref.context;
  final l10n = context.l10n;
  final gallery = ref.read(localGalleryNotifierProvider.notifier);
  final deleter = GalleryImageFileDeleter(
    ref.read(localStorageServiceProvider),
  );
  final deletion = await deleteGalleryOriginals(
    paths,
    deleteFile: deleter.delete,
    removeFromIndex: gallery.removeDeletedImages,
    reconcileMissing: true,
  );
  final deleted = deletion.deletedPaths.toSet();
  final results = [
    for (final path in paths)
      if (deletion.failures.containsKey(path))
        GalleryImageDeleteResult.failed
      else if (deleted.remove(path))
        GalleryImageDeleteResult.deleted
      else
        GalleryImageDeleteResult.alreadyMissing,
  ];
  final failures = [
    for (final MapEntry(key: path, value: error) in deletion.failures.entries)
      '${p.basename(path)}: ${error is PathAccessException ? l10n.localGallery_errorPermissionDenied : l10n.localGallery_unknownError}',
  ];
  final cleanupErrors = [
    for (final path in deletion.cleanupFailures.keys)
      '${p.basename(path)}: ${l10n.localGallery_deleteRegistryCleanupFailed}',
    if (deletion.indexCleanupFailure != null)
      l10n.localGallery_deleteIndexCleanupFailed,
  ];
  if (context.mounted) {
    _showDeletionResult(context, results, failures, cleanupErrors);
  }
  return results;
}

void _showDeletionResult(
  BuildContext context,
  List<GalleryImageDeleteResult> results,
  List<String> failures,
  List<String> cleanupErrors,
) {
  final l10n = context.l10n;
  final count = results
      .where((r) => r == GalleryImageDeleteResult.deleted)
      .length;
  final messages = [
    if (count > 0 && cleanupErrors.isEmpty)
      results.length == 1
          ? l10n.localGallery_imageDeleted
          : l10n.localGallery_deletedImages(count),
    if (results.contains(GalleryImageDeleteResult.alreadyMissing))
      l10n.localGallery_imageFileMissing,
    if (failures.isNotEmpty)
      l10n.localGallery_deleteFailed(failures.join('\n')),
    if (cleanupErrors.isNotEmpty)
      l10n.localGallery_deleteCleanupFailed(cleanupErrors.join('\n')),
  ];
  final message = messages.join('\n');
  if (failures.isNotEmpty || cleanupErrors.isNotEmpty) {
    AppToast.error(context, message);
  } else if (results.contains(GalleryImageDeleteResult.alreadyMissing)) {
    AppToast.info(context, message);
  } else {
    AppToast.success(context, message);
  }
}
