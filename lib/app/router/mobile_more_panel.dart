import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../shared/themes/creation_theme.dart';
import '../../shared/utils/localization_extension.dart';
import '../../features/generation/screens/generation/widgets/local_generation_panel.dart';
import '../../shared/adaptive/adaptive_presenter.dart';
import '../../features/agent/agent_chat/providers/agent_chat_notifier.dart';
import '../../features/agent/agent_chat/widgets/workspace_assistant.dart';
import '../../features/queue/providers/replication_queue_provider.dart';
import '../../features/settings/providers/theme_provider.dart';
import '../../features/settings/providers/update_provider.dart';
import '../../mobile/presentation/services/mobile_image_metadata_importer.dart';
import '../../shared/router/app_branch.dart';
import '../../shared/router/shell_panel.dart';

typedef MobileMetadataImportAction =
    Future<void> Function(BuildContext context, WidgetRef ref);

Future<void> showMobileMorePanel({
  required BuildContext context,
  required WidgetRef ref,
  required StatefulNavigationShell navigationShell,
  MobileMetadataImportAction? onImportImageMetadata,
}) {
  final importImageMetadata =
      onImportImageMetadata ??
      ((context, ref) =>
          MobileImageMetadataImporter.shared.run(context: context, ref: ref));
  final queueCount = ref.read(replicationQueueNotifierProvider).count;
  final hasUpdate = ref.read(updateStateProvider).hasNewVersion;
  final activePanel = ref.read(shellPanelProvider);
  final agentRunning =
      ref.read(agentChatNotifierProvider).status == AgentChatRunStatus.running;

  return AdaptivePresenter.showPanel<void>(
    context: context,
    initialChildSize: 0.72,
    minChildSize: 0.45,
    titleBuilder: (context) => Text(
      context.l10n.nav_more,
      style: Theme.of(context).textTheme.titleLarge,
    ),
    builder: (panelContext, scrollController) {
      final theme = CreationTheme.of(panelContext);
      final content = Scrollbar(
        controller: scrollController,
        thumbVisibility: true,
        child: ListView(
          controller: scrollController,
          padding: const EdgeInsets.fromLTRB(8, 8, 12, 16),
          children: [
            _MobileMoreDestination(
              key: const ValueKey('mobile-more-computer'),
              icon: Icons.computer_outlined,
              label: panelContext.l10n.localImage_title,
              onTap: () async {
                final panel = ModalRoute.of(panelContext);
                Navigator.of(panelContext).pop();
                if (panel != null) await panel.completed;
                if (context.mounted) {
                  LocalGenerationButton.open(context, ref);
                }
              },
            ),
            _MobileMoreDestination(
              key: const ValueKey('mobile-more-settings'),
              icon: Icons.settings_outlined,
              label: panelContext.l10n.settings_title,
              showBadge: hasUpdate,
              onTap: () => _selectBranch(
                panelContext,
                navigationShell,
                AppBranch.settings,
              ),
            ),
            _MobileMoreDestination(
              key: const ValueKey('mobile-more-agent'),
              icon: Icons.auto_awesome_rounded,
              label: panelContext.l10n.creation_ai,
              selected: activePanel == ShellPanel.agent,
              showBadge: agentRunning,
              onTap: () async {
                final panel = ModalRoute.of(panelContext);
                Navigator.of(panelContext).pop();
                if (panel != null) await panel.completed;
                if (!context.mounted || !await activateChat(ref, null)) {
                  return;
                }
                if (!context.mounted) return;
                ref.read(shellPanelProvider.notifier).open(ShellPanel.agent);
              },
            ),
            _MobileMoreDestination(
              key: const ValueKey('mobile-more-queue'),
              icon: Icons.playlist_play_rounded,
              label: panelContext.l10n.queue_management,
              selected: activePanel == ShellPanel.queue,
              badgeCount: queueCount,
              onTap: () {
                Navigator.of(panelContext).pop();
                ref.read(shellPanelProvider.notifier).open(ShellPanel.queue);
              },
            ),
            _MobileMoreDestination(
              key: const ValueKey('mobile-more-read-image-metadata'),
              icon: Icons.document_scanner_outlined,
              label: panelContext.l10n.metadataImport_readImageMetadata,
              onTap: () async {
                final panelRoute = ModalRoute.of(panelContext);
                Navigator.of(panelContext).pop();
                if (panelRoute != null) {
                  await panelRoute.completed;
                }
                if (context.mounted) {
                  await importImageMetadata(context, ref);
                }
              },
            ),
            const Divider(indent: 16, endIndent: 16),
            _MobileMoreDestination(
              icon: Icons.insights_outlined,
              label: panelContext.l10n.nav_statistics,
              onTap: () => _selectBranch(
                panelContext,
                navigationShell,
                AppBranch.statistics,
              ),
            ),
            const Divider(indent: 16, endIndent: 16),
            Consumer(
              builder: (consumerContext, consumerRef, _) {
                final themeMode = consumerRef.watch(
                  themeNotifierProvider.select((s) => s.themeMode),
                );
                final platformBrightness = MediaQuery.platformBrightnessOf(
                  consumerContext,
                );
                final isDark =
                    themeMode == ThemeMode.dark ||
                    (themeMode == ThemeMode.system &&
                        platformBrightness == Brightness.dark);
                return _MobileMoreDestination(
                  key: const ValueKey('mobile-more-theme-toggle'),
                  icon: isDark
                      ? Icons.light_mode_outlined
                      : Icons.dark_mode_outlined,
                  label: isDark
                      ? consumerContext.l10n.nav_switchToLightMode
                      : consumerContext.l10n.nav_switchToDarkMode,
                  showChevron: false,
                  onTap: () => consumerRef
                      .read(themeNotifierProvider.notifier)
                      .toggleBrightness(platformBrightness),
                );
              },
            ),
          ],
        ),
      );
      return Theme(data: theme, child: content);
    },
  );
}

void _selectBranch(
  BuildContext panelContext,
  StatefulNavigationShell navigationShell,
  AppBranch branch,
) {
  Navigator.of(panelContext).pop();
  navigationShell.goBranch(branch.index);
}

class _MobileMoreDestination extends StatelessWidget {
  const _MobileMoreDestination({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.badgeCount = 0,
    this.showBadge = false,
    this.selected = false,
    this.showChevron = true,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final int badgeCount;
  final bool showBadge;
  final bool selected;
  final bool showChevron;

  @override
  Widget build(BuildContext context) {
    final hasCount = badgeCount > 0;
    final largeText = MediaQuery.textScalerOf(context).scale(14) > 18.2;
    return ListTile(
      minTileHeight: 56,
      leading: Badge(
        isLabelVisible: hasCount || showBadge,
        label: hasCount
            ? Text(badgeCount > 99 ? '99+' : badgeCount.toString())
            : null,
        smallSize: 7,
        child: Icon(icon),
      ),
      title: Text(
        label,
        maxLines: largeText ? null : 1,
        overflow: largeText ? TextOverflow.visible : TextOverflow.ellipsis,
      ),
      trailing: selected
          ? const Icon(Icons.check_rounded)
          : showChevron
          ? const Icon(Icons.chevron_right)
          : null,
      selected: selected,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      onTap: onTap,
    );
  }
}
