import 'dart:io';
import 'package:flutter/material.dart';
import 'package:hive_ce/hive_ce.dart';

import '../../shared/utils/localization_extension.dart';
import '../../design_system/feedback/app_toast.dart';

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
