import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:nai_launcher/infrastructure/platform/platform_capabilities.dart';
import 'package:nai_launcher/features/creation/application/image_workflow_controller.dart';
import 'package:nai_launcher/features/generation/providers/generation/local_generation_controller.dart';
import 'package:nai_launcher/features/generation/providers/image_generation_provider.dart';
import 'package:nai_launcher/desktop/presentation/providers/krita/krita_bridge_notifier.dart';
import 'package:nai_launcher/features/generation/screens/generation/handlers/generation_action_handlers.dart';
import '../../../../../creation/presentation/generation_action_button.dart';
import '../../../../../prompt/screens/generation/widgets/generation_controls/random_mode_toggle.dart';
import '../local_generation_panel.dart';

/// 生成控制按钮
class GenerationControls extends ConsumerStatefulWidget {
  /// 紧凑模式：用于官网式布局的钉底控制条——
  /// 按可用宽度重排操作，数量由画布统一设置。
  final bool compact;

  const GenerationControls({super.key, this.compact = false});

  @override
  ConsumerState<GenerationControls> createState() => _GenerationControlsState();
}

class _GenerationControlsState extends ConsumerState<GenerationControls> {
  @override
  Widget build(BuildContext context) {
    final isKritaGenerating =
        PlatformCapabilities.current.supportsKritaBridge &&
        ref.watch(kritaBridgeNotifierProvider).isBridgeGenerating;
    final computer = ref.watch(localGenerationProvider);
    final isGenerating = isKritaGenerating || computer.busy;

    final randomMode = ref.watch(randomPromptModeProvider);
    final showRandomTools = ref.watch(randomPromptToolsVisibilityProvider);
    final isUpscaleMode = ref.watch(
      imageWorkflowControllerProvider.select((workflow) => workflow.isUpscale),
    );

    // 快捷键已由父级 DesktopGenerationLayout 统一处理
    // 这里只负责布局
    final compact = widget.compact;
    final params = ref.watch(generationParamsNotifierProvider);
    final workflow = ref.watch(imageWorkflowControllerProvider);
    final count =
        computer.canvas
                .canvasDraft(computer.canvas.canvasOperation(workflow, params))
                ?.parameters
                .values['batch_size']
            as int?;

    final rightActions = <Widget>[
      if (showRandomTools)
        RandomModeToggle(enabled: randomMode, compact: compact),
    ];

    // 由子控件的实际布局尺寸决定是否换行，而不是把 compact 或文本
    // 缩放直接等同于窄布局。这样能放下时始终保持单行和主按钮几何居中。
    final controls = _GenerationControlsLayout(
      leftActions: compact ? const [] : const [LocalCanvasTaskStatus()],
      primaryAction: SizedBox(
        key: const ValueKey('generation-footer-primary-action'),
        child: GenerationActionButton(
          count: isUpscaleMode || workflow.isEnhance ? null : count ?? 1,
          busy: isGenerating,
          onGenerate: () => unawaited(generateWithProtection(context, ref)),
          onCancel: computer.canCancel ? computer.cancel : null,
          compact: compact,
        ),
      ),
      rightActions: rightActions,
    );
    if (!compact) return controls;

    // 状态行可以增减，底部操作行只按操作本身的尺寸换行。
    return Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.end,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [const LocalCanvasTaskStatus(), controls],
    );
  }
}

enum _GenerationControlGroup { left, primary, right }

class _GenerationControlsLayout extends MultiChildRenderObjectWidget {
  _GenerationControlsLayout({
    required List<Widget> leftActions,
    required Widget primaryAction,
    required List<Widget> rightActions,
  }) : super(
         key: const ValueKey('generation-footer-adaptive-layout'),
         children: [
           for (final action in leftActions)
             _GenerationControlSlot(
               group: _GenerationControlGroup.left,
               child: action,
             ),
           _GenerationControlSlot(
             group: _GenerationControlGroup.primary,
             child: primaryAction,
           ),
           for (final action in rightActions)
             _GenerationControlSlot(
               group: _GenerationControlGroup.right,
               child: action,
             ),
         ],
       );

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderGenerationControlsLayout();
}

