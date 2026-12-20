import 'dart:convert';
import 'dart:typed_data';

import '../../datasources/remote/local_image_api.dart';
import 'image_metadata_container_codec.dart';

/// 电脑作品使用独立的 PNG 文本字段保存生成回执。
abstract final class LocalGenerationMetadata {
  static const _keyword = 'TheWorld-Generation';

  static Uint8List embed(Uint8List bytes, LocalGenerationReceipt receipt) {
    if (!ImageMetadataContainerCodec.isPngHeader(bytes)) return bytes;
    return ImageMetadataContainerCodec.embedTextChunkOnly(
      bytes,
      _keyword,
      jsonEncode(receipt.toJson()),
    );
  }

  static LocalGenerationReceipt? read(Uint8List bytes) {
    final raw = ImageMetadataContainerCodec.extractPngTextData(bytes)[_keyword];
    if (raw == null) return null;
    final data = jsonDecode(raw);
    if (data is! Map<String, dynamic> ||
        data['workflow'] is! String ||
        data['inputs'] is! Map ||
        data['output_names'] is! Map) {
      throw const FormatException('Invalid TheWorld generation metadata');
    }
    return LocalGenerationReceipt.fromJson(data);
  }
}
