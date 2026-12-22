import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/utils/localization_extension.dart';
import '../../providers/generation/image_generation_selectors.dart';
import '../../providers/image_generation_provider.dart';
import '../../../../shared/themes/theme_extension.dart';
import '../../../../shared/widgets/common/keyboard_dismiss_region.dart';
import '../../../gallery/widgets/raster_cache/raster_cache_boundary.dart';
import 'mobile_generation_controller.dart';
import '../../../artwork/screens/generation/studio_dock.dart';
import '../../../artwork/screens/generation/studio_editor.dart';
import 'mobile_generation_gestures.dart';
import 'mobile_generation_view_data.dart';
import 'widgets/image_preview.dart';
import '../../../prompt/screens/generation/widgets/prompt_input_coordinator.dart';
import '../../../prompt/screens/generation/widgets/prompt_input_controller.dart';

class MobileGenerationWorkspace extends ConsumerStatefulWidget {
  const MobileGenerationWorkspace({
    super.key,
    required this.controller,
    required this.data,
    required this.promptInputController,
    required this.promptInputKey,
  });

  static const double _minimumHorizontalWorkspaceHeight = 320;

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
    final theme = Theme.of(context);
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
                  showHint: controller.showGestureHint,
                  child: LayoutBuilder(
                    key: const ValueKey('generation-workspace'),
                    builder: (context, constraints) {
                      if (controller.agentHalfScreen) {
                        return ImagePreviewWidget(
                          immersive: true,
                          key: _previewKey,
                          previewOnly: true,
                          openChat: controller.openAgentChat,
                        );
                      }
                      final textScale = MediaQuery.textScalerOf(
                        context,
                      ).scale(1);
                      final minimumHorizontalWidth = 640 * textScale;
                      // 竖屏弹出键盘只会压缩可用高度，不能因此切掉正在编辑的画布。
                      final useHorizontalLayout =
                          constraints.maxWidth >= minimumHorizontalWidth &&
                          MediaQuery.orientationOf(context) ==
                              Orientation.landscape &&
                          constraints.maxHeight >=
                              MobileGenerationWorkspace
                                  ._minimumHorizontalWorkspaceHeight &&
                          constraints.maxWidth > constraints.maxHeight * 1.15;
                      if (useHorizontalLayout) {
                        return Row(
                          children: [
                            Expanded(
                              flex: 6,
                              child: ImagePreviewWidget(
                                key: _previewKey,
                                immersive: true,
                                openChat: controller.openAgentChat,
                              ),
                            ),
                            VerticalDivider(
                              width: 1,
                              color: theme.dividerColor,
                            ),
                            Expanded(
                              flex: 5,
                              child: Column(
                                children: [
                                  Expanded(
                                    child: SingleChildScrollView(
                                      padding: const EdgeInsets.all(12),
                                      child: StudioDock(
                                        onShuffle: shuffle,
                                        data: data,
                                        controller: controller,
                                        key: _collapsedPromptLauncherKey,
                                      ),
                                    ),
                                  ),
                                  if (data.batchStatus.isGenerating)
                                    const MobileGenerationProgressBar(),
                                ],
                              ),
                            ),
                          ],
                        );
                      }
                      return _VerticalGenerationPreview(
                        previewKey: _previewKey,
                        openChat: controller.openAgentChat,
                        viewportSize: constraints.biggest,
                        showProgress: data.batchStatus.isGenerating,
                        launcher: StudioDock(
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

class _VerticalGenerationPreview extends StatelessWidget {
  const _VerticalGenerationPreview({
    required this.previewKey,
    required this.openChat,
    required this.viewportSize,
    required this.showProgress,
    required this.launcher,
  });

  final GlobalKey previewKey;
  final Size viewportSize;
  final bool showProgress;
  final Widget launcher;
  final VoidCallback openChat;

  @override
  Widget build(BuildContext context) {
    final minimumHeight = ImagePreviewWidget.minimumHeightFor(
      context,
      viewportSize.width,
    );
    return CustomScrollView(
      // 从底部起排让概览先可见，剩余空间按概览和进度条的实际高度分给预览。
      reverse: true,
      primary: false,
      slivers: [
        SliverToBoxAdapter(
          child: RasterCacheBoundary(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                12,
                8,
                12,
                viewportSize.height < minimumHeight ? 0 : 12,
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight:
                      (viewportSize.height -
                              8 -
                              (viewportSize.height < minimumHeight ? 0 : 12))
                          .clamp(0, double.infinity),
                ),
                child: SingleChildScrollView(child: launcher),
              ),
            ),
          ),
        ),
        if (showProgress)
          const SliverToBoxAdapter(child: MobileGenerationProgressBar()),
        SliverFillRemaining(
          hasScrollBody: false,
          child: SizedBox(
            height: minimumHeight,
            child: ImagePreviewWidget(
              key: previewKey,
              immersive: true,
              openChat: openChat,
            ),
          ),
        ),
      ],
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

class MobileGenerationProgressBar extends ConsumerWidget {
  const MobileGenerationProgressBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => MobileGenerationProgress(
    progress: ref.watch(
      imageGenerationNotifierProvider.select(selectGenerationProgress),
    ),
  );
}

class MobileGenerationProgress extends StatelessWidget {
  const MobileGenerationProgress({super.key, required this.progress});

  final double progress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final percent = (progress * 100).toInt();
    return Semantics(
      label: context.l10n.generation_progress(percent.toString()),
      value: '$percent%',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            LinearProgressIndicator(
              value: progress,
              backgroundColor: theme.colorScheme.surfaceContainerHighest,
            ),
            const SizedBox(height: 4),
            Text(
              context.l10n.generation_progress(percent.toString()),
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}
