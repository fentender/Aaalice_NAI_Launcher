import 'package:flutter/material.dart';

import '../../../shared/utils/localization_extension.dart';
import '../../library/widgets/image_card/image_card_action.dart';
import '../../model_catalog/screens/model_showroom.dart';
import '../providers/generation/local_generation_controller.dart';
import '../providers/image_generation_provider.dart';

ImageCardAction? generationLoraSampleAction(
  BuildContext context,
  LocalGenerationController computer,
  GeneratedImage image, {
  bool Function()? current,
}) {
  if (!image.canUseAsGenerationInput ||
      !computer.registry.any((resource) => resource.loraProfile != null)) {
    return null;
  }
  return ImageCardAction(
    id: ImageCardActionId.setLoraSample,
    icon: Icons.add_photo_alternate_outlined,
    label: context.l10n.loraSample_add,
    showOnHover: false,
    invoke: () async {
      if (!context.mounted || current?.call() == false) return;
      await showLoraSampleTargets(
        context,
        bytes: image.bytes,
        receipt: image.computerReceipt,
      );
    },
  );
}
