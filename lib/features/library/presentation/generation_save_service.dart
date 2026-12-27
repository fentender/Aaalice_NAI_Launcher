import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/image_save_as_service.dart';
import '../../../core/services/system_gallery_publisher.dart';
import '../../../shared/utils/localization_extension.dart';
import '../../generation/providers/image_generation_provider.dart';
import '../../settings/providers/image_save_settings_provider.dart';
import '../providers/local_gallery_provider.dart';
import 'image_save_as_workflow.dart';
import '../../generation/utils/asset_protection_guard.dart';
import '../../../design_system/feedback/app_toast.dart';
import '../widgets/common/gallery_save_feedback.dart';
import '../widgets/image_detail/image_detail_data.dart';
import '../services/generation_result_saver.dart';
import '../services/generated_image_file_link.dart';

/// 生成页各保存入口的界面流程：卡片、批量与详情页共用同一套落盘与提示。
class GenerationSaveService {
  GenerationSaveService._();

  /// 另存为只导出副本：不写图库、不改记路径，字节与保存到图库的结果一致。
  static ImageSaveAsSource saveAsSourceFor(
    WidgetRef ref,
    GeneratedImage image,
  ) {
    final latest = GeneratedImageFileLink.latest(ref, image);
    return ImageSaveAsSource(
      bytes: latest.bytes,
      filePath: latest.filePath,
      metadata: latest.metadata,
      preserveOriginalBytes: latest.preserveOriginalBytesOnSave,
      createdAt: latest.createdAt,
      imageId: latest.id,
      fileNameSuffix: latest.fileNameSuffix,
    );
  }

  static Future<void> saveImageAs(
    BuildContext context,
    WidgetRef ref,
    GeneratedImage image,
  ) async {
    final generation = ref.read(imageGenerationNotifierProvider.notifier);
    final saved = await ImageSaveAsWorkflow.saveOne(
      context,
      saveAsSourceFor(ref, image),
      naming: ref.read(imageSaveSettingsNotifierProvider).naming,
      preventOverwrite: AssetProtectionGuard.shouldPreventOverwrite(ref),
    );
    if (saved) await generation.manageTemporaryImages(exported: {image.id});
  }

  /// 全部成功才返回 true；取消选择文件夹也返回 false。
  static Future<bool> saveImagesAsToFolder(
    BuildContext context,
    WidgetRef ref,
    List<GeneratedImage> images,
  ) async {
    final sources = [for (final image in images) saveAsSourceFor(ref, image)];
    final generation = ref.read(imageGenerationNotifierProvider.notifier);
    final result = await ImageSaveAsWorkflow.saveAllToFolder(
      context,
      sources,
      naming: ref.read(imageSaveSettingsNotifierProvider).naming,
    );
    if (result == null) return false;
    await generation.manageTemporaryImages(
      exported: {for (final source in result.succeeded) source.imageId!},
    );
    return result.failures.isEmpty;
  }

  static Future<void> saveImageAsFromDetail(
    BuildContext context,
    WidgetRef ref,
    ImageDetailData image,
  ) async {
    if (!image.showSaveAsButton) return;
    final generated = ref
        .read(imageGenerationNotifierProvider)
        .findImageById(image.identifier);
    final generation = ref.read(imageGenerationNotifierProvider.notifier);
    final saved = await ImageSaveAsWorkflow.saveOne(
      context,
      ImageSaveAsSource.deferred(
        loadBytes: image.getImageBytes,
        filePath: image.fileInfo?.path ?? generated?.filePath,
        metadata: image.metadata,
        preserveOriginalBytes: image.preserveOriginalBytesOnSave,
        createdAt: generated?.createdAt,
        imageId: generated?.id,
        fileNameSuffix: generated?.fileNameSuffix ?? image.fileNameSuffix,
      ),
      naming: ref.read(imageSaveSettingsNotifierProvider).naming,
      preventOverwrite: AssetProtectionGuard.shouldPreventOverwrite(ref),
    );
    if (saved && generated != null) {
      await generation.manageTemporaryImages(exported: {generated.id});
    }
  }

  static Future<void> saveImageFromDetail(
    BuildContext context,
    WidgetRef ref,
    ImageDetailData image,
  ) async {
    final saver = GeneratedImageFileLink.saverFor(ref);
    final generated = ref
        .read(imageGenerationNotifierProvider)
        .findImageById(image.identifier);
    await _saveWithFeedback(
      context,
      saver,
      () async => [
        await GenerationResultSaveRequest.fromDetail(
          image,
          savedPath: generated?.filePath,
          createdAt: generated?.createdAt,
        ),
      ],
    );
  }

