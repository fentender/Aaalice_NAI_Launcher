import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../mobile/core/services/android_media_store_service.dart';
import '../../../core/utils/app_logger.dart';
import '../../../shared/utils/localization_extension.dart';
import '../../../features/creation/application/image_workflow_controller.dart';
import '../../../features/prompt/providers/reverse_prompt_provider.dart';
import '../../routing/app_routes.dart';
import '../../../features/library/screens/mosaic/mosaic_editor_launcher.dart';
import '../../../desktop/presentation/screens/dlss/dlss_enhancement_panel.dart';
import '../../../features/settings/screens/watermark/watermark_editor_launcher.dart';
import '../../../desktop/presentation/utils/krita_send_helper.dart';
import '../../../design_system/feedback/app_toast.dart';
import '../../../features/prompt/domain/studio_draft.dart';
import '../../../features/library/data/models/gallery/nai_image_metadata.dart';
import '../../../features/library/data/services/image_metadata_service.dart';
import '../../../features/library/data/services/metadata/comfy_generation_metadata.dart';
import '../../../features/library/data/services/metadata/local_generation_metadata.dart';
import '../../../features/library/utils/local_gallery_metadata_resolver.dart';
import '../../../features/library/widgets/gallery/local_image_context_menu.dart';
import '../../../features/library/presentation/image_metadata_import_workflow.dart';
import '../../../infrastructure/gateway/local_image_api.dart';
import '../../../features/generation/services/generation_prompt_transfer_service.dart';
import 'image_workflow_launcher.dart';

/// Dispatches the reusable "send image to..." actions shared by image menus.
class ImageSendActionDispatcher {
  const ImageSendActionDispatcher._();

  static Future<void> handle({
    required BuildContext context,
    required WidgetRef ref,
    required LocalImageContextAction action,
    required String fileName,
    required Future<Uint8List> Function() loadBytes,
    NaiImageMetadata? indexedMetadata,
    VoidCallback? onSent,
  }) async {
    try {
      final bytes = await loadBytes();
      if (!context.mounted) return;

      switch (action) {
        case LocalImageContextAction.addToAgent:
        case LocalImageContextAction.moveToCategory:
        case LocalImageContextAction.addToAlbum:
        case LocalImageContextAction.removeFromAlbum:
          return;
        case LocalImageContextAction.sendToTextToImage:
          await _sendPrompts(context, ref, bytes, indexedMetadata, onSent);
        case LocalImageContextAction.importMetadata:
          await _importMetadata(context, ref, bytes);
        case LocalImageContextAction.sendToImg2Img:
          ref
              .read(imageWorkflowControllerProvider.notifier)
              .useForImageToImage(bytes);
          context.go(AppRoutes.home);
          AppToast.success(
            context,
            context.l10n.localGallery_sentToImageToImage,
          );
        case LocalImageContextAction.sendToReversePrompt:
          await ref
              .read(reversePromptProvider.notifier)
              .addImage(bytes, name: fileName);
          if (!context.mounted) return;
          context.go(AppRoutes.home);
          AppToast.success(
            context,
            context.l10n.localGallery_sentToReversePrompt,
          );
        case LocalImageContextAction.sendToKrita:
          await KritaSendHelper.sendImageBytes(
            context,
            ref,
            bytes,
            name: fileName,
          );
        case LocalImageContextAction.upscale:
          await ImageWorkflowLauncher.openUpscale(ref, bytes);
        case LocalImageContextAction.dlssEnhance:
          await showDlssEnhancement(context, bytes);
        case LocalImageContextAction.createWatermark:
          await WatermarkEditorLauncher.open(
            context: context,
            sourceBytes: bytes,
            sourceFileName: fileName,
          );
        case LocalImageContextAction.createMosaic:
          await MosaicEditorLauncher.open(
            context: context,
            sourceBytes: bytes,
            sourceFileName: fileName,
          );
        case LocalImageContextAction.saveToSystemGallery:
          await _saveToSystemGallery(context, bytes, fileName);
        case LocalImageContextAction.copyPrompt:
        case LocalImageContextAction.copySeed:
        case LocalImageContextAction.saveAsScheme:
        case LocalImageContextAction.showInFolder:
        case LocalImageContextAction.delete:
          return;
      }
    } on LockedTermsException {
      if (context.mounted) {
        AppToast.warning(context, context.l10n.studio_protected);
      }
    } catch (error, stackTrace) {
      AppLogger.e(
        'Image send action failed',
        error,
        stackTrace,
        'ImageSendAction',
      );
      if (context.mounted) {
        AppToast.error(context, context.l10n.localGallery_sendFailed('$error'));
      }
    }
  }

  static Future<void> _sendPrompts(
    BuildContext context,
    WidgetRef ref,
    Uint8List bytes,
    NaiImageMetadata? indexedMetadata,
    VoidCallback? onSent,
  ) async {
    final receipt = _readReceipt(bytes);
    final metadata = receipt != null
        ? ComfyGenerationMetadata.fromReceipt(receipt)
        : await ImageMetadataService().getMetadataFromBytes(bytes) ??
              indexedMetadata;
    if (!context.mounted) return;
    if (!hasGalleryMainPrompt(metadata)) {
      AppToast.warning(context, context.l10n.metadataImport_noDataFound);
      return;
    }
    final record = metadata!;
    final kept = ref
        .read(generationPromptTransferServiceProvider)
        .replaceImagePrompts(
          positive: receipt != null ? record.prompt : record.mainPrompt,
          negative: receipt != null
              ? record.negativePrompt
              : record.mainNegativePrompt,
          resolved: receipt != null,
        );
    onSent?.call();
    context.go(AppRoutes.generation);
    AppToast.success(
      context,
      kept == 0
          ? context.l10n.localGallery_promptsSent
          : context.l10n.gallery_keepTerms(kept),
    );
  }

  static LocalGenerationReceipt? _readReceipt(Uint8List bytes) {
    try {
      return LocalGenerationMetadata.read(bytes);
    } on FormatException catch (error) {
      AppLogger.w('无法读取电脑生图回执：${error.message}', 'ImageSendAction');
      return null;
    }
  }

  static Future<void> _saveToSystemGallery(
    BuildContext context,
    Uint8List bytes,
    String fileName,
  ) async {
    try {
      await AndroidMediaStoreService.saveImage(
        bytes: bytes,
        fileName: fileName,
      );
      if (context.mounted) {
        AppToast.success(context, context.l10n.image_savedToSystemGallery);
      }
    } catch (error, stackTrace) {
      AppLogger.e(
        'Failed to export image to system gallery',
        error,
        stackTrace,
        'ImageSendAction',
      );
      if (context.mounted) {
        AppToast.error(
          context,
          context.l10n.localGallery_saveToSystemGalleryFailed('$error'),
        );
      }
    }
  }

  static Future<void> _importMetadata(
    BuildContext context,
    WidgetRef ref,
    Uint8List bytes,
  ) {
    return ImageMetadataImportWorkflow.shared.run(
      context: context,
      read: ref.read,
      bytes: bytes,
    );
  }
}
