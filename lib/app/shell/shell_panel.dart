import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Shell 级持久面板。单一状态所有者保证智能体与队列不会重叠。
enum ShellPanel { agent, queue }

final shellPanelProvider = NotifierProvider<ShellPanelNotifier, ShellPanel?>(
  ShellPanelNotifier.new,
);

class ShellPanelNotifier extends Notifier<ShellPanel?> {
  @override
  ShellPanel? build() => null;

  void setPanel(ShellPanel? panel) {
    state = panel;
  }

  void open(ShellPanel panel) {
    state = panel;
  }

  void close() {
    state = null;
  }

  void toggle(ShellPanel panel) {
    state = state == panel ? null : panel;
  }
}