  /// 卡片与批量保存共用；全部成功才返回 true。
  static Future<bool> saveImages(
    BuildContext context,
    WidgetRef ref,
    List<GeneratedImage> images,
  ) async {
    if (images.isEmpty) return false;
    final saver = GeneratedImageFileLink.saverFor(ref);
    final requests = [
      for (final image in images) GeneratedImageFileLink.requestFor(ref, image),
    ];
    return _saveWithFeedback(context, saver, () async => requests);
  }

  static Future<void> exportToSystemGallery(
    WidgetRef ref,
    GeneratedImage image,
  ) async {
    final context = ref.context;
    final generation = ref.read(imageGenerationNotifierProvider.notifier);
    try {
      await ImageSaveAsService.exportToSystemGallery(
        saveAsSourceFor(ref, image),
        naming: ref.read(imageSaveSettingsNotifierProvider).naming,
      );
      await generation.manageTemporaryImages(exported: {image.id});
      if (context.mounted) {
        AppToast.success(context, context.l10n.image_savedToSystemGallery);
      }
    } catch (error) {
      if (context.mounted) {
        AppToast.error(
          context,
          context.l10n.localGallery_saveToSystemGalleryFailed('$error'),
        );
      }
    }
  }

  static Future<bool> toggleFavorite(
    WidgetRef ref,
    GeneratedImage image,
  ) async {
    final context = ref.context;
    final gallery = ref.read(localGalleryNotifierProvider.notifier);
    final linked = await GeneratedImageFileLink.ensureSaved(
      ref,
      image,
      context.l10n,
    );
    final added = await gallery.changeFavorite(linked.path);
    if (context.mounted) {
      AppToast.success(
        context,
        added ? context.l10n.toast_favorited : context.l10n.toast_unfavorited,
      );
      showSystemGalleryFailure(context, linked);
    }
    return added;
  }

  static Future<bool> _saveWithFeedback(
    BuildContext context,
    GenerationResultSaver saver,
    Future<List<GenerationResultSaveRequest>> Function() buildRequests,
  ) async {
    final GenerationResultSaveReport? report;
    try {
      report = await saver.saveAll(await buildRequests());
    } catch (e) {
      if (context.mounted) _showFailure(context, e);
      return false;
    }
    if (context.mounted) showSaveReport(context, report);
    return report?.isComplete ?? false;
  }

  /// 只在本次新写入文件时提示；复用已有文件时不打扰。
  static void showNewlySavedFeedback(
    BuildContext context,
    GenerationResultFile file,
  ) {
    if (file is! GenerationResultNewlySaved) return;
    showGallerySaveFeedback(
      context,
      file.systemGalleryOutcome,
      appGalleryMessage: context.l10n.image_imageSaved(file.rootPath),
    );
  }

  /// 调用方已有自己的成功提示时，只补报新文件没能进系统相册。
  static void showSystemGalleryFailure(
    BuildContext context,
    GenerationResultFile file,
  ) {
    if (file case GenerationResultNewlySaved(
      systemGalleryOutcome: SystemGalleryPublishFailed(),
    )) {
      AppToast.warning(context, context.l10n.image_savedAppOnly);
    }
  }

  /// [report] 为 null 表示图库根目录未设置，什么都没保存。
  static void showSaveReport(
    BuildContext context,
    GenerationResultSaveReport? report,
  ) {
    final l10n = context.l10n;
    if (report == null) {
      AppToast.error(context, l10n.toast_saveDirNotSet);
      return;
    }
    if (report.failures case [final failure, ...]) {
      _showFailure(context, failure.error);
      return;
    }
    final appGalleryMessage = l10n.image_imageSaved(report.rootPath);
    final outcome = report.systemGalleryOutcome;
    if (outcome == null) {
      AppToast.success(context, appGalleryMessage);
      return;
    }
    showGallerySaveFeedback(
      context,
      outcome,
      appGalleryMessage: appGalleryMessage,
    );
  }

  static void _showFailure(BuildContext context, Object error) {
    AppToast.error(context, context.l10n.image_saveFailed(error.toString()));
  }
}
