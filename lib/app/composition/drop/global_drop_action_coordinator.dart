import '../drag/card_drop_reader.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:super_drag_and_drop/super_drag_and_drop.dart';

import '../../../core/utils/app_logger.dart';
import '../../../shared/utils/localization_extension.dart';
import '../../../features/library/data/models/gallery/nai_image_metadata.dart';
import '../../../features/queue/data/models/queue/replication_task.dart';
import '../../../features/library/data/services/image_metadata_service.dart';
import '../../../l10n/app_localizations.dart';
import '../../../features/creation/application/image_workflow_controller.dart';
import '../../../features/queue/providers/replication_queue_provider.dart';
import '../../../features/queue/widgets/queue/enqueue_result_toast.dart';
import '../../../features/prompt/providers/reverse_prompt_provider.dart';
import '../../routing/app_routes.dart';
import '../../../features/library/presentation/image_metadata_import_workflow.dart';
import '../../../design_system/feedback/app_toast.dart';
import '../../../features/library/services/dropped_image_inspector.dart';
import 'image_destination_dialog.dart';
import '../../../features/prompt/widgets/drop/tag_library_drop_handler.dart';

bool imageDestinationRequiresOriginalBytes(ImageDestination destination) {
  return switch (destination) {
    ImageDestination.img2img ||
    ImageDestination.reversePrompt ||
    ImageDestination.vibeTransfer ||
    ImageDestination.vibeTransferRaw ||
    ImageDestination.characterReference => true,
    ImageDestination.vibeTransferReuse ||
    ImageDestination.saveToVibeLibrary ||
    ImageDestination.extractMetadata ||
    ImageDestination.addToQueue => false,
  };
}

class GlobalDropActionCoordinator {
  GlobalDropActionCoordinator({
    required this.context,
    required this.ref,
    DroppedImageInspector? inspector,
    this.openGenerationAfterAction = false,
    this.respectCurrentRouteDropTarget = true,
  }) : _inspector = inspector ?? ref.read(droppedImageInspectorProvider);

  final BuildContext context;
  final WidgetRef ref;
  final DroppedImageInspector _inspector;
  final bool openGenerationAfterAction;
  final bool respectCurrentRouteDropTarget;

  Future<List<DroppedFileData>> readDrop(PerformDropEvent event) async {
    try {
      final resources = await readCardDrop(
        context,
        event.session.items,
        policy: const CardDropPolicy(
          allowMultiple: false,
          allowVibes: false,
          allowPreciseReferences: false,
        ),
      );
      return [resources.single.image];
    } catch (error) {
      if (context.mounted) {
        _showError(
          '${context.l10n.toast_unreadableDroppedImageSource}: $error',
        );
      }
      rethrow;
    }
  }

  Future<void> processDroppedFile(DroppedFileData fileData) async {
    if (!context.mounted) return;
    final fileName = fileData.fileName;

    final currentPath = GoRouter.of(
      context,
    ).routeInformationProvider.value.uri.path;
    if (respectCurrentRouteDropTarget &&
        currentPath == AppRoutes.tagLibraryPage) {
      final originalBytes = await _resolveOriginalImageBytes(fileData);
      if (originalBytes == null || !context.mounted) return;
      await TagLibraryDropHandler.handle(
        context: context,
        ref: ref,
        fileName: fileName,
        bytes: originalBytes,
      );
      return;
    }

    final l10n = context.l10n;
    final inspection = await _inspector.inspect(fileData);
    if (!context.mounted) return;
    final detectedMetadata = inspection.metadataDetection.metadata;
    final destination = await ImageDestinationDialog.show(
      context,
      imageBytes: inspection.previewBytes,
      fileName: fileName,
      showExtractMetadata: detectedMetadata != null,
      metadata: detectedMetadata,
      metadataParseError: inspection.metadataDetection.parseError,
      detectedVibe: inspection.detectedVibe,
      isBundle: inspection.detectedVibes.length > 1,
    );
    if (destination == null || !context.mounted) return;

    final actionCompleted = await _handleDestination(
      destination,
      fileData,
      inspection,
      l10n,
    );
    if (actionCompleted &&
        openGenerationAfterAction &&
        _isGenerationDestination(destination) &&
        context.mounted) {
      context.go(AppRoutes.home);
    }
  }

  static bool _isGenerationDestination(ImageDestination destination) {
    return switch (destination) {
      ImageDestination.img2img ||
      ImageDestination.reversePrompt ||
      ImageDestination.vibeTransfer ||
      ImageDestination.vibeTransferReuse ||
      ImageDestination.vibeTransferRaw ||
      ImageDestination.characterReference => true,
      // The shared metadata workflow owns navigation after its second dialog.
      ImageDestination.extractMetadata ||
      ImageDestination.saveToVibeLibrary ||
      ImageDestination.addToQueue => false,
    };
  }

