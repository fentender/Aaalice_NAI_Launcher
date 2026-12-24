import 'package:flutter/material.dart';

import '../layouts/interaction_policy.dart';
import '../shortcut_hint.dart';
import '../theme/design_tokens.dart';
import '../theme/semantic_theme.dart';
import '../theme/theme_extension.dart';

/// 工具栏紧凑操作。
///
/// 默认态不绘制完整边框；激活、危险、悬停和键盘焦点通过语义色面表达。
class CompactIconButton extends StatelessWidget {
  const CompactIconButton({
    super.key,
    required this.icon,
    this.label,
    this.trailingIcon,
    this.tooltip,
    this.onPressed,
    this.isActive = false,
    this.toggleable = false,
    this.isDanger = false,
    this.isLoading = false,
    this.shortcutId,
  });

  final IconData icon;
  final String? label;
  final IconData? trailingIcon;
  final String? tooltip;
  final VoidCallback? onPressed;
  final bool isActive;

  /// 为 true 时 [isActive] 同时作为读屏的开关状态
  final bool toggleable;
  final bool isDanger;
  final bool isLoading;
  final String? shortcutId;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final interaction = context.interactionPolicy;
    final colorScheme = theme.colorScheme;
    final semantic = theme.semantic;
    final selected = semantic.state(AppStateRole.selected);
    final disabled = semantic.state(AppStateRole.disabled);
    final extent = interaction.minimumControlExtent;
    final message = tooltip ?? label;
    final enabled = onPressed != null && !isLoading;
    final hasLabel = label?.isNotEmpty ?? false;

    Color foreground(Set<WidgetState> states) {
      if (states.contains(WidgetState.disabled)) {
        return disabled.foreground;
      }
      if (isDanger) return colorScheme.error;
      if (isActive) return selected.foreground;
      return colorScheme.onSurfaceVariant;
    }

    Color background(Set<WidgetState> states) {
      if (states.contains(WidgetState.disabled)) return Colors.transparent;
      if (isActive) {
        return interaction.isControlHighlighted(states)
            ? selected.background
            : selected.background.withValues(alpha: 0.72);
      }
      if (isDanger) {
        return interaction.isControlHighlighted(states)
            ? semantic.state(AppStateRole.error).background
            : Colors.transparent;
      }
      if (states.contains(WidgetState.pressed)) {
        return colorScheme.surfaceContainerHighest;
      }
      if (states.contains(WidgetState.hovered) ||
          interaction.isFocusVisible(states)) {
        return colorScheme.surfaceContainerHigh;
      }
      return Colors.transparent;
    }

    final style = ButtonStyle(
      foregroundColor: WidgetStateProperty.resolveWith(foreground),
      backgroundColor: WidgetStateProperty.resolveWith(background),
      overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      side: const WidgetStatePropertyAll(BorderSide.none),
      elevation: const WidgetStatePropertyAll(0),
      minimumSize: WidgetStatePropertyAll(Size(hasLabel ? 0 : extent, 36)),
      padding: WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: hasLabel ? 10 : 8, vertical: 6),
      ),
      tapTargetSize: MaterialTapTargetSize.padded,
      visualDensity: interaction.touchAvailable
          ? VisualDensity.standard
          : VisualDensity.compact,
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(theme.appTheme.controlRadius),
        ),
      ),
    );

    final iconWidget = isLoading
        ? SizedBox.square(
            dimension: DesignTokens.iconSm,
            child: ExcludeSemantics(
              child: CircularProgressIndicator(
                value: MediaQuery.disableAnimationsOf(context) ? 0.75 : null,
                strokeWidth: 2,
              ),
            ),
          )
        : Icon(icon, size: DesignTokens.iconSm);

    Widget button;
    if (hasLabel) {
      button = TextButton.icon(
        onPressed: enabled ? onPressed : null,
        style: style,
        icon: iconWidget,
        label: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 受限宽度下换行；无界时（横向滚动工具栏）仍按自然宽度排布
            Flexible(child: Text(label!)),
            if (trailingIcon != null) ...[
              const SizedBox(width: 4),
              Icon(trailingIcon, size: 18),
            ],
          ],
        ),
      );
    } else {
      button = IconButton(
        onPressed: enabled ? onPressed : null,
        style: style,
        icon: iconWidget,
        tooltip: shortcutId == null ? message : null,
      );
    }

    if (shortcutId case final id?) {
      button = ShortcutHintScope.wrap(
        context,
        message: message ?? '',
        shortcutId: id,
        child: button,
      );
    } else if (hasLabel && message != null && message != label) {
      button = Tooltip(message: message, child: button);
    }

    if (toggleable) {
      // 按钮自成语义节点，外包 Semantics 须合并才能落到按钮上
      button = MergeSemantics(
        child: Semantics(toggled: isActive, child: button),
      );
    }

    return button;
  }
}
