import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/app_localizations.dart';
import '../../generation/providers/image_generation_provider.dart';
import '../../settings/providers/image_save_settings_provider.dart';
import '../data/repositories/gallery_folder_repository.dart';
import '../providers/local_gallery_provider.dart';
import 'generation_result_saver.dart';

/// 生成图的落盘服务及同一张图在图库中的文件关联。
///
/// 与其他保存入口同一套落盘：已在当前图库里就复用原文件，删除历史时也能连带删除它。
class GeneratedImageFileLink {
  const GeneratedImageFileLink._();

  static Future<GenerationResultFile> ensureSaved(
    WidgetRef ref,
    GeneratedImage image,
    AppLocalizations l10n,
  ) async {
    final saver = saverFor(ref);
    final file = await saver.save(requestFor(ref, image));
    if (file == null) throw StateError(l10n.localGallery_saveDirectoryNotSet);
    return file;
  }

  /// 落盘可能晚于宿主组件卸载，所有句柄都在第一个 await 之前取得。
  static GenerationResultSaver saverFor(WidgetRef ref) {
    final generation = ref.read(imageGenerationNotifierProvider.notifier);
    final gallery = ref.read(localGalleryNotifierProvider.notifier);
    return GenerationResultSaver(
      resolveGalleryRootPath: GalleryFolderRepository.instance.getRootPath,
      naming: ref.read(imageSaveSettingsNotifierProvider).naming,
      systemGallery: ref.read(systemGalleryPublisherProvider),
      recordSavedPath: generation.updateImageFilePath,
      addGalleryImages: gallery.addNewlySavedImages,
    );
  }

  static GenerationResultSaveRequest requestFor(
    WidgetRef ref,
    GeneratedImage image,
  ) => GenerationResultSaveRequest.fromImage(latest(ref, image));

  /// 结果卡片构建后，自动保存可能已为同一个结果补记路径。
  static GeneratedImage latest(WidgetRef ref, GeneratedImage image) =>
      ref.read(imageGenerationNotifierProvider).findImageById(image.id) ??
      image;
}
