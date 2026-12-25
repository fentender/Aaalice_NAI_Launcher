import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../../../../../design_system/layouts/interaction_policy.dart';
import '../../../../../design_system/layouts/window_size_class.dart';
import '../../../../../design_system/theme/core/layered_surface_style.dart';
import '../../../../../design_system/theme/semantic_theme.dart';
import '../../../../../shared/utils/localization_extension.dart';

double parameterExtent(BuildContext context) =>
    context.adaptiveWindow.isCompact || context.interactionPolicy.touchAvailable
    ? 44
    : 40;

/// 只有同组参数允许在浮层打开时直接切换，其他控件仍由遮罩拦截。
class ParameterAction extends StatelessWidget {
  const ParameterAction({super.key, required this.open, required this.child});

  final VoidCallback? open;
  final Widget child;

  @override
  Widget build(BuildContext context) => MetaData(metaData: this, child: child);
}

/// 同一路由的参数共用点击区域。点另一个锚点直接交接，点其他区域只收起。
class ParameterMenu extends StatefulWidget {
  const ParameterMenu({
    super.key,
    required this.button,
    required this.content,
    this.width = 252,
  });

  final Widget Function(VoidCallback toggle) button;
  final Widget Function(VoidCallback close) content;
  final double width;

  @override
  State<ParameterMenu> createState() => _ParameterMenuState();
}

class ParameterButton extends StatelessWidget {
  const ParameterButton({
    super.key,
    required this.toggle,
    required this.label,
    this.icon,
    this.tooltip,
    this.onLongPress,
    this.locked = false,
    this.adjusted = false,
    this.emphasized = false,
    this.indicator = Icons.expand_more,
  });

  final VoidCallback? toggle;
  final String label;
  final Widget? icon;
  final String? tooltip;
  final VoidCallback? onLongPress;
  final bool locked;
  final bool adjusted;
  final bool emphasized;
  final IconData? indicator;

  Widget _caption(BuildContext context, ColorScheme colors) {
    // 标记左右预留同宽，确保文字本身对齐图标和整列点击区的中心。
    final markerWidth = icon == null ? 14.0 : 11.0;
    final marked = locked || indicator != null;
    final text = Text(
      label,
      semanticsLabel: indicator == null ? tooltip : null,
      style: TextStyle(fontSize: icon == null ? 13 : 12),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (marked && icon != null) SizedBox(width: markerWidth),
        if (icon == null)
          text
        else
          Flexible(
            child: FittedBox(fit: BoxFit.scaleDown, child: text),
          ),
        if (marked)
          SizedBox(
            width: markerWidth,
            child: Icon(
              locked ? Icons.lock_outline : indicator,
              size: locked || indicator == Icons.info_outline
                  ? 12
                  : markerWidth,
              color: locked
                  ? Theme.of(
                      context,
                    ).semantic.state(AppStateRole.locked).foreground
                  : colors.onSurfaceVariant,
              semanticLabel: locked ? context.l10n.studio_locked : null,
            ),
          ),
      ],
    );
  }

  Widget _column(BuildContext context, ColorScheme colors) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Stack(
        clipBehavior: Clip.none,
        children: [
          SizedBox.square(dimension: 20, child: Center(child: icon)),
          if (adjusted)
            PositionedDirectional(
              end: -6,
              top: 0,
              child: Icon(
                Icons.circle,
                size: 5,
                color: colors.primary,
                semanticLabel: context.l10n.creation_tuned,
              ),
            ),
        ],
      ),
      const SizedBox(height: 3),
      Flexible(child: _caption(context, colors)),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final extent = parameterExtent(context);
    final foreground = emphasized ? colors.primary : colors.onSurface;
    final button = TextButton(
      onPressed: toggle,
      onLongPress: onLongPress,
      style: TextButton.styleFrom(
        minimumSize: Size(extent, icon == null ? extent : 54),
        visualDensity: VisualDensity.standard,
        padding: icon == null
            ? const EdgeInsets.symmetric(horizontal: 2)
            : EdgeInsets.symmetric(
                vertical: 5,
                horizontal: emphasized
                    ? 4
                    : indicator == null
                    ? 2
                    : 0,
              ),
        foregroundColor: foreground,
        iconColor: icon == null ? colors.onSurfaceVariant : foreground,
        disabledIconColor: colors.onSurface.withValues(alpha: .38),
        backgroundBuilder: emphasized
            ? (context, states, child) => Stack(
                fit: StackFit.passthrough,
                children: [
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: colors.primary.withValues(alpha: .09),
                        border: Border.all(
                          color: colors.primary.withValues(alpha: .4),
                        ),
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                  ?child,
                ],
              )
            : null,
        shape: emphasized
            ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))
            : null,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      child: icon == null
          ? _caption(context, colors)
          : _column(context, colors),
    );
    if (tooltip == null) return button;
    return Tooltip(
      excludeFromSemantics: indicator == null,
      triggerMode: onLongPress == null ? null : TooltipTriggerMode.manual,
      message: [
        tooltip!,
        if (adjusted) context.l10n.creation_tuned,
        if (locked) context.l10n.studio_locked,
      ].join(' · '),
      child: button,
    );
  }
}

