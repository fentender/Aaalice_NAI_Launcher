import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../../infrastructure/platform/image_file_picker.dart';
import '../../../providers/generation/generation_params_notifier.dart';
import '../../../../creation/application/image_workflow_controller.dart';
import '../../../../../app/composition/workflows/image_workflow_launcher.dart';
import '../../../../../design_system/feedback/app_toast.dart';
import '../../../widgets/image_editor/image_editor_screen.dart';
import '../../../../../shared/utils/localization_extension.dart';

final img2ImgPanelCoordinatorProvider = Provider(Img2ImgPanelCoordinator.new);

/// Owns img2img commands. It only reads providers at command boundaries and
/// never depends on a Widget State object.
final class Img2ImgPanelCoordinator {
  Img2ImgPanelCoordinator(this.ref);

  final Ref ref;

  ImageWorkflowController get _workflow =>
      ref.read(imageWorkflowControllerProvider.notifier);

  Future<void> replaceSource(Uint8List bytes) =>
      _workflow.replaceSourceImageAsync(bytes);

  Future<void> pickSource(BuildContext context) async {
    try {
      final result = await pickImageFiles();
      if (!context.mounted || result == null || result.files.isEmpty) return;
      final file = result.files.first;
      await _workflow.loadSourceImage((_) async {
        if (file.bytes != null) return file.bytes;
        if (file.path == null) return null;
        return File(file.path!).readAsBytes();
      });
    } catch (error) {
      if (context.mounted) {
        AppToast.error(context, context.l10n.img2img_selectFailed('$error'));
      }
    }
  }

  Future<void> saveSourceToLibrary(
    BuildContext context,
    WidgetRef widgetRef,
  ) async {}

  Future<void> importSourceFromLibrary(BuildContext context) async {}

  Future<void> openBlankCanvas(BuildContext context) async {
    final params = ref.read(generationParamsNotifierProvider);
    final result = await ImageEditorScreen.show(
      context,
      initialSize: Size(params.width.toDouble(), params.height.toDouble()),
      mode: ImageEditorMode.edit,
      title: context.l10n.img2img_drawSketch,
    );
    if (result == null || !context.mounted) return;
    ImageWorkflowLauncher.applyEditResult(_workflow, result);
  }

  void openEditor(
    BuildContext context,
    WidgetRef widgetRef,
    Uint8List source,
    ImageEditorMode mode,
  ) {
    ImageWorkflowLauncher.openEditor(context, widgetRef, source, mode: mode);
  }

  void generateVariations(
    BuildContext context,
    WidgetRef widgetRef,
    Uint8List source,
  ) {
    ImageWorkflowLauncher.generateVariations(context, widgetRef, source);
  }

  void toggleEnhance(ImageWorkflowState workflow) {
    workflow.isEnhance
        ? _workflow.exitEnhanceMode()
        : _workflow.enterEnhanceMode();
  }

  void toggleUpscale(ImageWorkflowState workflow) {
    workflow.isUpscale
        ? _workflow.exitUpscaleMode()
        : _workflow.enterUpscaleMode();
  }

  void clear() => _workflow.clearSourceImage();
}
