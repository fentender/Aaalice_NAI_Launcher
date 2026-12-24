import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';

import '../../../providers/random_preset_provider.dart';
import '../../../../../design_system/components/themed_input_dialog.dart';

/// 添加类别按钮
class AddCategoryButton extends ConsumerStatefulWidget {
  const AddCategoryButton({super.key, this.presetId});

  final String? presetId;

  @override
  ConsumerState<AddCategoryButton> createState() => _AddCategoryButtonState();
}

class _AddCategoryButtonState extends ConsumerState<AddCategoryButton> {
  Future<void> _handlePressed() async {
    final l10n = AppLocalizations.of(context)!;
    final store = ref.read(randomPresetNotifierProvider.notifier);
    final presetId = widget.presetId;
    final name = await ThemedInputDialog.show(
      context: context,
      title: l10n.category_dialogTitle,
      hintText: l10n.category_nameHint,
      validator: (v) => v.trim().isEmpty ? l10n.category_nameRequired : null,
    );
    if (name == null || name.trim().isEmpty) return;
    await store.createLibraryCategory(presetId, name);
  }

  @override
  Widget build(BuildContext context) {
    return FilledButton.tonalIcon(
      onPressed: _handlePressed,
      icon: const Icon(Icons.add_rounded),
      label: Text(AppLocalizations.of(context)!.randomManager_addCategory),
    );
  }
}
