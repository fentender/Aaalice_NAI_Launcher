import 'package:flutter/material.dart';

/// 让局部菜单参与当前页面的返回顺序，并随宿主页失去可见性而关闭。
class LocalMenuAnchor extends StatefulWidget {
  const LocalMenuAnchor({
    super.key,
    required this.menuChildren,
    required this.builder,
    this.style,
    this.active = true,
    this.consumeOutsideTap = false,
    this.alignmentOffset = Offset.zero,
    this.useRootOverlay = false,
  }) : _snapshotOnOpen = false;

  /// 菜单打开后固定本次菜单项与回调，重新打开时读取最新菜单项。
  const LocalMenuAnchor.snapshot({
    super.key,
    required this.menuChildren,
    required this.builder,
    this.style,
    this.active = true,
    this.consumeOutsideTap = false,
    this.alignmentOffset = Offset.zero,
    this.useRootOverlay = false,
  }) : _snapshotOnOpen = true;

  final List<Widget> menuChildren;
  final MenuAnchorChildBuilder builder;
  final MenuStyle? style;
  final bool active;
  final bool consumeOutsideTap;
  final Offset alignmentOffset;
  final bool _snapshotOnOpen;

  /// 允许菜单跨越局部浮层边界，返回记录仍属于当前页面。
  final bool useRootOverlay;

  @override
  State<LocalMenuAnchor> createState() => _LocalMenuAnchorState();
}

class _LocalMenuAnchorState extends State<LocalMenuAnchor> {
  final _menu = MenuController();
  LocalHistoryEntry? _history;
  List<Widget>? _openChildren;

  @override
  void didUpdateWidget(LocalMenuAnchor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active && !widget.active) {
      _openChildren = null;
      _removeHistory();
    }
  }

  @override
  void dispose() {
    _removeHistory();
    super.dispose();
  }

  void _handleOpen() {
    if (widget._snapshotOnOpen) {
      setState(() => _openChildren = List.unmodifiable(widget.menuChildren));
    }
    _addHistory();
  }

  void _handleClose() {
    _removeHistory();
    if (_openChildren != null) setState(() => _openChildren = null);
  }

  void _addHistory() {
    final route = ModalRoute.of(context);
    if (route == null) return;
    final entry = LocalHistoryEntry(
      impliesAppBarDismissal: false,
      onRemove: () {
        if (_history == null) return;
        _history = null;
        _menu.close();
      },
    );
    _history = entry;
    route.addLocalHistoryEntry(entry);
  }

  void _removeHistory() {
    final entry = _history;
    _history = null;
    entry?.remove();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.active) return widget.builder(context, _menu, null);
    return MenuAnchor(
      controller: _menu,
      consumeOutsideTap: widget.consumeOutsideTap,
      crossAxisUnconstrained: false,
      alignmentOffset: widget.alignmentOffset,
      useRootOverlay: widget.useRootOverlay,
      style: widget.style,
      onOpen: _handleOpen,
      onClose: _handleClose,
      menuChildren: _openChildren ?? widget.menuChildren,
      builder: widget.builder,
    );
  }
}
