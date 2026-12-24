import '../../../core/utils/app_logger.dart';
import '../../artwork/studio_draft.dart';
import '../../prompt/schemes/prompt_scheme_source.dart';
import '../data/models/gallery/local_image_record.dart';
import '../data/models/gallery/nai_image_metadata.dart';
import '../data/models/gallery/nai_prompt_export_codec.dart';
import '../data/services/image_metadata_service.dart';

bool hasGalleryPositivePrompt(NaiImageMetadata? metadata) {
  if (metadata == null) return false;
  return metadata.prompt.trim().isNotEmpty ||
      Iterable<int>.generate(NaiPromptExportCodec.characterCount(metadata)).any(
        (index) => NaiPromptExportCodec.characterPositive(metadata, index).isNotEmpty,
      );
}

bool hasGallerySchemePrompt(NaiImageMetadata? metadata) =>
    metadata != null && hasSchemePrompt(StudioDraft.record(null, metadata));

bool hasGalleryMainPrompt(NaiImageMetadata? metadata) =>
    metadata != null &&
    (metadata.prompt.trim().isNotEmpty ||
        metadata.negativePrompt.trim().isNotEmpty);

typedef LocalGalleryMetadataLoader =
    Future<NaiImageMetadata?> Function(String path);

Future<NaiImageMetadata?> resolveLocalGalleryMetadata(
  LocalImageRecord record, {
  LocalGalleryMetadataLoader? loadFromFile,
}) async {
  try {
    final parsed = await (loadFromFile ?? _loadMetadataFromFile)(record.path);
    if (parsed?.hasData == true) {
      return parsed!.upgradeFromRawJsonIfNeeded();
    }
  } catch (error) {
    AppLogger.w(
      'Failed to refresh local gallery metadata for ${record.path}: $error',
      'LocalGalleryMetadata',
    );
  }

  final indexed = record.metadata?.upgradeFromRawJsonIfNeeded();
  return indexed?.hasData == true ? indexed : null;
}

Future<NaiImageMetadata?> _loadMetadataFromFile(String path) {
  return ImageMetadataService().getMetadataImmediate(path);
}
