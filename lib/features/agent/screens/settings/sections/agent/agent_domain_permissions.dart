import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../../../l10n/app_localizations.dart';
import '../../../../../../design_system/layouts/adaptive_presenter.dart';
import '../../../../../../shared/utils/localization_extension.dart';
import '../../../../../../design_system/feedback/app_toast.dart';
import '../../../../../prompt/data/models/prompt_assistant/prompt_assistant_models.dart';
import '../../../../agent/permissions/permissions.dart';
import '../../../../agent_settings/providers/agent_settings_provider.dart';

class AgentDomainPermissionsButton extends StatelessWidget {
  const AgentDomainPermissionsButton({super.key});

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    key: const ValueKey('agent-domain-permissions'),
    icon: const Icon(Icons.tune_rounded),
    label: Text(context.l10n.agentSettings_domainPermissions),
    onPressed: () => AdaptivePresenter.showPanel<void>(
      context: context,
      title: context.l10n.agentSettings_domainPermissions,
      builder: (_, controller) => _DomainPermissions(controller: controller),
    ),
  );
}

class _DomainPermissions extends ConsumerWidget {
  const _DomainPermissions({required this.controller});

  final ScrollController controller;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    final chat = ref.watch(agentSettingsProvider).settings.chat;
    final mode = chat.permissionMode;
    final overallPolicy = agentPermissionPolicy(
      safeMode: mode == AgentPermissionMode.safe,
      fullAccess: mode.grantsFullAccess,
    );
    final effectivePolicy = agentPermissionPolicy(
      safeMode: mode == AgentPermissionMode.safe,
      fullAccess: mode.grantsFullAccess,
      skipApprovals: chat.skipToolApprovals,
      domainOverrides: chat.permissionDomainOverrides,
    );

    AgentAccessMode? selectionFor(AgentPermissionDomain domain) {
      final saved = chat.permissionDomainOverrides[domain];
      if (domain != AgentPermissionDomain.memory &&
          chat.skipToolApprovals &&
          saved == AgentAccessMode.askBeforeWrite) {
        return null;
      }
      return saved;
    }

    return ListView(
      controller: controller,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
          child: Text(l.agentSettings_domainPermissionsDescription),
        ),
        for (final (domain, label) in _activeDomains(l))
          PopupMenuButton<(AgentAccessMode?,)>(
            key: ValueKey('agent-permission-domain-${domain.name}'),
            tooltip: label,
            initialValue: (selectionFor(domain),),
            onSelected: (selection) =>
                _save(context, ref, domain, selection.$1),
            itemBuilder: (context) => [
              CheckedPopupMenuItem(
                value: (null,),
                checked: selectionFor(domain) == null,
                child: Text(l.agentSettings_domainInherit),
              ),
              for (final access in AgentAccessMode.values)
                if (access.index <= overallPolicy.modeFor(domain).index &&
                    !(domain != AgentPermissionDomain.memory &&
                        chat.skipToolApprovals &&
                        access == AgentAccessMode.askBeforeWrite))
                  CheckedPopupMenuItem(
                    value: (access,),
                    checked: selectionFor(domain) == access,
                    child: Text(_accessName(l, access)),
                  ),
            ],
            child: ListTile(
              title: Text(label),
              subtitle: Text(_accessName(l, effectivePolicy.modeFor(domain))),
              trailing: const Icon(Icons.expand_more),
            ),
          ),
      ],
    );
  }

  Future<void> _save(
    BuildContext context,
    WidgetRef ref,
    AgentPermissionDomain domain,
    AgentAccessMode? access,
  ) async {
    try {
      await ref
          .read(agentSettingsProvider.notifier)
          .setPermissionDomainOverride(domain, access);
    } catch (error) {
      if (context.mounted) {
        AppToast.error(
          context,
          context.l10n.agentSettings_operationFailed(error.toString()),
        );
      }
    }
  }
}

String _accessName(AppLocalizations l, AgentAccessMode access) =>
    switch (access) {
      AgentAccessMode.blocked => l.agentSettings_domainBlocked,
      AgentAccessMode.readOnly => l.agentSettings_domainReadOnly,
      AgentAccessMode.askBeforeWrite => l.agentSettings_domainAskBeforeWrite,
      AgentAccessMode.allowWrite => l.agentSettings_domainAllowWrite,
    };

List<(AgentPermissionDomain, String)> _activeDomains(AppLocalizations l) => [
  (AgentPermissionDomain.appNavigation, l.agentSettings_domainNavigation),
  (AgentPermissionDomain.tagAndFixedTags, l.agentSettings_domainTags),
  (AgentPermissionDomain.onlineGallery, l.agentSettings_domainOnlineGallery),
  (AgentPermissionDomain.localGallery, l.agentSettings_domainLocalGallery),
  (AgentPermissionDomain.inpaint, l.agentSettings_domainInpaint),
  (AgentPermissionDomain.generationQueue, l.agentSettings_domainQueue),
  (AgentPermissionDomain.prompt, l.agentSettings_domainPrompt),
  (AgentPermissionDomain.generation, l.agentSettings_domainGeneration),
  (AgentPermissionDomain.status, l.agentSettings_domainStatus),
  (AgentPermissionDomain.skills, l.agentSettings_domainSkills),
  (AgentPermissionDomain.memory, l.agentMemory_title),
  (AgentPermissionDomain.web, l.agentSettings_domainWeb),
  (AgentPermissionDomain.file, l.agentSettings_domainFiles),
  (AgentPermissionDomain.externalActions, l.agentSettings_domainExternal),
  (AgentPermissionDomain.highImpact, l.agentSettings_domainHighImpact),
];
