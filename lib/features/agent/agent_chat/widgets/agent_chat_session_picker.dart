import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../../../../design_system/collection_controls.dart';
import '../../../../design_system/components/compact_icon_button.dart';
import '../../../../design_system/components/local_menu_anchor.dart';
import '../../../../design_system/components/themed_button.dart';

import '../../../../l10n/app_localizations.dart';
import '../../../../design_system/layouts/adaptive_presenter.dart';
import '../../../../design_system/theme/theme_extension.dart';

class AgentChatSessionOption {
  const AgentChatSessionOption({
    required this.id,
    required this.name,
    this.updatedAt,
  });

  final String id;
  final String name;
  final DateTime? updatedAt;
}

class AgentChatSessionPicker extends StatefulWidget {
  const AgentChatSessionPicker({
    super.key,
    required this.sessions,
    required this.activeSessionId,
    required this.enabled,
    required this.onSelect,
    required this.onNew,
    required this.onRename,
    required this.onDelete,
    this.touchOptimized = false,
    this.compactTitle = false,
  });

  final List<AgentChatSessionOption> sessions;
  final String activeSessionId;
  final bool enabled;
  final bool touchOptimized;
  final bool compactTitle;
  final Future<void> Function(String id) onSelect;
  final Future<void> Function() onNew;
  final Future<void> Function(String id) onRename;
  final Future<void> Function(String id) onDelete;

  Future<void> showHistory(BuildContext context) async {
    await AdaptivePresenter.showPicker<void>(
      context: context,
      initialChildSize: 0.78,
      width: 480,
      maxCenteredHeight: 520,
      builder: (context, scrollController) => _pickerBody(
        onClose: () => Navigator.of(context).pop(),
        dense: false,
        scrollController: scrollController,
      ),
    );
  }

  Widget _pickerBody({
    required VoidCallback onClose,
    required bool dense,
    ScrollController? scrollController,
  }) => _AgentChatSessionPickerBody(
    sessions: sessions,
    activeSessionId: activeSessionId,
    onSelect: onSelect,
    onNew: onNew,
    onRename: onRename,
    onDelete: onDelete,
    onClose: onClose,
    dense: dense,
    scrollController: scrollController,
  );

  @override
  State<AgentChatSessionPicker> createState() => _AgentChatSessionPickerState();
}

class _AgentChatSessionPickerState extends State<AgentChatSessionPicker> {
  final MenuController _menuController = MenuController();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final active = widget.sessions
        .where((item) => item.id == widget.activeSessionId)
        .firstOrNull;
    final title = active == null || active.name.isEmpty
        ? l10n.agentChat_untitled
        : active.name;
    final radius = BorderRadius.circular(theme.appTheme.controlRadius);
    final trigger = SizedBox(
      height: 48,
      child: Semantics(
        button: true,
        enabled: widget.enabled,
        label: widget.compactTitle
            ? '${l10n.workspace_history} · $title'
            : title,
        child: Material(
          color: widget.compactTitle
              ? Colors.transparent
              : theme.colorScheme.surfaceContainer,
          borderRadius: radius,
          child: InkWell(
            onTap: widget.enabled ? () => _open(context) : null,
            borderRadius: radius,
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: widget.compactTitle ? 8 : 12,
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  if (widget.compactTitle && constraints.maxWidth < 76) {
                    return Tooltip(
                      message: l10n.workspace_history,
                      child: const FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Icon(Icons.history, size: 18),
                      ),
                    );
                  }
                  if (widget.compactTitle) {
                    return Tooltip(
                      message: title,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Flexible(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(l10n.generation_history),
                            ),
                          ),
                          const SizedBox(width: 6),
                          const Icon(Icons.history, size: 18),
                        ],
                      ),
                    );
                  }
                  final showLeading = constraints.maxWidth >= 64;
                  final showChevron = constraints.maxWidth >= 28;
                  return Row(
                    children: [
                      if (showLeading) ...[
                        const Icon(Icons.forum_outlined, size: 18),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (showChevron) ...[
                        const SizedBox(width: 4),
                        Icon(
                          Icons.expand_more_rounded,
                          size: 20,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ],
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    if (widget.touchOptimized) return trigger;

    final viewport = MediaQuery.sizeOf(context);
    final menuWidth = math.min(340.0, math.max(240.0, viewport.width - 24));
    final desiredMenuHeight = 112.0 + math.min(widget.sessions.length, 4) * 56;
    final availableMenuHeight = math.max(220.0, viewport.height - 96);
    final menuHeight = math.min(
      desiredMenuHeight.clamp(220.0, 360.0),
      availableMenuHeight,
    );
    return MenuAnchor(
      controller: _menuController,
      alignmentOffset: const Offset(0, 4),
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(
          theme.colorScheme.surfaceContainerHigh,
        ),
        padding: const WidgetStatePropertyAll(EdgeInsets.zero),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(theme.appTheme.menuRadius),
          ),
        ),
      ),
      menuChildren: [
        SizedBox(
          key: const ValueKey('agent-chat-session-menu'),
          width: menuWidth,
          height: menuHeight,
          child: widget._pickerBody(
            onClose: _menuController.close,
            dense: true,
          ),
        ),
      ],
      builder: (_, _, _) => trigger,
    );
  }

