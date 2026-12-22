import 'dart:io';
import 'package:flutter/material.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../../generation/screens/generation/services/generated_image_file_link.dart';
import '../../../generation/screens/generation/services/generation_save_service.dart';
import '../../../gallery/providers/local_gallery_provider.dart';

import '../../../../shared/utils/localization_extension.dart';
import '../../../../shared/widgets/common/app_toast.dart';

Future<bool> toggleCreationFavorite(WidgetRef ref, GeneratedImage image) async {
  final context = ref.context;
  final gallery = ref.read(localGalleryNotifierProvider.notifier);
  final linked = await GeneratedImageFileLink.ensureSaved(
    ref,
    image,
    context.l10n,
  );
  final added = await gallery.toggleFavorite(linked.path);
  if (context.mounted) {
    AppToast.success(
      context,
      added ? context.l10n.toast_favorited : context.l10n.toast_unfavorited,
    );
    GenerationSaveService.showSystemGalleryFailure(context, linked);
  }
  return added;
}

Future<bool> saveCreation(
  BuildContext context,
  Future<void> Function() action, {
  bool inline = false,
}) async {
  try {
    await action();
    return true;
  } on FileSystemException catch (error) {
    if (!inline && context.mounted) {
      AppToast.error(
        context,
        '${context.l10n.creation_failed} · ${error.message}',
      );
    }
  } on HiveError catch (error) {
    if (!inline && context.mounted) {
      AppToast.error(context, '${context.l10n.creation_failed} · $error');
    }
  }
  return false;
}

Future<bool> confirmCreationAction(BuildContext context, String title) async {
  final l = context.l10n;
  return await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text(title),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(l.common_cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(l.common_confirm),
            ),
          ],
        ),
      ) ==
      true;
}
