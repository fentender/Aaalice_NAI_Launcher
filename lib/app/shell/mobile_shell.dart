import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../shared/utils/localization_extension.dart';
import '../../desktop/presentation/mcp/widgets/mcp_approval_banner.dart';
import '../../shared/providers/mobile_shell_overlay_provider.dart';
import '../../features/queue/providers/replication_queue_provider.dart';
import '../../features/settings/providers/update_provider.dart';
import '../../features/settings/screens/settings/settings_screen.dart';
import '../../features/settings/widgets/common/update_notice_banner.dart';
import '../routing/app_branch.dart';
import 'global_status_banners.dart';
import 'mobile_more_panel.dart';
import 'shell_panel_dismiss_scope.dart';
import 'shell_panels_overlay.dart';

/// Compact touch-first shell. Secondary destinations remain explicit in the
/// labelled “more” panel instead of disappearing behind desktop-only routes.
class MobileShell extends ConsumerWidget {
  static const double compactNavigationBarHeight = 64;
  static const double maximumNavigationBarHeight = 84;

  final StatefulNavigationShell navigationShell;
  final AppBranch library;
  final bool branchHasNestedRoute;
  final Widget content;

  const MobileShell({
    super.key,
    required this.navigationShell,
    this.library = AppBranch.localGallery,
    required this.branchHasNestedRoute,
    required this.content,
    this.panelOverlayKey,
  });

  final Key? panelOverlayKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activePanel = ref.watch(shellPanelProvider);
    final showUpdateBadge = ref.watch(
      updateStateProvider.select((state) => state.hasNewVersion),
    );
    final queueCount = ref.watch(
      replicationQueueNotifierProvider.select((state) => state.count),
    );
    final keyboardVisible = MediaQuery.viewInsetsOf(context).bottom > 0;
    final coveredByRootRoute = ModalRoute.isCurrentOf(context) == false;
    final shellOverlayActive = ref.watch(
      mobileShellOverlayNotifierProvider.select(
        (overlays) => overlays.isNotEmpty,
      ),
    );
    // 根路由模态层与分支内子页面隐藏底栏；分支根内的抽屉/局部拦截不改变底栏和画布高度。
    final hideNavigation =
        keyboardVisible ||
        coveredByRootRoute ||
        branchHasNestedRoute ||
        shellOverlayActive ||
        activePanel != null;

    void closePanel() {
      ref.read(shellPanelProvider.notifier).close();
    }

    final palette = Theme.of(context).colorScheme;
    final scaffold = Scaffold(
      body: SafeArea(
        bottom: false,
        child: LayoutBuilder(
          builder: (context, constraints) => Stack(
            clipBehavior: Clip.none,
            children: [
              Column(
                children: [
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: (constraints.maxHeight * 0.45).clamp(
                        0.0,
                        300.0,
                      ),
                    ),
                    child: const SingleChildScrollView(
                      child: GlobalStatusBanners(),
                    ),
                  ),
                  Expanded(child: content),
                ],
              ),
              const UpdateNoticeOverlay(),
              ShellPanelsOverlay(
                key: panelOverlayKey,
                activePanel: activePanel,
                desktop: false,
                onClose: closePanel,
                onQueueStarted: () =>
                    navigationShell.goBranch(AppBranch.generation.index),
                onOpenAgentSettings: () =>
                    SettingsScreen.openAgentSection(context),
              ),
              const McpApprovalOverlay(
                key: ValueKey('mobile-approval-overlay-layer'),
              ),
            ],
          ),
        ),
      ),
      bottomNavigationBar: hideNavigation
          ? null
          : SafeArea(
              top: false,
              child: DecoratedBox(
                key: const ValueKey('mobile-bottom-navigation-frame'),
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(
                  border: Border(
                    top: BorderSide(
                      color: palette.onSurface.withValues(alpha: .21),
                    ),
                  ),
                ),
                child: NavigationBarTheme(
                  data: NavigationBarTheme.of(context).copyWith(
                    iconTheme: WidgetStateProperty.resolveWith(
                      (states) => IconThemeData(
                        color: states.contains(WidgetState.selected)
                            ? palette.onPrimaryContainer
                            : palette.onSurfaceVariant,
                      ),
                    ),
                  ),
                  child: NavigationBar(
                    indicatorColor: palette.primaryContainer,
                    backgroundColor: palette.surface,
                    height: _navigationBarHeight(context),
                    selectedIndex: mobileNavigationIndexForBranch(
                      navigationShell.currentIndex,
                    ),
                    onDestinationSelected: (index) =>
                        _onNavigate(context, index, ref),
                    destinations: [
                      NavigationDestination(
                        icon: const Icon(Icons.auto_awesome_outlined),
                        selectedIcon: const Icon(Icons.auto_awesome),
                        label: context.l10n.nav_generate,
                      ),
                      NavigationDestination(
                        icon: const Icon(Icons.edit_outlined),
                        selectedIcon: const Icon(Icons.edit),
                        label: context.l10n.workspace_create,
                      ),
                      NavigationDestination(
                        icon: const Icon(Icons.photo_library_outlined),
                        selectedIcon: const Icon(Icons.photo_library),
                        label: context.l10n.creation_library,
                      ),
                      NavigationDestination(
                        icon: const Icon(Icons.menu_book_outlined),
                        selectedIcon: const Icon(Icons.menu_book),
                        label: context.l10n.scheme_prompts,
                      ),
                      NavigationDestination(
                        icon: Badge(
                          isLabelVisible: queueCount > 0 || showUpdateBadge,
                          label: queueCount > 0
                              ? Text(
                                  queueCount > 99
                                      ? '99+'
                                      : queueCount.toString(),
                                )
                              : null,
                          smallSize: 7,
                          child: const Icon(Icons.apps_outlined),
                        ),
                        selectedIcon: Badge(
                          isLabelVisible: queueCount > 0 || showUpdateBadge,
                          label: queueCount > 0
                              ? Text(
                                  queueCount > 99
                                      ? '99+'
                                      : queueCount.toString(),
                                )
                              : null,
                          smallSize: 7,
                          child: const Icon(Icons.apps),
                        ),
                        label: context.l10n.nav_more,
                      ),
                    ],
                  ),
                ),
              ),
            ),
    );

    return ShellPanelDismissScope(
      activePanel: activePanel,
      onClose: closePanel,
      child: scaffold,
    );
  }

  double _navigationBarHeight(BuildContext context) {
    final scaledLabelHeight = MediaQuery.textScalerOf(context).scale(12);
    return (48 + scaledLabelHeight).clamp(
      compactNavigationBarHeight,
      maximumNavigationBarHeight,
    );
  }

  void _onNavigate(BuildContext context, int mobileIndex, WidgetRef ref) {
    if (mobileIndex == mobileMoreNavigationIndex) {
      _dismissBranchPopups();
      showMobileMorePanel(
        context: context,
        ref: ref,
        navigationShell: navigationShell,
      );
      return;
    }

    if (mobileIndex < 0 || mobileIndex >= mobileNavigationBranches.length) {
      return;
    }
    final branch = mobileNavigationBranches[mobileIndex];
    final target = (branch == AppBranch.localGallery ? library : branch).index;
    if (target != navigationShell.currentIndex) _dismissBranchPopups();
    navigationShell.goBranch(target);
  }

  void _dismissBranchPopups() {
    // 分支会保持挂载，切走前关闭局部弹层，避免回到分支时恢复临时浮层。
    final branch = navigationShell.route.branches[navigationShell.currentIndex];
    branch.navigatorKey.currentState!.popUntil(
      (route) => route is! PopupRoute<dynamic>,
    );
  }
}
