import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/app_localizations.dart';
import '../layouts/interaction_policy.dart';
import '../shortcut_hint.dart';
import '../theme/design_tokens.dart';
import '../theme/semantic_theme.dart';

enum ThemedButtonStyle { filled, outlined, text, destructive }

/// 项目统一按钮入口。
///
/// 所有风格复用 Material 的焦点、键盘和语义状态；`outlined` 在全局主题中
/// 表现为低强调 tonal action，不再生成高对比空心框。
class ThemedButton extends StatelessWidget {
  const ThemedButton({
    super.key,
    required this.onPressed,
    required this.label,
    this.icon,
    this.style = ThemedButtonStyle.filled,
    this.compact = false,
    this.isLoading = false,
    this.tooltip,
    this.shortcutId,
  });

  final VoidCallback? onPressed;
  final Widget? icon;
  final Widget label;
  final ThemedButtonStyle style;

  /// 工具栏与页脚使用紧凑内边距，最小命中区由当前输入策略决定。
  final bool compact;
  final bool isLoading;
  final String? tooltip;
  final String? shortcutId;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final effectiveOnPressed = isLoading || onPressed == null
        ? null
        : () {
            HapticFeedback.lightImpact();
            onPressed!();
          };
    final content = _ThemedButtonContent(
      isLoading: isLoading,
      loadingColor: theme.colorScheme.onSurfaceVariant,
      icon: icon,
      label: label,
    );

    final compactStyle = compact
        ? ButtonStyle(
            minimumSize: WidgetStatePropertyAll(
              Size(0, context.interactionPolicy.minimumControlExtent),
            ),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            visualDensity: VisualDensity.standard,
            padding: const WidgetStatePropertyAll(
              EdgeInsets.symmetric(
                horizontal: DesignTokens.spacingSm,
                vertical: DesignTokens.spacingXs,
              ),
            ),
          )
        : null;
    final error = theme.semantic.state(AppStateRole.error);
    Widget button = switch (style) {
      ThemedButtonStyle.filled => FilledButton(
        onPressed: effectiveOnPressed,
        style: compactStyle,
        child: content,
      ),
      ThemedButtonStyle.outlined => OutlinedButton(
        onPressed: effectiveOnPressed,
        style: compactStyle,
        child: content,
      ),
      ThemedButtonStyle.text => TextButton(
        onPressed: effectiveOnPressed,
        style: compactStyle,
        child: content,
      ),
      ThemedButtonStyle.destructive => FilledButton(
        onPressed: effectiveOnPressed,
        style: FilledButton.styleFrom(
          foregroundColor: error.foreground,
          backgroundColor: error.background,
        ).merge(compactStyle),
        child: content,
      ),
    };

    if (isLoading) {
      button = MergeSemantics(
        child: Semantics(
          liveRegion: true,
          value: AppLocalizations.of(context)?.common_loading,
          child: button,
        ),
      );
    }

    if (shortcutId case final id?) {
      return ShortcutHintScope.wrap(
        context,
        message: tooltip ?? '',
        shortcutId: id,
        child: button,
      );
    }
    if (tooltip != null) {
      return Tooltip(message: tooltip!, child: button);
    }
    return button;
  }
}

class _ThemedButtonContent extends StatelessWidget {
  const _ThemedButtonContent({
    required this.isLoading,
    required this.loadingColor,
    required this.icon,
    required this.label,
  });

  final bool isLoading;
  final Color loadingColor;
  final Widget? icon;
  final Widget label;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final hasLeading = isLoading || icon != null;
        final leading = isLoading
            ? RepaintBoundary(
                child: SizedBox.square(
                  dimension: 16,
                  child: ExcludeSemantics(
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      value: MediaQuery.disableAnimationsOf(context)
                          ? 0.75
                          : null,
                      color: loadingColor,
                    ),
                  ),
                ),
              )
            : icon;
        final labelWidget = DefaultTextStyle.merge(
          textAlign: TextAlign.center,
          child: label,
        );

        return Row(
          mainAxisSize: constraints.hasBoundedWidth
              ? MainAxisSize.max
              : MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (hasLeading) ...[
              leading!,
              const SizedBox(width: DesignTokens.spacingXs),
            ],
            if (constraints.hasBoundedWidth)
              Flexible(child: labelWidget)
            else
              labelWidget,
          ],
        );
      },
    );
  }
}
