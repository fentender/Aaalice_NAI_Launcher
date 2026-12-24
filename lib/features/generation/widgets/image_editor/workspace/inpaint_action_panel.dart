import 'package:flutter/material.dart';
import '../../../../../shared/utils/localization_extension.dart';
import '../../../../../design_system/components/themed_slider.dart';
import '../../../screens/generation/widgets/parameter_menu.dart';
import '../core/editor_state.dart';
import '../export/image_exporter_new.dart';
import '../layers/layer.dart';
import '../../../utils/inpaint_mask_utils.dart';
import '../core/editor_tool_groups.dart';
import '../image_editor_types.dart';
import '../widgets/toolbar/editor_toolbar_tools.dart';

/// 由来源页在退出前核对导出结果。拒绝时仍可编辑同一份选区。
class InpaintActionPanel extends InheritedWidget {
  const InpaintActionPanel({
    super.key,
    required super.child,
    required this.actions,
    required this.assistant,
    required this.accept,
    required this.prepareSave,
    required this.selectionChanged,
  });

  final Widget Function(VoidCallback? export) actions;
  final Widget assistant;
  final Future<bool> Function(ImageEditorResult) accept;
  final VoidCallback prepareSave;
  final VoidCallback selectionChanged;

  static InpaintActionPanel? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<InpaintActionPanel>();
  @override
  bool updateShouldNotify(InpaintActionPanel oldWidget) =>
      oldWidget.actions != actions || oldWidget.accept != accept;
}

class InpaintControls extends StatefulWidget {
  const InpaintControls({
    super.key,
    required this.state,
    required this.panel,
    this.professional,
    required this.clear,
    required this.export,
  });

  final EditorState state;
  final Widget? professional;
  final InpaintActionPanel panel;
  final VoidCallback clear;
  final VoidCallback? export;

  @override
  State<InpaintControls> createState() => _InpaintControlsState();
}

class _InpaintControlsState extends State<InpaintControls> {
  bool advanced = false;
  bool filling = false;
  EditorState get state => widget.state;

  int revision = 0;
  late final changes = Listenable.merge([
    state.historyManager,
    state.selectionManager,
  ]);

  @override
  void initState() {
    super.initState();
    changes.addListener(_changed);
  }

  void _changed() {
    revision++;
    widget.panel.selectionChanged();
  }

  @override
  void dispose() {
    changes.removeListener(_changed);
    super.dispose();
  }

  Future<void> _invert() async {
    if (state.selectionPath != null) {
      state.invertSelection();
      return;
    }
    final before = revision;
    final region = state.frame;
    final raster = await ImageExporterNew.exportMaskRasterFromLayers(
      state.layerManager.maskLayers,
      region,
    );
    if (!mounted || revision != before) return;
    for (var i = 0; i < raster.mask.length; i++) {
      raster.mask[i] = raster.mask[i] == 0 ? 1 : 0;
    }
    final bytes = await InpaintMaskUtils.encodeEditorOverlayFromBinaryMaskAsync(
      raster.mask,
      width: raster.width,
      height: raster.height,
    );
    final overlay = await decodeImageFromList(bytes);
    if (!mounted || before != revision || region != state.frame) {
      overlay.dispose();
      return;
    }
    state.layerCommands.resetMaskLayers(
      name: context.l10n.editor_maskLayerName,
      content: LayerContentSnapshot(
        baseImage: overlay,
        baseImageOffset: region.topLeft,
      ),
    );
  }

  Future<void> _export() async {
    if (filling) return;
    filling = true;
    try {
      if (state.selectionPath != null && state.canFillSelectionIntoMask) {
        await state.fillSelectionIntoMask();
        if (!mounted || state.selectionPath != null) return;
      }
      widget.export?.call();
    } finally {
      filling = false;
    }
  }

