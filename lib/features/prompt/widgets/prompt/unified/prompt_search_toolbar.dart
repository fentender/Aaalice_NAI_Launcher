import 'package:flutter/material.dart';
import 'package:nai_launcher/shared/utils/localization_extension.dart';

import '../../../../../design_system/collection_controls.dart';
import '../../../../../design_system/components/compact_icon_button.dart';
import '../../../../../design_system/components/themed_input.dart';
import '../../../../../design_system/layouts/interaction_policy.dart';

/// 提示词输入框的搜索与替换悬浮工具栏。
class PromptSearchToolbar extends StatelessWidget {
  const PromptSearchToolbar({
    super.key,
    required this.canReplace,
    required this.replaceVisible,
    required this.searchController,
    required this.searchFocusNode,
    required this.replaceController,
    required this.replaceFocusNode,
    required this.matchCount,
    required this.activeMatchIndex,
    required this.canRunReplace,
    required this.onToggleReplaceVisible,
    required this.onPreviousMatch,
    required this.onNextMatch,
    required this.onClose,
    required this.onReplaceActive,
    required this.onReplaceAll,
  });

  final bool canReplace;
  final bool replaceVisible;
  final TextEditingController searchController;
  final FocusNode searchFocusNode;
  final TextEditingController replaceController;
  final FocusNode replaceFocusNode;
  final int matchCount;
  final int activeMatchIndex;
  final bool canRunReplace;
  final VoidCallback onToggleReplaceVisible;
  final VoidCallback onPreviousMatch;
  final VoidCallback onNextMatch;
  final VoidCallback onClose;
  final VoidCallback onReplaceActive;
  final VoidCallback onReplaceAll;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final showReplaceRow = canReplace && replaceVisible;

    return Align(
      alignment: Alignment.centerRight,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: canReplace ? 400 : 360),
        child: Material(
          elevation: 0,
          color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(12),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (canReplace)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: CompactIconButton(
                      key: const ValueKey('prompt_input_replace_toggle'),
                      icon: replaceVisible
                          ? Icons.keyboard_arrow_down
                          : Icons.keyboard_arrow_right,
                      tooltip: context.l10n.prompt_replaceToggle,
                      isActive: replaceVisible,
                      toggleable: true,
                      onPressed: onToggleReplaceVisible,
                    ),
                  ),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildSearchRow(context, theme, colorScheme),
                      if (showReplaceRow) ...[
                        const SizedBox(height: 6),
                        _buildReplaceRow(context),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSearchRow(
    BuildContext context,
    ThemeData theme,
    ColorScheme colorScheme,
  ) {
    final total = matchCount;
    final current = total == 0 ? 0 : activeMatchIndex + 1;

    final field = CollectionSearchField(
      key: const ValueKey('prompt_input_search_field'),
      controller: searchController,
      focusNode: searchFocusNode,
      hintText: context.l10n.prompt_searchHint,
      clearTooltip: context.l10n.common_clear,
      onClear: () {
        searchController.clear();
        searchFocusNode.requestFocus();
      },
      onSubmitted: (_) => onNextMatch(),
    );
    final actions = Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 2,
      children: [
        Text(
          context.l10n.prompt_searchMatchCount(current, total),
          style: theme.textTheme.labelMedium?.copyWith(
            color: total == 0 && searchController.text.isNotEmpty
                ? colorScheme.error
                : colorScheme.onSurfaceVariant,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        CompactIconButton(
          icon: Icons.keyboard_arrow_up,
          tooltip: context.l10n.prompt_searchPrevious,
          onPressed: total == 0 ? null : onPreviousMatch,
        ),
        CompactIconButton(
          icon: Icons.keyboard_arrow_down,
          tooltip: context.l10n.prompt_searchNext,
          onPressed: total == 0 ? null : onNextMatch,
        ),
        CompactIconButton(
          icon: Icons.close,
          tooltip: context.l10n.prompt_searchClose,
          onPressed: onClose,
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final controlExtent = context.interactionPolicy.minimumControlExtent;
        final scaledFont = MediaQuery.textScalerOf(context).scale(14);
        if (scaledFont >= 20 || constraints.maxWidth < controlExtent * 6) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [field, const SizedBox(height: 4), actions],
          );
        }
        return Row(
          children: [Expanded(child: field), const SizedBox(width: 8), actions],
        );
      },
    );
  }

  Widget _buildReplaceRow(BuildContext context) {
    final field = ThemedInput(
      key: const ValueKey('prompt_input_replace_field'),
      controller: replaceController,
      focusNode: replaceFocusNode,
      hintText: context.l10n.prompt_replaceHint,
      prefixIcon: const Icon(Icons.find_replace, size: 18),
      textInputAction: TextInputAction.done,
      onSubmitted: (_) => onReplaceActive(),
    );
    final actions = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        CompactIconButton(
          key: const ValueKey('prompt_input_replace_current'),
          icon: Icons.find_replace,
          tooltip: context.l10n.prompt_replaceCurrent,
          onPressed: canRunReplace ? onReplaceActive : null,
        ),
        CompactIconButton(
          key: const ValueKey('prompt_input_replace_all'),
          icon: Icons.done_all,
          tooltip: context.l10n.prompt_replaceAll,
          onPressed: canRunReplace ? onReplaceAll : null,
        ),
      ],
    );
    if (MediaQuery.textScalerOf(context).scale(14) >= 20) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          field,
          Align(alignment: Alignment.centerRight, child: actions),
        ],
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Expanded(child: field),
        const SizedBox(width: 2),
        actions,
      ],
    );
  }
}