  Future<Uint8List?> _resolveOriginalImageBytes(
    DroppedFileData fileData,
  ) async {
    final bytes = await _inspector.resolveOriginalBytes(fileData);
    if (!context.mounted) return null;
    if (bytes == null) {
      _showError(context.l10n.toast_unreadableDroppedImageSource);
    }
    return bytes;
  }

  Future<bool> _handleDestination(
    ImageDestination destination,
    DroppedFileData fileData,
    DroppedImageInspection inspection,
    AppLocalizations l10n,
  ) async {
    Future<Uint8List?> readBytes() async {
      if (fileData.imageBytesArePreview &&
          imageDestinationRequiresOriginalBytes(destination)) {
        return _resolveOriginalImageBytes(fileData);
      }
      return inspection.previewBytes;
    }

    final detectedMetadata = inspection.metadataDetection.metadata;
    switch (destination) {
      case ImageDestination.img2img:
        final committed = await ref
            .read(imageWorkflowControllerProvider.notifier)
            .loadSourceImage((_) => readBytes());
        if (committed && context.mounted) {
          AppToast.success(context, l10n.drop_addedToImg2Img);
        }
        return committed;
      case ImageDestination.reversePrompt:
        final bytes = await readBytes();
        if (bytes == null || !context.mounted) return false;
        await _handleReversePrompt(fileData.fileName, bytes, l10n);
        return true;
      case ImageDestination.vibeTransfer:
      case ImageDestination.vibeTransferReuse:
      case ImageDestination.vibeTransferRaw:
      case ImageDestination.saveToVibeLibrary:
      case ImageDestination.characterReference:
        return false;
      case ImageDestination.extractMetadata:
        return _handleExtractMetadata(
          detectedMetadata,
          inspection.previewBytes,
          l10n,
        );
      case ImageDestination.addToQueue:
        await _handleAddToQueue(
          detectedMetadata,
          inspection.previewBytes,
          l10n,
        );
        return false;
    }
  }

  Future<void> _handleReversePrompt(
    String fileName,
    Uint8List bytes,
    AppLocalizations l10n,
  ) async {
    await ref
        .read(reversePromptProvider.notifier)
        .addImage(bytes, name: fileName);
    if (context.mounted) {
      AppToast.success(context, l10n.drop_addedToReversePrompt);
    }
  }

  Future<bool> _handleExtractMetadata(
    NaiImageMetadata? detectedMetadata,
    Uint8List bytes,
    AppLocalizations l10n,
  ) async {
    final metadataService = ref.read(imageMetadataServiceProvider);
    try {
      final metadata =
          detectedMetadata ?? await metadataService.getMetadataFromBytes(bytes);
      if (metadata == null || !metadata.hasData) {
        if (context.mounted) {
          AppToast.warning(context, l10n.metadataImport_noDataFound);
        }
        return false;
      }
      if (!context.mounted) return false;
      final result = await ImageMetadataImportWorkflow.shared.run(
        context: context,
        read: ref.read,
        metadata: metadata,
      );
      return result == ImageMetadataImportResult.applied;
    } catch (error) {
      if (kDebugMode) {
        AppLogger.d('Error extracting metadata: $error', 'DropHandler');
      }
      _showError(l10n.toast_extractMetadataFailed(error.toString()));
      return false;
    }
  }

  Future<void> _handleAddToQueue(
    NaiImageMetadata? detectedMetadata,
    Uint8List bytes,
    AppLocalizations l10n,
  ) async {
    final metadataService = ref.read(imageMetadataServiceProvider);
    final queueNotifier = ref.read(replicationQueueNotifierProvider.notifier);
    try {
      final metadata =
          detectedMetadata ?? await metadataService.getMetadataFromBytes(bytes);
      if (metadata == null || metadata.prompt.isEmpty) {
        if (context.mounted) {
          AppToast.warning(context, context.l10n.toast_noValidPromptFound);
        }
        return;
      }
      final task = queueNotifier.preparePromptTask(
        ReplicationTask.create(prompt: metadata.prompt),
      );
      final result = await queueNotifier.add(task);
      if (context.mounted) {
        final displayPrompt = metadata.prompt.length > 50
            ? '${metadata.prompt.substring(0, 50)}...'
            : metadata.prompt;
        showEnqueueResultToast(
          context,
          result,
          successMessage: context.l10n.toast_addedToQueue(displayPrompt),
        );
      }
    } on FormatException catch (error) {
      if (context.mounted) showEnqueuePreparationToast(context, error);
    } catch (error) {
      if (kDebugMode) {
        AppLogger.d('Error adding to queue: $error', 'DropHandler');
      }
      _showError(l10n.toast_extractPromptFailed(error.toString()));
    }
  }

  void _showError(String message) {
    if (context.mounted) AppToast.error(context, message);
  }
}
