import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../design_system/components/themed_button.dart';
import '../../../../design_system/components/themed_confirm_dialog.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../providers/cloud_sync/cloud_sync_ui_provider.dart';
import 'cloud_sync_widgets.dart';

class CloudSyncFfdkjPrompt extends ConsumerWidget {
  const CloudSyncFfdkjPrompt({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => CloudSyncSection(
    title: context.l10n.cloudSync_ffdkjIntentTitle,
    subtitle: context.l10n.cloudSync_ffdkjIntentDescription,
    child: Wrap(
      alignment: WrapAlignment.end,
      spacing: 8,
      runSpacing: 8,
      children: [
        ThemedButton(
          style: ThemedButtonStyle.text,
          onPressed: () => ref
              .read(cloudSyncUiPortProvider)
              .respondToFfdkjInstallIntent(install: false),
          label: Text(context.l10n.cloudSync_clearInstallIntent),
        ),
        ThemedButton(
          style: ThemedButtonStyle.outlined,
          onPressed: () => _confirmInstall(context, ref),
          label: Text(context.l10n.autocomplete_install),
        ),
      ],
    ),
  );

  Future<void> _confirmInstall(BuildContext context, WidgetRef ref) async {
    final confirmed = await ThemedConfirmDialog.show(
      context: context,
      title: context.l10n.autocomplete_zhDictionary,
      content: context.l10n.cloudSync_ffdkjInstallWarning,
      cancelText: context.l10n.cloudSync_cancel,
      confirmText: context.l10n.autocomplete_install,
    );
    if (!confirmed || !context.mounted) return;
    try {
      await ref
          .read(cloudSyncUiPortProvider)
          .respondToFfdkjInstallIntent(install: true);
    } catch (error) {
      if (!context.mounted) return;
      showCloudSyncActionError(context, error);
    }
  }
}
