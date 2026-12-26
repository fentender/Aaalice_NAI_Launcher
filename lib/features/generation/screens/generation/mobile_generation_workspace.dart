import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/widgets/common/keyboard_dismiss_region.dart';
import '../../../artwork/screens/generation/studio_canvas_modes.dart';
import '../../../artwork/screens/generation/studio_dock.dart';
import '../../../artwork/screens/generation/studio_editor.dart';
import '../../../prompt/screens/generation/widgets/prompt_input_coordinator.dart';
import '../../../prompt/screens/generation/widgets/prompt_input_controller.dart';
import 'mobile_generation_controller.dart';
import 'mobile_generation_gestures.dart';
import 'mobile_canvas_task_capsule.dart';
import 'mobile_generation_view_data.dart';
import 'widgets/image_preview.dart';

export '../../../artwork/screens/generation/studio_canvas_task_status.dart'
    show MobileGenerationProgressBar;

class MobileGenerationWorkspace extends ConsumerStatefulWidget {
  const MobileGenerationWorkspace({
    super.key,
    required this.controller,
    required this.data,
    required this.promptInputController,
    required this.promptInputKey,
  });

  final MobileGenerationController controller;
  final MobileGenerationViewData data;
  final PromptInputController promptInputController;
  final GlobalKey promptInputKey;

  @override
  ConsumerState<MobileGenerationWorkspace> createState() =>
      _MobileGenerationWorkspaceState();
}

class _MobileGenerationWorkspaceState
    extends ConsumerState<MobileGenerationWorkspace> {
  late final PromptInputCoordinator _coordinator;
  final GlobalKey _controlsKey = GlobalKey();
  final GlobalKey _previewKey = GlobalKey();
  final GlobalKey _taskFeedbackKey = GlobalKey();
  bool _chatOpened = false;

  @override
  void initState() {
    super.initState();
    _coordinator = PromptInputCoordinator(
      ref: ref,
      controller: widget.promptInputController,
      context: () => context,
      mounted: () => mounted,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _coordinator.consumePendingPrompt();
    });
  }

  @override
  Widget build(BuildContext context) {
    // 画布编辑器从草稿同步原文，避免文本投影再次触发编辑写入。
    _coordinator.listenForPendingPrompt();
    return StudioEditor.canvas(
      key: widget.promptInputKey,
      openChat: widget.controller.openAgentChat,
      canvas: (
        visible: widget.data.isPromptMaximized,
        keyboardVisible: widget.data.keyboardVisible,
        input: widget.promptInputController,
        close: widget.controller.closePromptEditor,
        wrapTitle: (child) => MobileVerticalCloseGesture(
          key: const ValueKey('generation-prompt-editor-drag-handle'),
          closeDirection: AxisDirection.up,
          onClose: widget.controller.closePromptEditor,
          child: child,
        ),
        workspace: buildWorkspace,
      ),
    );
  }

  Widget buildWorkspace(Widget? panel) {
    final controller = widget.controller;
    final data = widget.data;
    if (controller.agentMode) _chatOpened = true;
    return KeyboardDismissRegion(
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (!data.isPromptMaximized || _chatOpened)
            Visibility(
              visible: !data.isPromptMaximized,
              maintainState: true,
              child: MobileGenerationGestures(
                onPointerDown: (event) =>
                    controller.handleWorkspacePointerDown(context, event),
                onPointerMove: controller.handleWorkspacePointerMove,
                onPointerUp: controller.handleWorkspacePointerUp,
                onPointerCancel: controller.handleWorkspacePointerCancel,
                onScrollNotification:
                    controller.handleWorkspaceScrollNotification,
                onDragClaimNotification:
                    controller.handleWorkspaceDragClaimNotification,
                pointerExclusionKeys: [_controlsKey, _taskFeedbackKey],
                pointerActive: controller.workspacePointerActive,
                dragOffset: controller.workspaceDragFeedback,
                child: StudioCanvasModes(
                  key: const ValueKey('generation-workspace'),
                  controlsKey: _controlsKey,
                  agent: controller.agentMode,
                  onExitAgent: controller.closeAgentChat,
                  keyboard: data.keyboardVisible,
                  minimumPreviewHeight: ImagePreviewWidget.minimumHeightFor,
                  manual: StudioDock(data: data, controller: controller),
                  preview: Stack(
                    fit: StackFit.expand,
                    children: [
                      MobileCanvasTaskCapsule(
                        hitRegionKey: _taskFeedbackKey,
                        preview: (actionTopInset) => ImagePreviewWidget(
                          key: _previewKey,
                          immersive: true,
                          agentMode: controller.agentMode,
                          openChat: controller.openAgentChat,
                          actionTopInset: actionTopInset,
                        ),
                      ),
                      MobileGenerationGestureFeedback(
                        dragOffset: controller.workspaceDragFeedback,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (data.isPromptMaximized)
            SafeArea(
              key: const ValueKey('maximized-prompt'),
              bottom: !data.keyboardVisible,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: KeyedSubtree(
                  key: const ValueKey('generation_prompt_mobile_workbench'),
                  child: panel!,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
