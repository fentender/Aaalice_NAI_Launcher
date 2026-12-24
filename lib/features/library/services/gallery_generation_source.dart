import 'dart:io';

import '../../../core/utils/decoded_image_size.dart';
import '../../../infrastructure/gateway/local_image_api.dart';
import '../../generation/providers/generation/generation_models.dart';
import '../data/services/gallery/gallery_path_utils.dart';
import '../data/services/image_metadata_service.dart';
import '../data/services/metadata/local_generation_metadata.dart';
import '../database/datasources/gallery_data_source.dart';

String galleryReceiptModelId(LocalGenerationReceipt receipt) =>
    receipt.modelId ??
    receipt.canvas?.model ??
    (receipt.workflow != null ? '#${receipt.workflow}' : receipt.operation ?? '');

/// 从现有图库索引寻找候选文件，再以生成回执核实归属。
Future<List<GalleryImageRecord>> findGalleryModelOutputs(
  GalleryDataSource gallery,
  String modelId, {
  required Iterable<GeneratedImage> recent,
}) async {
  final ids = await gallery.advancedSearch(
    hasGeneration: true,
    model: modelId,
    limit: -1,
  );
  final metadata = await gallery.getMetadataByImageIds(ids);
  final paths = {
    for (final item in recent)
      if (item.filePath case final path?) galleryFilePathKey(path),
  };
  final records = await gallery.getImagesByIds([
    for (final id in ids)
      if (metadata[id]?.software == 'ComfyUI' && metadata[id]?.model == modelId)
        id,
  ]);
  final outputs = <GalleryImageRecord>[];
  for (final record in records) {
    if (paths.contains(galleryFilePathKey(record.filePath))) continue;
    try {
      final receipt = LocalGenerationMetadata.read(
        await File(record.filePath).readAsBytes(),
      );
      if (receipt != null && galleryReceiptModelId(receipt) == modelId) {
        outputs.add(record);
      }
    } on FileSystemException {
      // 扫描后已移动或删除的文件不再属于展厅候选。
    } on FormatException {
      // 回执损坏时无法确认电脑模型归属。
    }
  }
  return outputs;
}

Future<GeneratedImage> readGalleryArtwork(GalleryImageRecord entry) async {
  final bytes = await File(entry.filePath).readAsBytes();
  final receipt = LocalGenerationMetadata.read(bytes);
  final metadata = await ImageMetadataService.instance.getMetadataFromBytes(
    bytes,
  );
  final size = await DecodedImageSize.tryRead(bytes);
  if (size == null) throw const FormatException('Invalid image');
  return GeneratedImage(
    id: 'gallery-${entry.id}',
    bytes: bytes,
    width: size.$1,
    height: size.$2,
    createdAt: entry.createdAt,
    filePath: entry.filePath,
    metadata: metadata,
    computerReceipt: receipt,
  );
}
