import 'package:flutter/material.dart';
import '../../../../core/utils/localization_extension.dart';
import '../core/editor_state.dart';
import 'inpaint_shortcuts.dart';

/// 编辑器负责导出当前蒙版。调用方在导出成功后决定是否执行后续操作。
class InpaintActionPanel extends InheritedWidget {
  const InpaintActionPanel({
    super.key,
    required super.child,
    required this.actions,
  });
  final Widget Function(VoidCallback? export) actions;
  static InpaintActionPanel? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<InpaintActionPanel>();
  @override
  bool updateShouldNotify(InpaintActionPanel oldWidget) =>
      oldWidget.actions != actions;
}

class InpaintControls extends StatefulWidget {
  const InpaintControls({
    super.key,
    required this.state,
    required this.panel,
    required this.professional,
    required this.export,
  });
  final EditorState state;
  final Widget professional;
  final InpaintActionPanel panel;
  final VoidCallback? export;
  @override
  State<InpaintControls> createState() => _InpaintControlsState();
}

class _InpaintControlsState extends State<InpaintControls> {
  bool advanced = false;

  Future<void> _export() async {
    final state = widget.state;
    if (state.selectionPath != null && state.canFillSelectionIntoMask) {
      await state.fillSelectionIntoMask();
      if (!mounted || state.selectionPath != null) return;
    }
    widget.export?.call();
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final l = context.l10n;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    return Material(
      color: const Color(0xff212227),
      borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!keyboard) ...[
            ListenableBuilder(
              listenable: Listenable.merge([
                state.historyManager,
                state.selectionManager,
                state.toolChangeNotifier,
              ]),
              builder: (_, _) => Row(
                children: [
                  IconButton(
                    tooltip: l.editor_undo,
                    onPressed: state.canUndo ? state.undo : null,
                    icon: const Icon(Icons.undo),
                  ),
                  IconButton(
                    tooltip: l.editor_redo,
                    onPressed: state.canRedo ? state.redo : null,
                    icon: const Icon(Icons.redo),
                  ),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: () => setState(() => advanced = !advanced),
                    icon: Icon(advanced ? Icons.expand_less : Icons.tune),
                    label: Text(l.generation_paramsSettings),
                  ),
                ],
              ),
            ),
            if (advanced)
              widget.professional
            else
              InpaintShortcuts(state: state),
          ],
          widget.panel.actions(widget.export == null ? null : _export),
        ],
      ),
    );
  }
}
