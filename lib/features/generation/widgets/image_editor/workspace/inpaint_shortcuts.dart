import 'package:flutter/material.dart';
import '../../../../../shared/utils/localization_extension.dart';
import '../core/editor_state.dart';
import '../core/editor_tool_groups.dart';
import '../widgets/toolbar/editor_toolbar_tools.dart';

class InpaintShortcuts extends StatelessWidget {
  const InpaintShortcuts({super.key, required this.state});
  final EditorState state;
  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ListenableBuilder(
      listenable: Listenable.merge([
        editorToolAvailability(state),
        state.selectionManager,
      ]),
      builder: (context, _) {
        final tools = {
          for (final group in editorToolSections(state))
            if (group.group != EditorToolGroup.edit)
              for (final slot in group.slots)
                for (final entry in slot.entries) entry.tool.id: entry,
        };
        return Material(
          color: const Color(0xff25262b),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              children: [
                for (final id in [
                  'lasso_selection',
                  'magnetic_lasso_selection',
                  'brush',
                  'eraser',
                ])
                  if (tools[id] case final entry?)
                    Expanded(
                      child: _tool(
                        editorToolLabel(context, entry.tool, entry.targetRole),
                        switch (id) {
                          'lasso_selection' => Icons.gesture,
                          'magnetic_lasso_selection' => Icons.auto_fix_high,
                          'brush' => Icons.brush_outlined,
                          _ => Icons.auto_fix_normal,
                        },
                        isEditorToolEntrySelected(state, entry),
                        () => activateEditorToolEntry(state, entry),
                      ),
                    ),
                Expanded(
                  child: _tool(
                    l.queue_invertSelection,
                    Icons.flip,
                    false,
                    state.selectionPath == null ? null : state.invertSelection,
                  ),
                ),
                if (state.selectionPath != null &&
                    state.canFillSelectionIntoMask)
                  Expanded(
                    child: _tool(
                      l.selection_fillIntoMask,
                      Icons.format_color_fill,
                      true,
                      state.fillSelectionIntoMask,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _tool(
    String label,
    IconData icon,
    bool selected,
    VoidCallback? action,
  ) {
    final color = action == null
        ? Colors.white38
        : selected
        ? const Color(0xffffd791)
        : Colors.white;
    return Tooltip(
      message: label,
      child: InkWell(
        onTap: action,
        borderRadius: BorderRadius.circular(14),
        child: Ink(
          padding: const EdgeInsets.symmetric(vertical: 7),
          decoration: BoxDecoration(
            color: selected ? const Color(0xff59432e) : null,
            borderRadius: BorderRadius.circular(14),
            border: selected ? Border.all(color: color) : null,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 22, color: color),
              const SizedBox(height: 3),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: color),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
