import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../../../design_system/components/compact_icon_button.dart';
import '../../../../../../design_system/components/local_menu_anchor.dart';
import '../../../../../../shared/utils/localization_extension.dart';
import '../../../../../prompt/data/models/prompt_assistant/prompt_assistant_models.dart';
import '../../../../../prompt/prompt_assistant/providers/prompt_assistant_config_provider.dart';
import '../../../../../../design_system/components/heading_semantics.dart';
import 'package:nai_launcher/features/prompt/prompt_assistant/widgets/provider_icon.dart';
import 'provider_connection_card.dart';
import 'provider_editing.dart';
import 'provider_models_card.dart';

class ProviderDetailPane extends StatelessWidget {
  const ProviderDetailPane({super.key, required this.provider, this.onDeleted});

  final ProviderConfig provider;
  final VoidCallback? onDeleted;

  @override
  Widget build(BuildContext context) {
    return Column(
      key: ValueKey('model-services-detail-${provider.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ProviderDetailHeader(provider: provider, onDeleted: onDeleted),
        const SizedBox(height: 12),
        ProviderConnectionCard(provider: provider),
        const SizedBox(height: 16),
        ProviderModelsCard(provider: provider),
      ],
    );
  }
}

class _ProviderDetailHeader extends ConsumerWidget {
  const _ProviderDetailHeader({required this.provider, this.onDeleted});

  final ProviderConfig provider;
  final VoidCallback? onDeleted;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return Row(
      children: [
        const SizedBox(width: 4),
        ProviderIcon(provider: provider, size: 28),
        const SizedBox(width: 12),
        Expanded(
          child: HeadingSemantics(
            level: 3,
            child: Text(
              provider.name,
              key: const ValueKey('model-services-detail-title'),
              style: theme.textTheme.titleLarge,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        Semantics(
          label: l10n.modelServices_enableProvider,
          child: Switch(
            key: const ValueKey('model-services-provider-enabled'),
            value: provider.enabled,
            onChanged: (value) => ref
                .read(promptAssistantConfigProvider.notifier)
                .upsertProvider(provider.copyWith(enabled: value)),
          ),
        ),
        LocalMenuAnchor(
          menuChildren: [
            MenuItemButton(
              onPressed: () =>
                  showProviderEditor(context, ref, provider: provider),
              leadingIcon: const Icon(Icons.edit_outlined),
              child: Text(l10n.promptAssistant_editProvider),
            ),
            MenuItemButton(
              onPressed: () async {
                final deleted = await confirmDeleteProvider(
                  context,
                  ref,
                  provider,
                );
                if (deleted) onDeleted?.call();
              },
              leadingIcon: Icon(
                Icons.delete_outline_rounded,
                color: theme.colorScheme.error,
              ),
              child: Text(
                l10n.promptAssistant_deleteProvider,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          ],
          builder: (_, menu, _) => CompactIconButton(
            key: const ValueKey('model-services-provider-menu'),
            icon: Icons.more_vert_rounded,
            tooltip: l10n.modelServices_moreActions,
            onPressed: () => menu.isOpen ? menu.close() : menu.open(),
          ),
        ),
      ],
    );
  }
}
