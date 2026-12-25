import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'package:nai_launcher/app/routing/app_routes.dart';
import '../../../../design_system/components/compact_icon_button.dart';
import '../../../../design_system/components/local_menu_anchor.dart';
import '../../../../shared/utils/localization_extension.dart';
import 'agent_chat_session_picker.dart';
import '../../../../l10n/app_localizations.dart';
import '../../../../design_system/layouts/interaction_policy.dart';
import '../../../prompt/data/models/prompt_assistant/prompt_assistant_models.dart';
import '../../../settings/screens/settings/settings_screen.dart';
import '../../../../design_system/components/workspace_panel_header.dart';
import 'agent_chat_model_picker.dart';
import 'agent_chat_panel_view_data.dart';

class AgentChatHeader extends StatelessWidget {
  const AgentChatHeader({
    super.key,
    required this.viewData,
    required this.commands,
    this.inputFocus,
  });

  final AgentChatPanelViewData viewData;
  final AgentChatPanelCommands commands;
  final FocusNode? inputFocus;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (viewData.generationCanvas) return _generationCanvasHeader(context);
    final fullScreenLayout = viewData.fullScreen;
    final expand = viewData.onExpand;
    final collapseButton = _HeaderIconButton(
      key: ValueKey(
        fullScreenLayout
            ? 'agent-chat-mobile-close'
            : viewData.floating
            ? 'agent-chat-floating-hide'
            : 'agent-chat-collapse',
      ),
      icon: fullScreenLayout
          ? Icons.arrow_back_rounded
          : viewData.floating
          ? Icons.remove_rounded
          : Icons.chevron_right_rounded,
      tooltip: fullScreenLayout
          ? MaterialLocalizations.of(context).backButtonTooltip
          : viewData.floating
          ? l10n.agentChat_hideFloating
          : MaterialLocalizations.of(context).closeButtonTooltip,
      onPressed: viewData.onClose ?? commands.collapse,
    );
    final windowAction = _windowAction(l10n);
    final windowActionInline =
        windowAction != null && _fitsInlineWindowAction(context);
    final extent = context.interactionPolicy.minimumControlExtent;
    final historyInline =
        viewData.width >=
        WorkspacePanelHeader.chromeWidth(hasLeading: true) +
            extent * (expand != null || windowActionInline ? 5 : 4) +
            48;
    final historyBelow = !historyInline && !fullScreenLayout;
    final header = WorkspacePanelHeader(
      key: ValueKey(
        fullScreenLayout
            ? 'agent-chat-mobile-header'
            : viewData.compactWidth
            ? 'agent-chat-compact-header'
            : 'agent-chat-desktop-header',
      ),
      leading: fullScreenLayout
          ? TextFieldTapRegion(child: collapseButton)
          : collapseButton,
      icon: Icons.auto_awesome_rounded,
      title: Text(
        l10n.creation_ai,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      actions: [
        if (historyInline)
          SizedBox(width: extent, child: _sessionSelector(context)),
        if (expand != null)
          _HeaderIconButton(
            key: const ValueKey('generation-agent-expand'),
            icon: Icons.open_in_full_rounded,
            tooltip: l10n.promptAssistant_expandAssistant,
            onPressed: expand,
          ),
        if (windowActionInline)
          _HeaderIconButton(
            key: ValueKey('agent-chat-${windowAction.id}'),
            icon: windowAction.icon,
            tooltip: windowAction.label,
            onPressed: windowAction.onPressed,
          ),
        _newSessionButton(context, mobile: fullScreenLayout),
        _moreMenu(
          context,
          l10n,
          historyInMenu: !historyInline && !historyBelow,
          overflowWindowAction: windowActionInline ? null : windowAction,
        ),
      ],
    );
    final chrome = historyBelow
        ? Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [header, _sessionSelector(context)],
          )
        : expand == null
        ? header
        : Column(
            key: const ValueKey('generation-agent-sheet'),
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 2),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.outline,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: const SizedBox(width: 34, height: 4),
                ),
              ),
              header,
            ],
          );
    return viewData.headerWrapper?.call(chrome) ?? chrome;
  }

  Widget _generationCanvasHeader(BuildContext context) => Padding(
    key: const ValueKey('agent-chat-mobile-header'),
    padding: const EdgeInsets.symmetric(horizontal: 8),
    child: TextFieldTapRegion(
      child: Row(
        children: [
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: AgentChatConfigurationControl.forPanel(
                viewData: viewData,
                commands: commands,
                inputFocus: inputFocus,
                showModelName: true,
              ),
            ),
          ),
          SizedBox(
            width: context.interactionPolicy.minimumControlExtent,
            child: _sessionSelector(context),
          ),
          _newSessionButton(context, mobile: true),
        ],
      ),
    ),
  );

  Widget _newSessionButton(BuildContext context, {required bool mobile}) =>
      _HeaderIconButton(
        key: ValueKey(
          mobile ? 'agent-chat-mobile-new-session' : 'agent-chat-new-session',
        ),
        icon: Icons.add,
        tooltip: context.l10n.agentChat_newChat,
        onPressed: viewData.sessionActionsEnabled ? commands.newSession : null,
      );

  _WindowAction? _windowAction(AppLocalizations l10n) {
    if (viewData.onDock case final onDock?) {
      return _WindowAction(
        id: 'dock',
        icon: Icons.view_sidebar_outlined,
        label: l10n.agentChat_dockToSidePanel,
        onPressed: onDock,
      );
    }
    if (viewData.onPopOut case final onPopOut?) {
      return _WindowAction(
        id: 'pop-out',
        icon: Icons.picture_in_picture_alt_outlined,
        label: l10n.agentChat_popOutFloating,
        onPressed: onPopOut,
      );
    }
    return null;
  }

  // Below a readable title width the placement entry moves into the overflow
  // menu, so narrow docks never overflow and never lose the action.
  bool _fitsInlineWindowAction(BuildContext context) {
    const minimumTitleWidth = 72.0;
    final extent = context.interactionPolicy.minimumControlExtent;
    final occupied =
        WorkspacePanelHeader.chromeWidth(hasLeading: true) + extent * 4;
    return viewData.width - occupied >= minimumTitleWidth;
  }

  Widget _moreMenu(
    BuildContext context,
    AppLocalizations l10n, {
    required bool historyInMenu,
    _WindowAction? overflowWindowAction,
  }) {
    final hasActiveSession = viewData.state.sessions.any(
      (session) => session.id == viewData.state.activeSessionId,
    );
    final colors = Theme.of(context).colorScheme;
    return LocalMenuAnchor(
      useRootOverlay: true,
      style: const MenuStyle(minimumSize: WidgetStatePropertyAll(Size(220, 0))),
      builder: (_, menu, _) => CompactIconButton(
        key: ValueKey(
          viewData.fullScreen
              ? 'agent-chat-mobile-more'
              : viewData.compactWidth
              ? 'agent-chat-compact-more'
              : 'agent-chat-desktop-more',
        ),
        icon: Icons.more_vert_rounded,
        tooltip: l10n.agentChat_moreActions,
        onPressed: () => menu.isOpen ? menu.close() : menu.open(),
      ),
      menuChildren: [
        if (historyInMenu && viewData.sessionActionsEnabled)
          MenuItemButton(
            onPressed: () => _sessionSelector(context).showHistory(context),
            leadingIcon: const Icon(Icons.history),
            child: Text(l10n.workspace_history),
          ),
        if (hasActiveSession && viewData.sessionActionsEnabled) ...[
          MenuItemButton(
            onPressed: () => commands.moreAction(AgentChatMoreAction.rename),
            leadingIcon: const Icon(Icons.edit_outlined),
            child: Text(l10n.common_rename),
          ),
          MenuItemButton(
            onPressed: () => commands.moreAction(AgentChatMoreAction.compact),
            leadingIcon: const Icon(Icons.compress_rounded),
            child: Text(l10n.agentChat_compact),
          ),
          MenuItemButton(
            onPressed: () => commands.moreAction(AgentChatMoreAction.delete),
            leadingIcon: Icon(
              Icons.delete_outline_rounded,
              color: colors.error,
            ),
            child: Text(l10n.common_delete),
          ),
          const Divider(),
        ],
        if (overflowWindowAction != null)
          MenuItemButton(
            key: ValueKey('agent-chat-menu-${overflowWindowAction.id}'),
            onPressed: overflowWindowAction.onPressed,
            leadingIcon: Icon(overflowWindowAction.icon),
            child: Text(overflowWindowAction.label),
          ),
        MenuItemButton(
          onPressed: () => _openAgentSettings(context),
          leadingIcon: const Icon(Icons.settings_outlined),
          child: Text(l10n.settings_agent),
        ),
      ],
    );
  }

  void _openAgentSettings(BuildContext context) =>
      openAgentChatSettings(context, viewData);

  AgentChatSessionPicker _sessionSelector(BuildContext context) {
    final state = viewData.state;
    return AgentChatSessionPicker(
      key: const ValueKey('agent-chat-session-selector'),
      sessions: [
        for (final session in state.sessions)
          AgentChatSessionOption(
            id: session.id,
            name: session.name,
            updatedAt: session.updatedAt,
          ),
      ],
      activeSessionId: state.activeSessionId,
      enabled: viewData.sessionActionsEnabled,
      touchOptimized: context.interactionPolicy.shouldExposeTouchAlternatives,
      compactTitle: true,
      onSelect: commands.selectSession,
      onNew: commands.newSession,
      onRename: commands.renameSession,
      onDelete: commands.deleteSession,
    );
  }
}

