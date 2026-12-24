import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/utils/localization_extension.dart';
import '../../../../design_system/feedback/app_toast.dart';
import '../../../library/widgets/image_card/image_card_action.dart';
import '../../../library/data/models/gallery/local_image_record.dart';
import '../../../generation/providers/generation/generation_models.dart';
import '../../artwork_repository.dart';
import '../../creation_material.dart';
import '../../../../app/composition/creation_feedback.dart';
import 'creation_home.dart';

List<ImageCardAction> creationMaterialActions(
  BuildContext context,
  WidgetRef ref, {
  LocalImageRecord? local,
  GeneratedImage? generated,
}) {
  assert((local == null) != (generated == null));
  if (generated?.canUseAsGenerationInput == false) return const [];
  final l = context.l10n;

  Future<void> use({required bool edit}) async {
    try {
      final GeneratedImage? image;
      if (generated != null) {
        image = generated;
      } else {
        final resource = await MaterialCandidate.local(local!).resolve();
        if (!context.mounted) return;
        image = await importedArtwork(ref, resource.bytes, resource.path);
      }
      final selected = image;
      if (!context.mounted || selected == null) return;
      if (edit) {
        await openCreation(context, ref, selected);
        return;
      }
      final store = ref.read(artworkRepositoryProvider).store;
      if (await saveCreation(context, () => store.enqueue([selected])) &&
          context.mounted) {
        AppToast.success(context, l.common_added);
      }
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
      id: ImageCardActionId.addToCreation,
      icon: Icons.playlist_add,
      label: l.creation_pending,
      group: local == null ? null : ImageCardActionGroup.view,
      showOnHover: local == null,
      invoke: () => use(edit: false),
    ),
    ImageCardAction(
      id: ImageCardActionId.editImage,
      icon: Icons.edit_outlined,
      label: l.common_edit,
      group: local == null ? null : ImageCardActionGroup.view,
      showOnHover: local == null,
      invoke: () => use(edit: true),
    ),
  ];
}
