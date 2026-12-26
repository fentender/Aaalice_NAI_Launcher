import 'dart:io';
import 'package:flutter/material.dart';

import '../../../../shared/utils/localization_extension.dart';
import '../../../../design_system/feedback/app_toast.dart';
import '../../../library/widgets/image_card/image_card_action.dart';
import '../../../library/data/models/gallery/local_image_record.dart';
import '../../../generation/providers/generation/generation_models.dart';
import '../../creation_material.dart';
import 'creation_home.dart';

List<ImageCardAction> creationMaterialActions(
  BuildContext context, {
  LocalImageRecord? local,
  GeneratedImage? generated,
}) {
  assert((local == null) != (generated == null));
  if (generated?.canUseAsGenerationInput == false) return const [];
  final l = context.l10n;

  Future<void> edit() async {
    try {
      final GeneratedImage? image;
      if (generated != null) {
        image = generated;
      } else {
        final resource = await MaterialCandidate.local(local!).resolve();
        if (!context.mounted) return;
        image = await importedArtwork(context, resource.bytes, resource.path);
      }
      if (context.mounted && image != null) await openCreation(context, image);
    } on FileSystemException {
      if (context.mounted) {
        AppToast.error(context, l.imagePicker_fileDataUnavailable);
      }
    } on FormatException {
      if (context.mounted) {
        AppToast.error(context, l.imagePicker_fileDataUnavailable);
      }
    }
  }

  return [
    ImageCardAction(
      id: ImageCardActionId.editImage,
      icon: Icons.edit_outlined,
      label: l.common_edit,
      group: local == null ? null : ImageCardActionGroup.view,
      showOnHover: local == null,
      invoke: edit,
    ),
  ];
}