class _GenerationControlSlot
    extends ParentDataWidget<_GenerationControlsParentData> {
  const _GenerationControlSlot({required this.group, required super.child});

  final _GenerationControlGroup group;

  @override
  void applyParentData(RenderObject renderObject) {
    final parentData =
        renderObject.parentData! as _GenerationControlsParentData;
    if (parentData.group == group) return;
    parentData.group = group;
    final parent = renderObject.parent;
    if (parent is RenderObject) parent.markNeedsLayout();
  }

  @override
  Type get debugTypicalAncestorWidgetClass => _GenerationControlsLayout;
}

class _GenerationControlsParentData extends ContainerBoxParentData<RenderBox> {
  _GenerationControlGroup group = _GenerationControlGroup.left;
}

class _RenderGenerationControlsLayout extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _GenerationControlsParentData>,
        RenderBoxContainerDefaultsMixin<
          RenderBox,
          _GenerationControlsParentData
        > {
  static const double _itemSpacing = 2;
  static const double _primarySpacing = 8;
  static const double _runSpacing = 8;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _GenerationControlsParentData) {
      child.parentData = _GenerationControlsParentData();
    }
  }

  @override
  void performLayout() {
    final availableWidth = constraints.hasBoundedWidth
        ? constraints.maxWidth
        : 100000.0;
    final actionConstraints = BoxConstraints(maxWidth: availableWidth);
    final left = <RenderBox>[];
    final right = <RenderBox>[];
    RenderBox? primary;

    RenderBox? child = firstChild;
    while (child != null) {
      final parentData = child.parentData! as _GenerationControlsParentData;
      switch (parentData.group) {
        case _GenerationControlGroup.left:
          child.layout(actionConstraints, parentUsesSize: true);
          if (!child.size.isEmpty) left.add(child);
        case _GenerationControlGroup.primary:
          primary = child;
        case _GenerationControlGroup.right:
          child.layout(actionConstraints, parentUsesSize: true);
          if (!child.size.isEmpty) right.add(child);
      }
      child = parentData.nextSibling;
    }

    final primaryChild = primary;
    if (primaryChild == null) {
      size = constraints.smallest;
      return;
    }

    // 主按钮的标签不会收缩，压窄就溢出。先用无界约束量出它真正需要的宽度，
    // 只有连这点宽度都留不出时才换行；固定下限会在大字号下裁掉标签。
    primaryChild.layout(const BoxConstraints(), parentUsesSize: true);
    final minimumPrimaryWidth = primaryChild.size.width;

    final leftWidth = _groupWidth(left);
    final rightWidth = _groupWidth(right);
    final naturalWidth =
        leftWidth + rightWidth + minimumPrimaryWidth + _primarySpacing * 2;
    final layoutWidth = constraints.hasBoundedWidth
        ? constraints.maxWidth
        : naturalWidth;
    final useSingleRow = naturalWidth <= layoutWidth;
    final primaryWidth = useSingleRow
        ? layoutWidth - leftWidth - rightWidth - _primarySpacing * 2
        : layoutWidth;
    primaryChild.layout(
      BoxConstraints.tightFor(width: primaryWidth),
      parentUsesSize: true,
    );
    final contentHeight = useSingleRow
        ? _layoutSingleRow(left, primaryChild, right, layoutWidth)
        : _layoutWrapped(left, primaryChild, right, layoutWidth);
    size = constraints.constrain(Size(layoutWidth, contentHeight));
  }

  double _groupWidth(List<RenderBox> children) {
    if (children.isEmpty) return 0;
    return children.fold<double>(0, (sum, child) => sum + child.size.width) +
        _itemSpacing * (children.length - 1);
  }

  double _layoutSingleRow(
    List<RenderBox> left,
    RenderBox primary,
    List<RenderBox> right,
    double width,
  ) {
    final allChildren = [...left, primary, ...right];
    final height = allChildren.fold<double>(
      0,
      (maximum, child) =>
          child.size.height > maximum ? child.size.height : maximum,
    );
    final leftWidth = _groupWidth(left);
    final rightWidth = _groupWidth(right);
    final primaryX = leftWidth + _primarySpacing;
    _positionGroup(left, 0, height);
    _position(primary, primaryX, (height - primary.size.height) / 2);
    _positionGroup(right, width - rightWidth, height);
    return height;
  }

  double _layoutWrapped(
    List<RenderBox> left,
    RenderBox primary,
    List<RenderBox> right,
    double width,
  ) {
    if (left.isEmpty && right.isEmpty) {
      _position(primary, 0, 0);
      return primary.size.height;
    }

    // 主按钮排在操作图标之后，换行后仍留在控制条最下方，与单行版式位置一致。
    final leftWidth = _groupWidth(left);
    final rightWidth = _groupWidth(right);
    final double actionsBottom;
    if (leftWidth + rightWidth + _primarySpacing <= width) {
      final height = [...left, ...right].fold<double>(
        0,
        (maximum, action) =>
            action.size.height > maximum ? action.size.height : maximum,
      );
      _positionGroup(left, 0, height);
      _positionGroup(right, width - rightWidth, height);
      actionsBottom = height;
    } else {
      var y = _layoutGroupRuns(left, width, 0, alignRight: false);
      if (left.isNotEmpty && right.isNotEmpty) y += _runSpacing;
      actionsBottom = _layoutGroupRuns(right, width, y, alignRight: true);
    }

    _position(primary, 0, actionsBottom + _runSpacing);
    return actionsBottom + _runSpacing + primary.size.height;
  }

  double _layoutGroupRuns(
    List<RenderBox> children,
    double width,
    double startY, {
    required bool alignRight,
  }) {
    if (children.isEmpty) return startY;
    final runs = _buildRuns<RenderBox>(
      children,
      width,
      (child) => child.size.width,
    );
    var y = startY;
    for (final run in runs) {
      final runWidth = _groupWidth(run);
      final runHeight = run.fold<double>(
        0,
        (maximum, child) =>
            child.size.height > maximum ? child.size.height : maximum,
      );
      _positionGroup(run, alignRight ? width - runWidth : 0, runHeight, y: y);
      y += runHeight + _runSpacing;
    }
    return y - _runSpacing;
  }

  void _positionGroup(
    List<RenderBox> children,
    double x,
    double height, {
    double y = 0,
  }) {
    for (final child in children) {
      _position(child, x, y + (height - child.size.height) / 2);
      x += child.size.width + _itemSpacing;
    }
  }

  void _position(RenderBox child, double x, double y) {
    final parentData = child.parentData! as _GenerationControlsParentData;
    parentData.offset = Offset(x, y);
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    // 主按钮内部的 ThemedButton 用 LayoutBuilder 决定标签能否收缩，无法参与 dry layout。
    assert(
      debugCannotComputeDryLayout(
        reason: '主按钮内部的 LayoutBuilder 不支持 dry layout',
      ),
    );
    return Size.zero;
  }

  List<List<T>> _buildRuns<T>(
    List<T> children,
    double width,
    double Function(T child) widthOf,
  ) {
    final runs = <List<T>>[];
    var run = <T>[];
    var runWidth = 0.0;
    for (final child in children) {
      final childWidth = widthOf(child);
      final nextWidth = run.isEmpty
          ? childWidth
          : runWidth + _itemSpacing + childWidth;
      if (run.isNotEmpty && nextWidth > width) {
        runs.add(run);
        run = <T>[];
        runWidth = 0;
      }
      run.add(child);
      runWidth = runWidth == 0
          ? childWidth
          : runWidth + _itemSpacing + childWidth;
    }
    if (run.isNotEmpty) runs.add(run);
    return runs;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    defaultPaint(context, offset);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    return defaultHitTestChildren(result, position: position);
  }
}