  Future<void> _open(BuildContext context) async {
    if (widget.touchOptimized) {
      await widget.showHistory(context);
    } else {
      _menuController.open();
    }
  }
}

class _AgentChatSessionPickerBody extends StatefulWidget {
  const _AgentChatSessionPickerBody({
    required this.sessions,
    required this.activeSessionId,
    required this.onSelect,
    required this.onNew,
    required this.onRename,
    required this.onDelete,
    required this.onClose,
    required this.dense,
    this.scrollController,
  });

  final List<AgentChatSessionOption> sessions;
  final String activeSessionId;
  final Future<void> Function(String id) onSelect;
  final Future<void> Function() onNew;
  final Future<void> Function(String id) onRename;
  final Future<void> Function(String id) onDelete;
  final VoidCallback onClose;
  final bool dense;
  final ScrollController? scrollController;

  @override
  State<_AgentChatSessionPickerBody> createState() =>
      _AgentChatSessionPickerBodyState();
}

class _AgentChatSessionPickerBodyState
    extends State<_AgentChatSessionPickerBody> {
  final _searchController = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    final query = _query.trim().toLowerCase();
    final filtered = query.isEmpty
        ? widget.sessions
        : widget.sessions
              .where((item) => item.name.toLowerCase().contains(query))
              .toList(growable: false);
    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: widget.dense
                ? const EdgeInsets.fromLTRB(12, 8, 8, 4)
                : const EdgeInsets.fromLTRB(12, 12, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: CollectionSearchField(
                    key: const ValueKey('agent-chat-session-search'),
                    controller: _searchController,
                    autofocus: widget.dense,
                    onChanged: (value) => setState(() => _query = value),
                    hintText: l10n.agentChat_searchSessions,
                    clearTooltip: l10n.common_clear,
                  ),
                ),
                if (!widget.dense) ...[
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: MaterialLocalizations.of(
                      context,
                    ).closeButtonTooltip,
                    onPressed: widget.onClose,
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ],
            ),
          ),
          Expanded(
            child: filtered.isEmpty
                ? ListView(
                    controller: widget.scrollController,
                    primary: false,
                    padding: const EdgeInsets.all(12),
                    children: [
                      Text(
                        l10n.agentChat_untitled,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  )
                : ListView.builder(
                    controller: widget.scrollController,
                    primary: false,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    itemCount: filtered.length,
                    itemBuilder: (context, index) {
                      final session = filtered[index];
                      final active = session.id == widget.activeSessionId;
                      return Material(
                        key: ValueKey(
                          'agent-chat-session-material-${session.id}',
                        ),
                        type: MaterialType.transparency,
                        child: ListTile(
                          dense: widget.dense,
                          visualDensity: widget.dense
                              ? const VisualDensity(vertical: -2)
                              : null,
                          minVerticalPadding: widget.dense ? 4 : null,
                          selected: active,
                          selectedTileColor: theme.colorScheme.primaryContainer
                              .withValues(alpha: 0.36),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(
                              theme.appTheme.controlRadius,
                            ),
                          ),
                          leading: Icon(
                            active
                                ? Icons.chat_bubble_rounded
                                : Icons.chat_bubble_outline_rounded,
                            size: 19,
                          ),
                          title: Text(
                            session.name.isEmpty
                                ? l10n.agentChat_untitled
                                : session.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: session.updatedAt == null
                              ? null
                              : Text(_formatTime(session.updatedAt!)),
                          trailing: LocalMenuAnchor(
                            menuChildren: [
                              MenuItemButton(
                                onPressed: () async {
                                  widget.onClose();
                                  await widget.onRename(session.id);
                                },
                                leadingIcon: const Icon(Icons.edit_outlined),
                                child: Text(l10n.common_rename),
                              ),
                              MenuItemButton(
                                onPressed: () async {
                                  widget.onClose();
                                  await widget.onDelete(session.id);
                                },
                                leadingIcon: Icon(
                                  Icons.delete_outline,
                                  color: theme.colorScheme.error,
                                ),
                                child: Text(l10n.common_delete),
                              ),
                            ],
                            builder: (_, menu, _) => CompactIconButton(
                              icon: Icons.more_vert_rounded,
                              tooltip: l10n.agentChat_moreActions,
                              onPressed: () =>
                                  menu.isOpen ? menu.close() : menu.open(),
                            ),
                          ),
                          onTap: () async {
                            widget.onClose();
                            if (!active) await widget.onSelect(session.id);
                          },
                        ),
                      );
                    },
                  ),
          ),
          Padding(
            padding: EdgeInsets.all(widget.dense ? 12 : 16),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: widget.dense ? 0 : 48),
              child: ThemedButton(
                compact: widget.dense,
                onPressed: () async {
                  widget.onClose();
                  await widget.onNew();
                },
                icon: const Icon(Icons.add_comment_outlined),
                label: Text(l10n.agentChat_newChat),
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _formatTime(DateTime value) {
    final local = value.toLocal();
    final now = DateTime.now();
    if (local.year == now.year &&
        local.month == now.month &&
        local.day == now.day) {
      return '${local.hour.toString().padLeft(2, '0')}:'
          '${local.minute.toString().padLeft(2, '0')}';
    }
    return '${local.year}/${local.month.toString().padLeft(2, '0')}/'
        '${local.day.toString().padLeft(2, '0')}';
  }
}
