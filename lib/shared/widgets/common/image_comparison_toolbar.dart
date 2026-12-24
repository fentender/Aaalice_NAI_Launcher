import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../utils/localization_extension.dart';
import '../../../design_system/layouts/interaction_policy.dart';
import '../../../design_system/theme/core/layered_surface_style.dart';
import 'themed_switch.dart';

/// Fixed comparison controls, kept outside the transformed image subtree.
class ImageComparisonToolbar extends StatelessWidget {
  const ImageComparisonToolbar({
    super.key,
    required this.followMouse,
    required this.onFollowMouseChanged,
    required this.showZoom,
    required this.scale,
    required this.actualPixelScale,
    required this.onScaleChanged,
    required this.canUseActualPixels,
  });

  static const double _controlExtent = 44;
  static const double _horizontalPadding = 12;
  static const double _verticalPadding = 6;
  static const double _followLabelPadding = 10;
  static const double _followLabelGap = 4;

  static const double _directionInset = 6;

  static String _edited(BuildContext context) =>
      '← ${context.l10n.studio_after}';
  static String _original(BuildContext context) =>
      '${context.l10n.editor_original} →';

  /// 预览卡片与实际工具栏共用测量结果。触屏只显示方向提示。
  static Size singleRowSize(BuildContext context) {
    if (context.interactionPolicy.usesTouchActionMenu) {
      // 方向提示能按卡片宽度缩放，预留一行文字高度即可，避免大字把竖图卡片撑宽。
      final edited = _labelSize(context, _edited(context));
      final original = _labelSize(context, _original(context));
      return Size(0, math.max(edited.height, original.height));
    }
    final follow = _labelSize(context, context.l10n.comparison_followMouse);
    return Size(
      follow.width.ceilToDouble() +
          _followLabelPadding +
          _followLabelGap +
          _controlExtent +
          _horizontalPadding * 2,
      math.max(_controlExtent, follow.height) + _verticalPadding * 2,
    );
  }

  static Size _labelSize(BuildContext context, String text) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: _labelStyle(Theme.of(context))),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: 1,
    )..layout();
    final size = painter.size;
    painter.dispose();
    return size;
  }

  static TextStyle _labelStyle(ThemeData theme) => theme.textTheme.labelMedium!
      .copyWith(color: theme.colorScheme.onSurfaceVariant);

  final bool followMouse;
  final ValueChanged<bool> onFollowMouseChanged;
  final bool showZoom;
  final double scale;
  final double actualPixelScale;
  final ValueChanged<double> onScaleChanged;
  final bool canUseActualPixels;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final touch = context.interactionPolicy.usesTouchActionMenu;
    final directions = Padding(
      padding: const EdgeInsets.symmetric(horizontal: _directionInset),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        textDirection: TextDirection.ltr,
        children: [
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(_edited(context), style: theme.textTheme.labelMedium),
            ),
          ),
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                _original(context),
                style: theme.textTheme.labelMedium,
              ),
            ),
          ),
        ],
      ),
    );
    if (touch && !showZoom) {
      return SizedBox(height: singleRowSize(context).height, child: directions);
    }
    final fit = (scale - 1).abs() < 0.001;
    final style = TextButton.styleFrom(
      foregroundColor: theme.colorScheme.onSurfaceVariant,
      minimumSize: const Size(_controlExtent, _controlExtent),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      textStyle: theme.textTheme.labelMedium,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
    );
    final follow = Semantics(
      toggled: followMouse,
      label: context.l10n.comparison_followMouse,
      child: Tooltip(
        message: context.l10n.comparison_followMouseHint,
        child: InkWell(
          key: const ValueKey('comparison-follow-mouse'),
          borderRadius: BorderRadius.circular(7),
          onTap: () => onFollowMouseChanged(!followMouse),
          child: Padding(
            padding: const EdgeInsets.only(left: _followLabelPadding),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    context.l10n.comparison_followMouse,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: _followLabelGap),
                ExcludeSemantics(
                  child: IgnorePointer(
                    child: SizedBox(
                      width: _controlExtent,
                      height: _controlExtent,
                      child: Center(
                        child: Transform.scale(
                          scale: 0.65,
                          child: ThemedSwitch(
                            value: followMouse,
                            onChanged: onFollowMouseChanged,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final zoom = Wrap(
      spacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              key: const ValueKey('comparison-zoom-out'),
              tooltip: context.l10n.editor_zoomOut,
              onPressed: () => onScaleChanged(scale / 1.25),
              iconSize: 16,
              icon: const Icon(Icons.remove),
            ),
            Flexible(
              child: Text(
                '${(scale / actualPixelScale * 100).round()}%',
                key: const ValueKey('comparison-zoom-value'),
                style: theme.textTheme.labelMedium,
              ),
            ),
            IconButton(
              key: const ValueKey('comparison-zoom-in'),
              tooltip: context.l10n.editor_zoomIn,
              onPressed: () => onScaleChanged(scale * 1.25),
              iconSize: 16,
              icon: const Icon(Icons.add),
            ),
          ],
        ),
        TextButton(
          key: const ValueKey('comparison-actual-pixels'),
          onPressed: canUseActualPixels
              ? () => onScaleChanged(actualPixelScale)
              : null,
          child: const Text('100%'),
        ),
        TextButton(
          key: const ValueKey('comparison-fit-window'),
          style: fit
              ? style.copyWith(
                  backgroundColor: WidgetStatePropertyAll(
                    controlSurfaceColor(theme.colorScheme),
                  ),
                  foregroundColor: WidgetStatePropertyAll(
                    theme.colorScheme.onSurface,
                  ),
                )
              : null,
          onPressed: () => onScaleChanged(1),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.fit_screen_rounded, size: 16),
              const SizedBox(width: 6),
              Flexible(child: Text(context.l10n.editor_fitToWindow)),
            ],
          ),
        ),
      ],
    );
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: _horizontalPadding,
          vertical: _verticalPadding,
        ),
        child: DefaultTextStyle(
          style: _labelStyle(theme),
          child: TextButtonTheme(
            data: TextButtonThemeData(style: style),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final stacked =
                    constraints.maxWidth <
                    460 * MediaQuery.textScalerOf(context).scale(1);
                if (stacked && showZoom) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      zoom,
                      if (touch)
                        directions
                      else
                        Align(alignment: Alignment.centerRight, child: follow),
                    ],
                  );
                }
                return Row(
                  children: [
                    if (showZoom) Expanded(child: zoom),
                    if (touch)
                      Expanded(child: directions)
                    else if (showZoom)
                      follow
                    else
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: follow,
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
