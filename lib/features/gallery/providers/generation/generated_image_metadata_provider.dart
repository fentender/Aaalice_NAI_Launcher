import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../data/models/gallery/nai_image_metadata.dart';
import '../../data/services/image_metadata_service.dart';
import '../../../generation/providers/generation/generation_models.dart';

part 'generated_image_metadata_provider.g.dart';

/// 解析生成结果自带的元数据
///
/// 电脑生图回执和失败快照优先读取 [GeneratedImage.metadata]，
/// 其他结果从返回的文件读取实际参数。
/// 这里按需解析一次，结果由 [ImageMetadataService] 按内容哈希缓存，
/// family key 走 [GeneratedImage] 的 id 相等语义，保存路径回填时不会重复解析。
@riverpod
Future<NaiImageMetadata?> generatedImageMetadata(
  Ref ref,
  GeneratedImage image,
) async {
  final embedded = image.metadata;
  if (embedded != null) return embedded;
  if (image.bytes.isEmpty) return null;

  return ImageMetadataService().getMetadataFromBytes(image.bytes);
}