@immutable
class _WindowAction {
  const _WindowAction({
    required this.id,
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final String id;
  final IconData icon;
  final String label;
  final VoidCallback onPressed;
}

class _HeaderIconButton extends StatelessWidget {
  const _HeaderIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    icon: Icon(icon, size: 22),
    tooltip: tooltip,
    onPressed: onPressed,
    padding: EdgeInsets.zero,
    constraints: BoxConstraints.tightFor(
      width: context.interactionPolicy.minimumControlExtent,
      height: context.interactionPolicy.minimumControlExtent,
    ),
  );
}

void openAgentChatSettings(
  BuildContext context,
  AgentChatPanelViewData viewData,
) {
  final callback = viewData.onOpenSettings;
  if (callback != null) {
    callback();
    return;
  }
  if (viewData.fullScreen) {
    SettingsScreen.openAgentSection(context);
    return;
  }
  context.go('${AppRoutes.settings}?section=agent');
}

String agentPermissionModeLabel(
  AppLocalizations l10n,
  AgentPermissionMode mode,
) => switch (mode) {
  AgentPermissionMode.safe => l10n.agentChat_permissionSafe,
  AgentPermissionMode.askBeforeSensitiveActions => l10n.agentChat_permissionAsk,
  AgentPermissionMode.fullAccess => l10n.agentChat_permissionFull,
  AgentPermissionMode.autopilot => l10n.agentChat_permissionAutopilot,
};

String agentPermissionModeDescription(
  AppLocalizations l10n,
  AgentPermissionMode mode,
) => switch (mode) {
  AgentPermissionMode.safe => l10n.agentChat_permissionSafeDescription,
  AgentPermissionMode.askBeforeSensitiveActions =>
    l10n.agentChat_permissionAskDescription,
  AgentPermissionMode.fullAccess => l10n.agentChat_permissionFullDescription,
  AgentPermissionMode.autopilot =>
    l10n.agentChat_permissionAutopilotDescription,
};
