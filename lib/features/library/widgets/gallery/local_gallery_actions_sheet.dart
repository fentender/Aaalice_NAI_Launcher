import 'package:flutter/material.dart';

import '../../../../design_system/layouts/adaptive_presenter.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../image_card/image_card_action.dart';
import '../image_card/image_card_action_dispatch.dart';

/// 卡片和大图只改变动作的呈现，不另建一套发送、收藏或删除逻辑。
Future<void> showGalleryActions(
  BuildContext context,
  List<ImageCardAction> actions, {
  required bool Function() isCurrent,
}) async {
  final visible = {
    for (final a in actions)
      if (a.visible) a.id: a,
  };
  const primary = [
    ImageCardActionId.copyPrompt,
    ImageCardActionId.sendToGeneration,
    ImageCardActionId.importMetadata,
    ImageCardActionId.editImage,
    ImageCardActionId.addToAgent,
  ];
  const excluded = {
    ImageCardActionId.reversePrompt,
    ImageCardActionId.upscale,
    ImageCardActionId.imageToImage,
    ImageCardActionId.select,
    ImageCardActionId.addToCreation,
  };
  final main = [
    for (final id in primary)
      if (visible[id] case final a?) a,
  ];
  final management = orderedImageCardActions(
    visible.values.where(
      (a) => !primary.contains(a.id) && !excluded.contains(a.id),
    ),
  );
  final l = context.l10n;
  var managing = false;
  final selected = await AdaptivePresenter.showPanel<ImageCardAction>(
    context: context,
    title: l.common_moreActions,
    initialChildSize: 0.62,
    minChildSize: 0.32,
    maxChildSize: 0.94,
    builder: (panel, scroll) => StatefulBuilder(
      builder: (ctx, setState) {
        void change(bool next) {
          if (scroll.hasClients) scroll.jumpTo(0);
          setState(() => managing = next);
        }

        Widget tile(ImageCardAction action) {
          final label = switch (action.id) {
            ImageCardActionId.copyPrompt => l.onlineGallery_copyPrompt,
            ImageCardActionId.sendToGeneration => l.gallery_sendPrompts,
            ImageCardActionId.importMetadata => l.gallery_sendSettings,
            ImageCardActionId.editImage => l.img2img_editImage,
            _ => action.menuLabel,
          };
          final hint =
              action.disabledReason ??
              (action.id == ImageCardActionId.importMetadata
                  ? l.gallery_settingsHint
                  : null);
          final color = action.isDanger
              ? Theme.of(ctx).colorScheme.error
              : null;
          return ListTile(
            enabled: action.canInvoke,
            leading: Icon(action.icon, color: color),
            title: Text(label, style: TextStyle(color: color)),
            subtitle: hint == null ? null : Text(hint),
            onTap: () => Navigator.pop(panel, action),
          );
        }

        return PopScope<ImageCardAction>(
          canPop: !managing,
          onPopInvokedWithResult: (popped, _) {
            if (!popped && managing) change(false);
          },
          child: ListView(
            controller: scroll,
            shrinkWrap: true,
            padding: const EdgeInsets.only(bottom: 16),
            children: [
              if (managing) ...[
                ListTile(
                  leading: const BackButtonIcon(),
                  title: Text(l.gallery_manageImage),
                  onTap: () => change(false),
                ),
                for (final action in management) ...[
                  if (action.isDanger) const Divider(height: 1),
                  tile(action),
                ],
              ] else ...[
                for (final action in main) tile(action),
                if (management.isNotEmpty) ...[
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(Icons.folder_outlined),
                    title: Text(l.gallery_manageImage),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => change(true),
                  ),
                ],
              ],
            ],
          ),
        );
      },
    ),
  );
  if (context.mounted && selected != null && isCurrent()) {
    await dispatchImageCardAction(context, selected);
  }
}
