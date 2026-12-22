import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../shared/themes/theme_extension.dart';
import '../../../../shared/utils/single_line_text_width.dart';

enum StudioFinish { gold, orbit, soft }

class StudioButton extends StatelessWidget {
  const StudioButton({
    super.key,
    required this.child,
    required this.onPressed,
    this.finish = StudioFinish.gold,
    this.leading,
  });
  final Widget child;
  final VoidCallback? onPressed;
  final StudioFinish finish;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final dark = finish == StudioFinish.orbit;
    final ink = dark ? const Color(0xffffdf9d) : const Color(0xff24170b);
    final action = InkWell(
      onTap: onPressed,
      child: CustomPaint(
        painter: _Filaments(finish),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Center(
              child: IconTheme(
                data: IconThemeData(color: ink, size: 21),
                child: DefaultTextStyle(
                  style: DefaultTextStyle.of(context).style.copyWith(
                    color: ink,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                  child: child,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return Opacity(
      opacity: onPressed == null ? .55 : 1,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(17),
        clipBehavior: Clip.antiAlias,
        child: Ink(
          decoration: BoxDecoration(
            border: Border.all(color: const Color(0xffffdfa5), width: 1.1),
            borderRadius: BorderRadius.circular(17),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: switch (finish) {
                StudioFinish.gold => const [
                  Color(0xffc69452),
                  Color(0xffffedbb),
                  Color(0xffefc583),
                  Color(0xffba874e),
                ],
                StudioFinish.soft => const [
                  Color(0xfffff0d7),
                  Color(0xffd4af89),
                ],
                StudioFinish.orbit => const [
                  Color(0xff524030),
                  Color(0xff262321),
                ],
              },
            ),
          ),
          child: leading == null
              ? action
              : Row(
                  children: [
                    leading!,
                    Expanded(child: action),
                  ],
                ),
        ),
      ),
    );
  }
}

class StudioPromptTabs extends StatelessWidget {
  const StudioPromptTabs({
    super.key,
    required this.labels,
    required this.active,
    required this.choose,
    this.assistantIndex,
  });
  final List<String> labels;
  final int active;
  final int? assistantIndex;
  final ValueChanged<int> choose;
  @override
  Widget build(BuildContext context) {
    final tabs = Row(
      children: [
        for (final (i, label) in labels.indexed)
          Semantics(
            selected: i == active,
            button: true,
            child: InkWell(
              onTap: () => choose(i),
              child: Container(
                alignment: Alignment.center,
                constraints: const BoxConstraints(minWidth: 48, minHeight: 44),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(
                      width: 2,
                      color: i == active
                          ? Theme.of(context).colorScheme.primary
                          : Colors.transparent,
                    ),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (assistantIndex == i) ...[
                      Icon(
                        Icons.auto_awesome,
                        size: 15,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 4),
                    ],
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: i == active
                            ? Theme.of(context).colorScheme.onSurface
                            : Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
    return LayoutBuilder(
      builder: (ctx, box) => box.hasBoundedWidth
          ? SingleChildScrollView(scrollDirection: Axis.horizontal, child: tabs)
          : tabs,
    );
  }
}

/// 手机提示词工作区的一级模式，三个选项共享一个滑动的选中面。
class StudioPromptModes extends StatelessWidget {
  const StudioPromptModes({
    super.key,
    required this.labels,
    required this.active,
    required this.onChanged,
    this.icons = _icons,
  });

  static const _icons = [
    Icons.grid_view_outlined,
    Icons.sell_outlined,
    Icons.title_outlined,
  ];
  static const _inset = 2.0;
  static const _iconSize = 19.0;
  static const _gap = 7.0;
  static const _labelStyle = TextStyle(
    fontSize: 15,
    fontWeight: FontWeight.w700,
  );

  final List<String> labels;
  final List<IconData> icons;
  final int active;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : theme.appTheme.normalDuration;
    final minWidth =
        labels.length *
            (_iconSize +
                _gap +
                16 +
                labels
                    .map(
                      (label) =>
                          singleLineTextWidth(context, label, _labelStyle),
                    )
                    .reduce(math.max)) +
        _inset * 2;
    return LayoutBuilder(
      builder: (ctx, box) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SizedBox(
          width: math.max(minWidth, box.maxWidth),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: colors.onSurfaceVariant.withValues(alpha: .05),
              borderRadius: BorderRadius.circular(13),
              border: Border.all(
                color: colors.onSurfaceVariant.withValues(alpha: .34),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.all(_inset),
              child: Stack(
                children: [
                  Positioned.fill(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var i = 0; i < labels.length; i++)
                          Expanded(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                border: i < labels.length - 1
                                    ? BorderDirectional(
                                        end: BorderSide(
                                          color: colors.onSurfaceVariant
                                              .withValues(alpha: .22),
                                        ),
                                      )
                                    : null,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Positioned.fill(
                    child: AnimatedAlign(
                      duration: duration,
                      curve: Curves.easeOutCubic,
                      alignment: AlignmentDirectional(
                        2 * active / (labels.length - 1) - 1,
                        0,
                      ),
                      child: FractionallySizedBox(
                        widthFactor: 1 / labels.length,
                        heightFactor: 1,
                        child: DecoratedBox(
                          key: const ValueKey('studio-mode-thumb'),
                          decoration: BoxDecoration(
                            color: Color.alphaBlend(
                              colors.primary.withValues(alpha: .18),
                              colors.surface,
                            ),
                            border: Border.all(
                              color: colors.primary.withValues(alpha: .72),
                            ),
                            borderRadius: BorderRadius.circular(11),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Material(
                    type: MaterialType.transparency,
                    child: Row(
                      children: [
                        for (final (index, label) in labels.indexed)
                          Expanded(child: _segment(index, label, colors)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _segment(int index, String label, ColorScheme colors) {
    final selected = index == active;
    final ink = selected ? colors.primary : colors.onSurfaceVariant;
    return Semantics(
      button: true,
      selected: selected,
      inMutuallyExclusiveGroup: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(11),
        onTap: () {
          if (!selected) onChanged(index);
        },
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              spacing: _gap,
              children: [
                Icon(icons[index], size: _iconSize, color: ink),
                Text(
                  label,
                  style: _labelStyle.copyWith(
                    color: ink,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Filaments extends CustomPainter {
  const _Filaments(this.finish);
  final StudioFinish finish;
  @override
  void paint(Canvas canvas, Size size) {
    if (finish == StudioFinish.soft) return;
    final w = size.width, h = size.height;
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = .75;
    if (finish == StudioFinish.orbit) {
      canvas.save();
      canvas.translate(w * .88, h * .53);
      canvas.rotate(-.36);
      for (final radius in [1.0, 1.45]) {
        p.color = const Color(0x99ebbe7d);
        canvas.drawOval(
          Rect.fromCenter(
            center: Offset.zero,
            width: h * radius * 2,
            height: h * radius * .52,
          ),
          p,
        );
      }
      canvas.restore();
    } else {
      for (var i = 0; i < 5; i++) {
        p.color = Color.fromRGBO(255, 236, 186, .8 - i * .12);
        canvas.drawPath(
          Path()
            ..moveTo(w * .57, h)
            ..quadraticBezierTo(w * .81, h, w, h * i * .21),
          p,
        );
      }
    }
    final x = w * .93, y = h * .43;
    p
      ..style = PaintingStyle.fill
      ..color = const Color(0xfffff3c8);
    canvas.drawPath(
      Path()
        ..moveTo(x, y - 5)
        ..lineTo(x + 1, y - 1)
        ..lineTo(x + 5, y)
        ..lineTo(x + 1, y + 1)
        ..lineTo(x, y + 5)
        ..lineTo(x - 1, y + 1)
        ..lineTo(x - 5, y)
        ..lineTo(x - 1, y - 1)
        ..close(),
      p,
    );
  }

  @override
  bool shouldRepaint(_Filaments oldDelegate) => finish != oldDelegate.finish;
}
