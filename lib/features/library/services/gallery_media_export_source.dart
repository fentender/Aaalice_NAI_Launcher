import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/utils/media_mime_type.dart';
import '../cache/online_gallery_image_cache_manager.dart';
import '../data/models/online_gallery/gallery_item.dart';

typedef GalleryMediaExportSource = ({
  File file,
  String fileName,
  String extension,
  String mimeType,
});

String galleryMediaExportUrl(GalleryMedia media, {required bool allowFallback}) {
  if (media.capability.isVideo) return media.capability.videoUrl;
  if (media.downloadUrl.isNotEmpty || !allowFallback) return media.downloadUrl;
  return media.displayUrl.isNotEmpty ? media.displayUrl : media.previewUrl;
}

/// 单张、批量和编辑导入使用同一个缓存文件及其媒体格式。
Future<GalleryMediaExportSource> readGalleryMediaExportSource(
  GalleryItem item,
  GalleryMedia media,
  String url, {
  int? position,
}) async {
  final extension = _exportExtension(media, url);
  final file = await OnlineGalleryImageCacheManager.instance.getSingleFile(
    url,
    key: onlineGalleryImageCacheKeyForUrl(url),
    headers: onlineGalleryImageHeadersForUrl(url),
  );
  final workId = _fileNameComponent(item.sourceWorkId);
  final mediaId = position == null
      ? _fileNameComponent(media.id)
      : 'p${position.toString().padLeft(2, '0')}';
  return (
    file: file,
    fileName: '${item.sourceId.key}_${workId}_$mediaId.$extension',
    extension: extension,
    mimeType: mediaMimeTypeForExtension(
      extension,
      fallback: extension == 'bin' && media.capability.isVideo
          ? 'video/*'
          : 'application/octet-stream',
    ),
  );
}

String _fileNameComponent(String value) =>
    value.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');

String _exportExtension(GalleryMedia media, String url) {
  String normalize(String value) =>
      value.trim().toLowerCase().replaceFirst(RegExp(r'^\.'), '');
  final urlExtension = normalize(p.extension(Uri.parse(url).path));
  final declared = normalize(media.extension ?? urlExtension);
  if (media.capability.isVideo) {
    for (final candidate in [urlExtension, declared]) {
      if (mediaMimeTypeForExtension(candidate).startsWith('video/')) {
        return candidate;
      }
    }
    return switch (media.mimeType?.split(';').first.trim().toLowerCase()) {
      'video/mp4' => 'mp4',
      'video/webm' => 'webm',
      'video/quicktime' => 'mov',
      'video/x-matroska' => 'mkv',
      _ => 'bin',
    };
  }
  return RegExp(r'^[a-z0-9]{1,10}$').hasMatch(declared) ? declared : 'webp';
}