  Widget _more() {
    final l = context.l10n;
    return ParameterMenu(
      button: (toggle) => IconButton(
        tooltip: l.nav_more,
        icon: const Icon(Icons.more_horiz),
        onPressed: toggle,
      ),
      content: (close) {
        Widget item(String title, VoidCallback? action) => ListTile(
          title: Text(title),
          enabled: action != null,
          onTap: action == null
              ? null
              : () {
                  close();
                  action();
                },
        );
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            item(
              l.queue_invertSelection,
              state.selectionPath != null ||
                      state.layerManager.maskLayers.any(
                        (layer) =>
                            layer.visible &&
                            (layer.hasBaseImage || layer.strokes.isNotEmpty),
                      )
                  ? _invert
                  : null,
            ),
            if (state.selectionPath != null && state.canFillSelectionIntoMask)
              item(l.selection_fillIntoMask, state.fillSelectionIntoMask),
            item(
              l.toolbar_clear,
              state.isMaskLayerActive
                  ? widget.clear
                  : state.selectionPath == null
                  ? null
                  : () => state.clearSelection(),
            ),
            item(
              l.workspace_saveMask,
              widget.export == null
                  ? null
                  : () {
                      widget.panel.prepareSave();
                      _export();
                    },
            ),
            if (widget.professional != null)
              item(
                l.generation_paramsSettings,
                () => setState(() => advanced = !advanced),
              ),
          ],
        );
      },
    );
  }

  Widget _toolbar() {
    final l = context.l10n;
    final tools = {
      for (final group in editorToolSections(state))
        if (group.group != EditorToolGroup.edit)
          for (final slot in group.slots)
            for (final entry in slot.entries) entry.tool.id: entry,
    };
    Widget tool(String id, IconData icon, [VoidCallback? open]) {
      final entry = tools[id]!;
      return IconButton(
        tooltip: editorToolLabel(context, entry.tool, entry.targetRole),
        icon: Icon(icon),
        color: isEditorToolEntrySelected(state, entry)
            ? const Color(0xffffd791)
            : null,
        onPressed: () {
          if (!state.previewMask) state.showMaskPreview(true);
          if (!isEditorToolEntrySelected(state, entry)) {
            activateEditorToolEntry(state, entry);
          }
          open?.call();
        },
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: IconButtonTheme(
        data: const IconButtonThemeData(
          style: ButtonStyle(
            minimumSize: WidgetStatePropertyAll(Size.square(44)),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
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
            if (tools.containsKey('brush'))
              ParameterMenu(
                width: 300,
                button: (toggle) => tool('brush', Icons.brush_outlined, toggle),
                content: (_) => _BrushSettings(state),
              ),
            if (tools.containsKey('eraser'))
              tool('eraser', Icons.auto_fix_normal),
            if (tools.containsKey('lasso_selection'))
              tool('lasso_selection', Icons.gesture),
            GestureDetector(
              onLongPressStart: (_) => state.showMaskPreview(false),
              onLongPressEnd: (_) => state.showMaskPreview(true),
              child: IconButton(
                tooltip: l.editor_original,
                icon: Icon(
                  state.previewMask ? Icons.visibility : Icons.visibility_off,
                ),
                onPressed: () => state.showMaskPreview(!state.previewMask),
              ),
            ),
            _more(),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Material(
    color: const Color(0xff212227),
    borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (MediaQuery.viewInsetsOf(context).bottom == 0) ...[
          ListenableBuilder(
            listenable: Listenable.merge([
              state,
              state.historyManager,
              state.selectionManager,
              editorToolAvailability(state),
            ]),
            builder: (_, _) => _toolbar(),
          ),
          if (advanced) ?widget.professional,
        ],
        widget.panel.actions(widget.export == null ? null : _export),
      ],
    ),
  );
}

class _BrushSettings extends StatelessWidget {
  const _BrushSettings(this.state);
  final EditorState state;

  static String _widthText(double value) => value.round().toString();

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: state,
    builder: (context, _) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          children: [
            for (final size in [4, 12, 24, 48, 96])
              IconButton(
                tooltip: '$size',
                icon: Icon(Icons.circle, size: 6 + size / 5),
                onPressed: () => state.setBrushSize(size.toDouble()),
              ),
          ],
        ),
        Row(
          children: [
            const SizedBox(width: 14),
            Flexible(child: Text(context.l10n.workspace_brushWidth)),
            Expanded(
              flex: 3,
              child: NamedSlider(
                label: context.l10n.workspace_brushWidth,
                valueText: _widthText,
                min: 1,
                max: 500,
                divisions: 499,
                value: state.brushSize,
                onChanged: state.setBrushSize,
              ),
            ),
            Text(_widthText(state.brushSize)),
            const SizedBox(width: 10),
          ],
        ),
      ],
    ),
  );
}
