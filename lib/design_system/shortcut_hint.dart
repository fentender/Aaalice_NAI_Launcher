import 'package:flutter/material.dart';

typedef ShortcutHintBuilder =
    Widget Function(String shortcutId, String message, Widget child);

/// 应用组装提供操作快捷键的展示，控件只使用操作标识和提示文案。
class ShortcutHintScope extends InheritedWidget {
  const ShortcutHintScope({
    super.key,
    required this.builder,
    required super.child,
  });

  final ShortcutHintBuilder builder;

  static Widget wrap(
    BuildContext context, {
    required String shortcutId,
    required String message,
    required Widget child,
  }) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<ShortcutHintScope>();
    return scope?.builder(shortcutId, message, child) ??
        Tooltip(message: message, child: child);
  }

  @override
  bool updateShouldNotify(ShortcutHintScope oldWidget) =>
      builder != oldWidget.builder;
}
