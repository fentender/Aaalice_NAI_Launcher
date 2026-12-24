import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../design_system/theme/theme_extension.dart';
import '../../../../shared/widgets/common/keyboard_dismiss_region.dart';
import 'mobile_generation_controller.dart';
import '../../../artwork/screens/generation/studio_dock.dart';
import '../../../artwork/screens/generation/studio_canvas_layout.dart';
import '../../../artwork/screens/generation/studio_editor.dart';
import 'mobile_generation_gestures.dart';
import 'mobile_generation_view_data.dart';
import 'widgets/image_preview.dart';
import '../../../prompt/screens/generation/widgets/prompt_input_coordinator.dart';
import '../../../prompt/screens/generation/widgets/prompt_input_controller.dart';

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
  final GlobalKey _collapsedPromptLauncherKey = GlobalKey();
  final GlobalKey _previewKey = GlobalKey();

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
    _coordinator.listenForChanges();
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

  Widget buildWorkspace(Widget? panel, VoidCallback shuffle) {
    final controller = widget.controller;
    final data = widget.data;
    return KeyboardDismissRegion(
      child: MobileWorkspaceMotion(
        active: !controller.agentFullScreen,
        hiddenOffset: const Offset(0, -0.08),
        child: TickerMode(
          enabled: !controller.agentFullScreen,
          child: data.isPromptMaximized
              ? SafeArea(
                  key: const ValueKey('maximized-prompt'),
                  bottom: !data.keyboardVisible,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: KeyedSubtree(
                      key: const ValueKey('generation_prompt_mobile_workbench'),
                      child: panel!,
                    ),
                  ),
                )
              : MobileGenerationGestures(
                  onPointerDown: (event) =>
                      controller.handleWorkspacePointerDown(context, event),
                  onPointerMove: controller.handleWorkspacePointerMove,
                  onPointerUp: controller.handleWorkspacePointerUp,
                  onPointerCancel: controller.handleWorkspacePointerCancel,
                  onScrollNotification:
                      controller.handleWorkspaceScrollNotification,
                  onDragClaimNotification:
                      controller.handleWorkspaceDragClaimNotification,
                  pointerExclusionKeys: [_collapsedPromptLauncherKey],
                  pointerActive: controller.workspacePointerActive,
                  dragOffset: controller.workspaceDragFeedback,
                  child: LayoutBuilder(
                    key: const ValueKey('generation-workspace'),
                    builder: (context, _) {
                      if (controller.agentHalfScreen) {
                        return ImagePreviewWidget(
                          immersive: true,
                          key: _previewKey,
                          previewOnly: true,
                          openChat: controller.openAgentChat,
                        );
                      }
                      return StudioCanvasLayout(
                        minimumPreviewHeight:
                            ImagePreviewWidget.minimumHeightFor,
                        preview: Stack(
                          fit: StackFit.expand,
                          children: [
                            ImagePreviewWidget(
                              key: _previewKey,
                              immersive: true,
                              showOfflineReason: false,
                              openChat: controller.openAgentChat,
                            ),
                            MobileGenerationGestureFeedback(
                              dragOffset: controller.workspaceDragFeedback,
                              showHint:
                                  !data.keyboardVisible &&
                                  controller.showGestureHint,
                            ),
                          ],
                        ),
                        composer: StudioDock(
                          onShuffle: shuffle,
                          data: data,
                          key: _collapsedPromptLauncherKey,
                          controller: controller,
                        ),
                      );
                    },
                  ),
                ),
        ),
      ),
    );
  }
}

class MobileWorkspaceMotion extends StatelessWidget {
  const MobileWorkspaceMotion({
    super.key,
    required this.active,
    required this.hiddenOffset,
    required this.child,
  });

  final bool active;
  final Offset hiddenOffset;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final appTheme = Theme.of(context).appTheme;
    final duration = disableAnimations
        ? Duration.zero
        : appTheme.normalDuration;
    return IgnorePointer(
      ignoring: !active,
      child: ExcludeSemantics(
        excluding: !active,
        child: AnimatedSlide(
          offset: active || disableAnimations ? Offset.zero : hiddenOffset,
          duration: duration,
          curve: appTheme.standardCurve,
          child: AnimatedOpacity(
            opacity: active ? 1 : 0,
            duration: duration,
            curve: appTheme.standardCurve,
            child: child,
          ),
        ),
      ),
    );
  }
}
