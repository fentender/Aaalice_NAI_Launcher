import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../core/utils/decoded_image_size.dart';
import '../gallery/data/models/gallery/local_image_record.dart';
import '../gallery/data/services/gallery/gallery_path_utils.dart';
import '../generation/providers/generation/generation_models.dart';

/// 选中时保留原始字节。生成记录另带回执，供新建作品沿用原版本。
class CreationMaterial {
  CreationMaterial(
    this.bytes, {
    this.path,
    this.generated,
    this.device = false,
  });

  CreationMaterial.generated(GeneratedImage image)
    : this(image.bytes, path: image.filePath, generated: image);

  final Uint8List bytes;
  final String? path;
  final GeneratedImage? generated;
  final bool device;

  static Future<CreationMaterial> read(
    Uint8List bytes,
    String? path, {
    bool device = false,
  }) async {
    if (await DecodedImageSize.tryRead(bytes) == null) {
      throw const FormatException('Invalid image');
    }
    return CreationMaterial(bytes, path: path, device: device);
  }

  bool matches(CreationMaterial other) =>
      (path != null &&
          other.path != null &&
          galleryFilePathKey(path!) == galleryFilePathKey(other.path!)) ||
      listEquals(bytes, other.bytes);
}

/// 图库按路径分页，只有选中或需要辨别同大小的相册副本时才读取原文件。
class MaterialCandidate {
  MaterialCandidate.file(this.path, this.size, this.time) : image = null;

  MaterialCandidate.local(LocalImageRecord record)
    : this.file(record.path, record.size, record.modifiedAt);

  MaterialCandidate.memory(CreationMaterial material, this.time)
    : image = material,
      path = material.path,
      size = material.bytes.length;

  final CreationMaterial? image;
  final String? path;
  final int size;
  final DateTime time;

  Future<CreationMaterial> resolve() async =>
      image ??
      await CreationMaterial.read(await File(path!).readAsBytes(), path);

  int indexIn(List<CreationMaterial> selected) {
    if (image != null) return selected.indexWhere(image!.matches);
    final key = galleryFilePathKey(path!);
    return selected.indexWhere(
      (e) => e.path != null && galleryFilePathKey(e.path!) == key,
    );
  }

  Future<int> matchCopy(List<CreationMaterial> selected) async {
    try {
      final bytes = await File(path!).readAsBytes();
      return selected.indexWhere((item) => listEquals(item.bytes, bytes));
    } on FileSystemException {
      // 扫描后文件可能已被移走，缩略图和点选各自显示读取失败。
      return -1;
    }
  }
}

List<MaterialCandidate> recentMaterials(
  Iterable<GeneratedImage> history,
  Iterable<LocalImageRecord> library,
  Iterable<MaterialCandidate> used,
) {
  final items = [
    ...used,
    for (final image in history)
      if (image.canUseAsGenerationInput)
        MaterialCandidate.memory(
          CreationMaterial.generated(image),
          image.createdAt,
        ),
    ...library.map(MaterialCandidate.local),
  ]..sort((a, b) => b.time.compareTo(a.time));
  final paths = <String>{};
  final seen = <CreationMaterial>[];
  return items.where((item) {
    final path = item.path;
    if (path != null && !paths.add(galleryFilePathKey(path))) return false;
    final image = item.image;
    if (image != null) {
      if (seen.any(image.matches)) return false;
      seen.add(image);
    }
    return true;
  }).toList();
}
