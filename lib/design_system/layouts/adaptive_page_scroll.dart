import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'adaptive_layout.dart';

/// 为可完整布局的正文提供单一滚动视口，随安全区、键盘及当前窗口更新。
/// 大型集合继续使用自己惰性构建的滚动视口。
class AdaptivePageScroll extends StatelessWidget {
  const AdaptivePageScroll({
    super.key,
    required this.child,
    this.scrollKey,
    this.controller,
    this.padding,
    this.maxWidth = AdaptiveBreakpoints.readableContentMaxWidth,
    this.includeTopSafeArea = false,
  }) : _centered = false;

  const AdaptivePageScroll.centered({
    super.key,
    required this.child,
    this.scrollKey,
    this.controller,
    this.padding,
    this.maxWidth = AdaptiveBreakpoints.readableContentMaxWidth,
    this.includeTopSafeArea = true,
  }) : _centered = true;

  final Widget child;
  final Key? scrollKey;
  final ScrollController? controller;
  final EdgeInsetsGeometry? padding;
  final double maxWidth;
  final bool includeTopSafeArea;
  final bool _centered;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: includeTopSafeArea,
      child: AdaptiveSlotLayout(
        builder: (context, areas) {
          final inset =
              padding ??
              EdgeInsets.symmetric(
                horizontal: areas.horizontalPadding,
                vertical: 24,
              );
          final body = AdaptiveContentBounds(
            maxWidth: maxWidth,
            alignment: _centered ? Alignment.center : Alignment.topCenter,
            child: SizedBox(width: double.infinity, child: child),
          );
          return SingleChildScrollView(
            key: scrollKey,
            controller: controller,
            padding: inset,
            child: _centered
                ? ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: math.max(
                        0,
                        areas.constraints.maxHeight - inset.vertical,
                      ),
                    ),
                    child: body,
                  )
                : body,
          );
        },
      ),
    );
  }
}
