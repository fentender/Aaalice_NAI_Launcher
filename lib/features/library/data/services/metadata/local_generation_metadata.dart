import 'dart:convert';
import 'dart:typed_data';

import '../../../../../infrastructure/gateway/local_image_api.dart';
import 'image_metadata_container_codec.dart';

/// 电脑作品使用独立的 PNG 文本字段保存生成回执。
abstract final class LocalGenerationMetadata {
  static const keyword = 'TheWorld-Generation';

  static Uint8List embed(Uint8List bytes, LocalGenerationReceipt receipt) {
    if (!ImageMetadataContainerCodec.isPngHeader(bytes)) return bytes;
    return ImageMetadataContainerCodec.embedTextChunkOnly(
      bytes,
      keyword,
      jsonEncode(receipt.toJson()),
    );
  }

  static LocalGenerationReceipt? read(Uint8List bytes) {
    final raw = ImageMetadataContainerCodec.extractPngTextData(bytes)[keyword];
    if (raw == null) return null;
    return decode(raw);
  }

  static LocalGenerationReceipt decode(String raw) {
    final data = jsonDecode(raw);
    if (data is! Map<String, dynamic> ||
        ((data['model_id'] is! String || data['operation'] is! String) &&
            data['workflow'] is! String) ||
        data['inputs'] is! Map ||
        data['output_names'] is! Map) {
      throw const FormatException('Invalid TheWorld generation metadata');
    }
    try {
      return LocalGenerationReceipt.fromJson(data);
    } on TypeError {
      throw const FormatException('Invalid TheWorld generation fields');
    }
  }
}