class ParameterChoice<T> extends StatelessWidget {
  const ParameterChoice({
    super.key,
    required this.value,
    required this.options,
    required this.changed,
    this.icon,
    this.label,
    this.tooltip,
    this.width = 252,
    this.onLongPress,
    this.locked = false,
    this.optionIcon,
    this.adjusted = false,
    this.infoOnly = false,
  });
  final T value;
  final Map<T, String> options;
  final ValueChanged<T> changed;
  final Widget? icon;
  final String? label;
  final String? tooltip;
  final double width;
  final VoidCallback? onLongPress;
  final bool locked;
  final Widget? Function(T)? optionIcon;
  final bool adjusted;
  final bool infoOnly;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ParameterMenu(
      width: width * MediaQuery.textScalerOf(context).scale(14) / 14,
      button: (toggle) => ParameterButton(
        toggle: toggle,
        icon: icon,
        label: label ?? options[value]!,
        tooltip: tooltip,
        indicator: infoOnly ? Icons.info_outline : Icons.expand_more,
        locked: locked,
        adjusted: adjusted,
        onLongPress: onLongPress,
      ),
      content: (close) => Padding(
        padding: const EdgeInsets.all(5),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final entry in options.entries)
              ListTile(
                enabled: !locked || entry.key == value,
                leading: optionIcon?.call(entry.key),
                minTileHeight: 46,
                minLeadingWidth: 22,
                horizontalTitleGap: 8,
                contentPadding: const EdgeInsets.symmetric(horizontal: 10),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(11),
                ),
                selected: entry.key == value,
                selectedColor: colors.onSurface,
                selectedTileColor: colors.surfaceContainerHighest,
                title: Text(entry.value),
                trailing: entry.key == value
                    ? Icon(Icons.check, size: 19, color: colors.primary)
                    : null,
                onTap: () {
                  close();
                  if (!infoOnly && !locked && value != entry.key) {
                    changed(entry.key);
                  }
                },
              ),
          ],
        ),
      ),
    );
  }
}

class _ParameterMenuState extends State<ParameterMenu> {
  static final _active = Expando<_ParameterMenuState>();
  final _portal = OverlayPortalController();
  final _menuFocus = FocusNode(debugLabel: 'ParameterMenu');
  LocalHistoryEntry? _entry;
  ModalRoute<Object?>? _route;

  void _close() => _entry?.remove();

  void _toggle() {
    if (_entry != null) {
      _close();
      return;
    }
    final route = ModalRoute.of(context)!;
    _active[route]?._close();
    _active[route] = this;
    _route = route;
    _entry = LocalHistoryEntry(
      onRemove: () {
        if (_active[route] == this) _active[route] = null;
        _entry = null;
        if (mounted) _portal.hide();
      },
    );
    route.addLocalHistoryEntry(_entry!);
    _portal.show();
    _menuFocus.requestFocus();
  }

  @override
  void dispose() {
    final route = _route;
    if (route != null && _active[route] == this) {
      _active[route] = null;
      final entry = _entry!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (route.isActive) entry.remove();
      });
    }
    _menuFocus.dispose();
    super.dispose();
  }

  // 画笔直接监听指针按下，手势竞争结束时再拦截已经太晚。
  void _outside(TapUpDetails tap) {
    final root = _route!.subtreeContext!.findRenderObject()! as RenderBox;
    final hit = BoxHitTestResult();
    root.hitTest(hit, position: root.globalToLocal(tap.globalPosition));
    final next = hit.path
        .map((entry) => entry.target)
        .whereType<RenderMetaData>()
        .map((target) => target.metaData)
        .where(
          (target) =>
              target is _ParameterMenuState || target is ParameterAction,
        )
        .firstOrNull;
    _close();
    if (next is _ParameterMenuState && next != this && next.mounted) {
      next._toggle();
    } else if (next is ParameterAction) {
      next.open?.call();
    }
  }

  @override
  Widget build(BuildContext context) => MetaData(
    metaData: this,
    child: OverlayPortal.overlayChildLayoutBuilder(
      controller: _portal,
      overlayChildBuilder: _overlay,
      child: widget.button(_toggle),
    ),
  );

  Widget _overlay(BuildContext context, OverlayChildLayoutInfo info) {
    final colors = Theme.of(context).colorScheme;
    final media = MediaQuery.of(context);
    final anchor = MatrixUtils.transformRect(
      info.childPaintTransform,
      Offset.zero & info.childSize,
    );
    final size = info.overlaySize;
    final left = media.padding.left + 6;
    final right = size.width - media.padding.right - 6;
    final width = math.min(widget.width, math.max(0.0, right - left));
    final above = anchor.top - media.padding.top - 10;
    final below =
        size.height -
        anchor.bottom -
        math.max(media.viewInsets.bottom, media.padding.bottom) -
        10;
    final up = above > below;
    return Stack(
      children: [
        Positioned.fill(
          child: Semantics(
            label: MaterialLocalizations.of(context).modalBarrierDismissLabel,
            button: true,
            onTap: _close,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTapUp: _outside,
            ),
          ),
        ),
        Positioned(
          left: (anchor.center.dx - width / 2).clamp(
            left,
            math.max(left, right - width),
          ),
          top: up ? null : anchor.bottom + 4,
          bottom: up ? size.height - anchor.top + 4 : null,
          width: width,
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.escape): _close,
            },
            child: Focus(
              focusNode: _menuFocus,
              child: Material(
                color: overlaySurfaceColor(colors),
                elevation: 3,
                borderRadius: BorderRadius.circular(16),
                clipBehavior: Clip.antiAlias,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: math.max(0, up ? above : below),
                  ),
                  child: SingleChildScrollView(child: widget.content(_close)),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
