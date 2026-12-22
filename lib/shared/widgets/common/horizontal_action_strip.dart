import 'package:flutter/material.dart';

/// Shows each direction only while controls remain beyond that viewport edge.
class HorizontalActionStrip extends StatefulWidget {
  const HorizontalActionStrip({
    super.key,
    this.minimumExtent = 0,
    required this.child,
    this.scrollKey,
    this.hintKey,
    this.leadingHintKey,
    this.padding,
    this.physics,
    this.reverse = false,
    this.reserveHintSpace = false,
    this.showPosition = false,
  });

  final double minimumExtent;
  final Widget child;
  final Key? scrollKey;
  final Key? hintKey;
  final Key? leadingHintKey;
  final EdgeInsetsGeometry? padding;
  final ScrollPhysics? physics;
  final bool reverse;

  /// 文字工具栏在滚动区域外提示方向，滑动过程中保持内容宽度稳定。
  final bool reserveHintSpace;
  final bool showPosition;

  @override
  State<HorizontalActionStrip> createState() => _HorizontalActionStripState();
}

class _HorizontalActionStripState extends State<HorizontalActionStrip> {
  final ScrollController _controller = ScrollController();
  bool _canScrollForward = false;
  bool _canScrollBack = false;
  double get _hintWidth => widget.reserveHintSpace ? 18 : 24;

  double get _gutter =>
      widget.reserveHintSpace && (_canScrollBack || _canScrollForward)
      ? _hintWidth
      : 0;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_updateOverflowIndicator);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _updateOverflowIndicator(),
    );
  }

  @override
  void didUpdateWidget(HorizontalActionStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _updateOverflowIndicator(),
    );
  }

  @override
  void dispose() {
    _controller
      ..removeListener(_updateOverflowIndicator)
      ..dispose();
    super.dispose();
  }

  void _updateOverflowIndicator() {
    if (!mounted ||
        !_controller.hasClients ||
        !_controller.position.hasContentDimensions) {
      return;
    }
    final position = _controller.position;
    final overflow =
        position.maxScrollExtent - position.minScrollExtent > 2 * _gutter + 1;
    final canScrollForward = overflow && position.extentAfter > 1;
    final canScrollBack = overflow && position.extentBefore > 1;
    if (canScrollForward != _canScrollForward ||
        canScrollBack != _canScrollBack) {
      setState(() {
        _canScrollForward = canScrollForward;
        _canScrollBack = canScrollBack;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final rtl =
        (Directionality.of(context) == TextDirection.rtl) != widget.reverse;
    final scroll = SingleChildScrollView(
      key: widget.scrollKey,
      controller: _controller,
      scrollDirection: Axis.horizontal,
      reverse: widget.reverse,
      padding: widget.padding,
      physics: widget.physics,
      child: widget.child,
    );
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: widget.minimumExtent),
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (_) {
          _updateOverflowIndicator();
          return false;
        },
        child: Stack(
          alignment: Alignment.centerRight,
          children: [
            Padding(
              padding: EdgeInsets.symmetric(horizontal: _gutter),
              child: widget.showPosition
                  ? RawScrollbar(
                      controller: _controller,
                      thumbVisibility: true,
                      thickness: 2,
                      interactive: false,
                      radius: const Radius.circular(2),
                      thumbColor: Theme.of(
                        context,
                      ).colorScheme.onSurfaceVariant.withValues(alpha: .45),
                      child: scroll,
                    )
                  : scroll,
            ),
            if (_canScrollBack)
              _hint(context, left: !rtl, key: widget.leadingHintKey),
            if (_canScrollForward)
              _hint(context, left: rtl, key: widget.hintKey),
          ],
        ),
      ),
    );
  }

  Widget _hint(BuildContext context, {required bool left, Key? key}) {
    final colors = Theme.of(context).colorScheme;
    return Positioned(
      left: left ? 0 : null,
      right: left ? null : 0,
      top: 0,
      bottom: 0,
      child: IgnorePointer(
        child: ExcludeSemantics(
          child: Container(
            key: key,
            width: _hintWidth,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: left ? Alignment.centerRight : Alignment.centerLeft,
                end: left ? Alignment.centerLeft : Alignment.centerRight,
                colors: [colors.surface.withValues(alpha: 0), colors.surface],
              ),
            ),
            child: Icon(
              left ? Icons.chevron_left_rounded : Icons.chevron_right_rounded,
              size: widget.reserveHintSpace ? _hintWidth : 20,
              color: colors.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}
