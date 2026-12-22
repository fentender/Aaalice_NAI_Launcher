import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../shared/router/app_routes.dart';
import '../../../../shared/themes/creation_theme.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../shared/widgets/common/app_toast.dart';
import '../../../../shared/widgets/common/horizontal_action_strip.dart';
import '../../../gallery/data/models/gallery/local_image_record.dart';
import '../../../generation/providers/generation/local_generation_controller.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../../generation/services/image_workflow_launcher.dart';
import '../../../model_catalog/model_selection.dart';
import '../../artwork_repository.dart';
import '../../creation_material.dart';
import 'creation_actions.dart';
import 'creation_home.dart';
import 'material_picker.dart';

class MaterialActions extends ConsumerStatefulWidget {
  const MaterialActions({
    super.key,
    required this.closeViewer,
    this.local,
    this.generated,
  }) : assert((local == null) != (generated == null));
  final LocalImageRecord? local;
  final GeneratedImage? generated;
  final VoidCallback closeViewer;

  @override
  ConsumerState<MaterialActions> createState() => _MaterialActionsState();
}

enum _Use { reference, pending, edit }

class _MaterialActionsState extends ConsumerState<MaterialActions> {
  bool busy = false;

  Future<void> use(_Use action) async {
    if (busy) return;
    setState(() => busy = true);
    final l = context.l10n;
    try {
      final resource = widget.generated != null
          ? CreationMaterial.generated(widget.generated!)
          : await MaterialCandidate.local(widget.local!).resolve();
      if (!mounted) return;
      if (action == _Use.reference) {
        final pc = ref.read(localGenerationProvider);
        final params = ref.read(generationParamsNotifierProvider);
        final selection = pc.selection;
        final limit = referenceLimit(
          pc,
          pc.usesComputer ? selection : '',
          params,
          preferred: pc.usesComputer
              ? pc.canvasDraft('img2img')?.model.id
              : null,
        );
        if (limit == 0) {
          AppToast.warning(
            context,
            pc.usesComputer && !pc.connected
                ? l.localImage_offline
                : l.localImageUnsupportedOperation,
          );
          return;
        }
        if (params.sourceImage != null &&
            !await confirmCreationAction(context, l.studio_ref)) {
          return;
        }
        if (!mounted ||
            !await rememberSelection(ref, [resource]) ||
            !mounted ||
            ref.read(generationParamsNotifierProvider) != params ||
            pc.selection != selection) {
          return;
        }
        final router = GoRouter.of(context);
        ImageWorkflowLauncher.openImageToImage(ref, resource.bytes);
        widget.closeViewer();
        router.go(AppRoutes.home);
        return;
      }
      final image =
          resource.generated ??
          await importedArtwork(ref, resource.bytes, resource.path);
      if (!mounted || image == null) return;
      if (action == _Use.edit) {
        await openCreation(context, ref, image);
        return;
      }
      final store = ref.read(artworkRepositoryProvider).store;
      if (await saveCreation(context, () => store.enqueue([image])) &&
          mounted) {
        AppToast.success(context, l.common_added);
      }
    } on FileSystemException {
      if (mounted) AppToast.error(context, l.imagePicker_fileDataUnavailable);
    } on FormatException {
      if (mounted) AppToast.error(context, l.imagePicker_fileDataUnavailable);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.generated?.canUseAsGenerationInput == false) {
      return const SizedBox.shrink();
    }
    final l = context.l10n;
    final theme = CreationTheme.of(context);
    return Theme(
      data: theme,
      child: Material(
        color: theme.colorScheme.surface,
        child: Center(
          heightFactor: 1,
          child: HorizontalActionStrip(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton(
                  onPressed: busy ? null : () => use(_Use.reference),
                  child: Text(l.studio_ref),
                ),
                TextButton(
                  onPressed: busy ? null : () => use(_Use.pending),
                  child: Text(l.creation_pending),
                ),
                FilledButton(
                  onPressed: busy ? null : () => use(_Use.edit),
                  child: Text(l.common_edit),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
