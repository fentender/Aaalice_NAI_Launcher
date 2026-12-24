import 'package:flutter/material.dart';

import '../layouts/interaction_policy.dart';
import '../theme/design_tokens.dart';
import '../theme/semantic_theme.dart';
import '../theme/theme_extension.dart';
import 'ink_host.dart';

/// Shared deep surface for editable controls.
///
/// Focus is expressed with a crisp outer outline rather than an inner glow or
/// shadow. The stroke is painted inside the existing bounds, so state changes
/// never alter layout.
class InputSurfaceContainer extends StatelessWidget {
  const InputSurfaceContainer({
    super.key,
    required this.child,
    this.borderRadius,
    this.width,
    this.height,
    this.constraints,
    this.enabled,
    this.backgroundColor,
    this.borderColor,
    this.focusedBorderColor,
    this.borderWidth = 0,
    this.padding,
    this.preserveContentExtent = false,
    this.hasError = false,
    this.isFocused = false,
    this.keyboardFocusOnly = false,
  });

  final Widget child;
  final double? borderRadius;
  final double? width;
  final double? height;
  final BoxConstraints? constraints;
  final bool? enabled;
  final Color? backgroundColor;
  final Color? borderColor;
  final Color? focusedBorderColor;
  final double borderWidth;
  final EdgeInsetsGeometry? padding;

  /// 边框绘制在内容区域内，不额外占用控件的触控尺寸。
  final bool preserveContentExtent;
  final bool hasError;
  final bool isFocused;
  // Editable fields indicate the active input even after a pointer click;
  // selectors only need a focus outline during keyboard navigation.
  final bool keyboardFocusOnly;

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      child: Builder(
        builder: (focusContext) => _buildSurface(
          context,
          isFocused || Focus.of(focusContext).hasFocus,
        ),
      ),
    );
  }

  Widget _buildSurface(BuildContext context, bool focused) {
    focused =
        focused &&
        (!keyboardFocusOnly ||
            context.interactionPolicy.keyboardNavigationActive);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final tokens = theme.appTheme;
    final isEnabled = enabled ?? true;
    final showsRestingBorder = borderWidth > 0;
    final effectiveBorderColor = !isEnabled
        ? showsRestingBorder
              ? (borderColor ?? colors.outlineVariant).withValues(alpha: 0.18)
              : Colors.transparent
        : hasError
        ? (borderColor ?? colors.error).withValues(alpha: focused ? 0.9 : 0.62)
        : focused
        ? focusedBorderColor ?? colors.primary.withValues(alpha: 0.68)
        : showsRestingBorder
        ? (borderColor ?? colors.outlineVariant).withValues(alpha: 0.4)
        : Colors.transparent;
    final effectiveBorderWidth = showsRestingBorder ? borderWidth : 1.0;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : tokens.fastDuration;
    final radius = BorderRadius.circular(borderRadius ?? tokens.controlRadius);
    final stroke = Border.all(
      color: effectiveBorderColor,
      width: effectiveBorderWidth,
      strokeAlign: BorderSide.strokeAlignInside,
    );

    return Container(
      width: width,
      height: height,
      constraints: constraints,
      child: AnimatedContainer(
        duration: duration,
        curve: tokens.standardCurve,
        clipBehavior: Clip.antiAlias,
        padding: padding,
        decoration: BoxDecoration(
          color:
              backgroundColor ?? theme.semantic.surface(AppSurfaceRole.input),
          borderRadius: radius,
          border: preserveContentExtent ? null : stroke,
        ),
        foregroundDecoration: preserveContentExtent
            ? BoxDecoration(borderRadius: radius, border: stroke)
            : null,
        child: InkHost(child: child),
      ),
    );
  }
}

/// 保持清除动作的触控目标和提示一致，输入所有者决定何时清除。
class ClearInputButton extends StatelessWidget {
  const ClearInputButton({
    super.key,
    required this.onPressed,
    this.tooltip,
    this.extent,
  });

  final VoidCallback onPressed;
  final String? tooltip;
  final double? extent;

  static double extentOf(BuildContext context) {
    final interaction = context.interactionPolicy;
    return interaction.touchAvailable ? interaction.minimumControlExtent : 32;
  }

  @override
  Widget build(BuildContext context) {
    final size = extent ?? extentOf(context);
    return IconButton(
      onPressed: onPressed,
      icon: const Icon(Icons.close_rounded, size: DesignTokens.iconSm),
      tooltip: tooltip ?? MaterialLocalizations.of(context).deleteButtonTooltip,
      style: const ButtonStyle(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.standard,
      ),
      constraints: BoxConstraints.tightFor(width: size, height: size),
      padding: EdgeInsets.zero,
    );
  }
}
