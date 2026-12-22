import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../mobile/core/services/android_media_store_service.dart';
import '../../../core/utils/app_logger.dart';
import '../../../shared/utils/localization_extension.dart';
import '../utils/nai_resolution_adapter.dart';
import '../../gallery/data/models/gallery/nai_image_metadata.dart';
import '../data/models/image/image_params.dart';
import '../../gallery/data/services/image_metadata_service.dart';
import '../../prompt/providers/fixed_tags_provider.dart';
import '../providers/image_generation_provider.dart';
import '../../prompt/providers/reverse_prompt_provider.dart';
import '../../../shared/router/app_routes.dart';
import '../../gallery/screens/mosaic/mosaic_editor_launcher.dart';
import '../../../desktop/presentation/screens/dlss/dlss_enhancement_panel.dart';
import '../../settings/screens/watermark/watermark_editor_launcher.dart';
import '../../prompt/utils/fixed_tag_metadata_matcher.dart';
import '../../../desktop/presentation/utils/krita_send_helper.dart';
import '../../gallery/utils/local_gallery_reference_factory.dart';
import '../utils/precise_ref_library_import_helper.dart';
import '../../../shared/widgets/common/app_toast.dart';
import '../widgets/common/precise_reference_type_dialog.dart';
import '../../gallery/widgets/discord_share/discord_share_dialog.dart';
import '../../gallery/widgets/gallery/local_image_context_menu.dart';
import '../../gallery/services/image_metadata_import_workflow.dart';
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
        case LocalImageContextAction.sendToStyleTransfer:
          _sendToStyleTransfer(context, ref, bytes, fileName);
        case LocalImageContextAction.sendToPreciseReference:
          await _sendToPreciseReference(context, ref, bytes);
        case LocalImageContextAction.saveToPreciseRefLibrary:
          await saveBytesToPreciseRefLibrary(
            ref,
            context,
            bytes,
            suggestedName: _baseName(fileName),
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
        case LocalImageContextAction.shareToDiscord:
          await _shareToDiscord(context, ref, bytes, fileName);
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

  static void _sendToStyleTransfer(
    BuildContext context,
    WidgetRef ref,
    Uint8List bytes,
    String fileName,
  ) {
    const maxCount = 16;
    final currentCount = ref
        .read(generationParamsNotifierProvider)
        .vibeReferencesV4
        .length;
    if (currentCount >= maxCount) {
      AppToast.warning(
        context,
        context.l10n.toast_styleReferenceLimit(maxCount),
      );
      return;
    }
    ref
        .read(generationParamsNotifierProvider.notifier)
        .addVibeReference(
          LocalGalleryReferenceFactory.createRawStyleReference(
            fileName: fileName,
            imageBytes: bytes,
          ),
        );
    context.go(AppRoutes.home);
    AppToast.success(
      context,
      currentCount == 0
          ? context.l10n.drop_addedToVibe
          : context.l10n.toast_appendedStyleReferences(1),
    );
  }

  static Future<void> _sendToPreciseReference(
    BuildContext context,
    WidgetRef ref,
    Uint8List bytes,
  ) async {
    final selectedType = await PreciseReferenceTypeDialog.show(
      context,
      outfit: ref
          .read(generationParamsNotifierProvider)
          .capabilities
          .preciseReference
          .supportsOutfit,
    );
    if (selectedType == null || !context.mounted) return;
    unawaited(
      ref
          .read(generationParamsNotifierProvider.notifier)
          .addPreciseReferenceFromImage(
            bytes,
            type: selectedType,
            strength: 1.0,
            fidelity: 1.0,
          ),
    );
    context.go(AppRoutes.home);
    AppToast.success(context, context.l10n.drop_addedToCharacterRef);
  }

  static Future<void> _shareToDiscord(
    BuildContext context,
    WidgetRef ref,
    Uint8List bytes,
    String fileName,
  ) async {
    NaiImageMetadata? metadata;
    try {
      metadata = await ImageMetadataService().getMetadataFromBytes(bytes);
      if (metadata != null) {
        final fixedTags = ref.read(fixedTagsNotifierProvider);
        metadata = matchMetadataFixedTags(
          metadata: metadata,
          positiveEntries: fixedTags.positiveEntries,
          negativeEntries: fixedTags.negativeEntries,
        );
      }
    } catch (error) {
      AppLogger.w(
        'Could not read image metadata for Discord sharing: $error',
        'ImageSendAction',
      );
    }
    if (!context.mounted) return;
    final dimensions = NaiResolutionAdapter.readImageSize(bytes);
    await DiscordShareDialog.show(
      context,
      imageBytes: bytes,
      fileName: fileName,
      metadata: metadata,
      width: dimensions?.$1,
      height: dimensions?.$2,
    );
  }

  static String _baseName(String fileName) {
    final normalized = fileName.split(RegExp(r'[/\\]')).last;
    final dot = normalized.lastIndexOf('.');
    return dot > 0 ? normalized.substring(0, dot) : normalized;
  }
}
