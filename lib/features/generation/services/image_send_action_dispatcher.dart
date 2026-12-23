import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../mobile/core/services/android_media_store_service.dart';
import '../../../core/utils/app_logger.dart';
import '../../../shared/utils/localization_extension.dart';
import '../../prompt/providers/reverse_prompt_provider.dart';
import '../../../shared/router/app_routes.dart';
import '../../gallery/screens/mosaic/mosaic_editor_launcher.dart';
import '../../../desktop/presentation/screens/dlss/dlss_enhancement_panel.dart';
import '../../settings/screens/watermark/watermark_editor_launcher.dart';
import '../../../desktop/presentation/utils/krita_send_helper.dart';
import '../../../shared/widgets/common/app_toast.dart';
import '../../artwork/studio_draft.dart';
import '../../gallery/data/models/gallery/nai_image_metadata.dart';
import '../../gallery/data/services/image_metadata_service.dart';
import '../../gallery/data/services/metadata/comfy_generation_metadata.dart';
import '../../gallery/data/services/metadata/local_generation_metadata.dart';
import '../../gallery/utils/local_gallery_metadata_resolver.dart';
import '../../gallery/widgets/gallery/local_image_context_menu.dart';
import '../../gallery/services/image_metadata_import_workflow.dart';
import '../data/datasources/remote/local_image_api.dart';
import 'generation_prompt_transfer_service.dart';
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
          await _sendPrompts(context, ref, bytes, indexedMetadata);
        case LocalImageContextAction.importMetadata:
          await _importMetadata(context, ref, bytes);
        case LocalImageContextAction.sendToImg2Img:
          ImageWorkflowLauncher.openImageToImage(ref, bytes);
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
    ref
        .read(generationPromptTransferServiceProvider)
        .replaceImagePrompts(
          positive: receipt != null ? record.prompt : record.mainPrompt,
          negative: receipt != null
              ? record.negativePrompt
              : record.mainNegativePrompt,
          resolved: receipt != null,
        );
    context.go(AppRoutes.generation);
    AppToast.success(context, context.l10n.localGallery_promptsSent);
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
