import 'package:flutter/material.dart';

/// 让局部菜单参与当前页面的返回顺序，并随宿主页失去可见性而关闭。
class LocalMenuAnchor extends StatefulWidget {
  const LocalMenuAnchor({
    super.key,
    required this.menuChildren,
    required this.builder,
    this.style,
    this.active = true,
  });

  final List<Widget> menuChildren;
  final MenuAnchorChildBuilder builder;
  final MenuStyle? style;
  final bool active;

  @override
  State<LocalMenuAnchor> createState() => _LocalMenuAnchorState();
}

class _LocalMenuAnchorState extends State<LocalMenuAnchor> {
  final _menu = MenuController();
  LocalHistoryEntry? _history;

  @override
  void didUpdateWidget(LocalMenuAnchor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active && !widget.active) _removeHistory();
  }

  @override
  void dispose() {
    _removeHistory();
    super.dispose();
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
      crossAxisUnconstrained: false,
      style: widget.style,
      onOpen: _addHistory,
      onClose: _removeHistory,
      menuChildren: widget.menuChildren,
      builder: widget.builder,
    );
  }
}
