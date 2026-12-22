import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/platform/platform_capabilities.dart';
import '../../../settings/data/services/auth_provider.dart';
import '../../providers/generation/image_card_selection_provider.dart';
import '../../providers/generation/image_generation_selectors.dart';
import '../../providers/generation/image_workflow_controller.dart';
import '../../providers/generation/workflow_panel_reveal_provider.dart';
import '../../providers/image_generation_provider.dart';
import '../../../../desktop/presentation/providers/krita/krita_bridge_notifier.dart';
import '../../../prompt/providers/prompt_maximize_provider.dart';
import '../../../../shared/widgets/common/owned_scroll_controller.dart';
import 'mobile_generation_controller.dart';
import 'mobile_generation_shell.dart';
import 'mobile_generation_view_data.dart';
import '../../../prompt/screens/generation/widgets/prompt_input_controller.dart';

/// Stable mobile generation entry point. Stateful interaction and rendering
/// responsibilities live in dedicated controller and component classes.
class MobileGenerationLayout extends ConsumerStatefulWidget {
  const MobileGenerationLayout({
    super.key,
    this.historyViewport,
    this.promptInputController,
    this.promptInputKey,
    this.fixedTagsOverlayVisible = false,
  });

  final OwnedViewportOffset? historyViewport;
  final PromptInputController? promptInputController;
  final GlobalKey? promptInputKey;
  final bool fixedTagsOverlayVisible;

  @override
  ConsumerState<MobileGenerationLayout> createState() =>
      _MobileGenerationLayoutState();
}

class _MobileGenerationLayoutState
    extends ConsumerState<MobileGenerationLayout> {
  late final MobileGenerationController _controller;
  late final OwnedViewportOffset _historyViewport;
  late final PromptInputController _promptInputController;
  late final GlobalKey _promptInputKey;
  late final bool _ownsPromptInputController;
  late final ProviderSubscription<int> _workflowRevealSubscription;

  @override
  void initState() {
    super.initState();
    _controller = MobileGenerationController(ref);
    // 参数面板在抽屉里：放大 / 增强只展开面板时，顺带把抽屉打开
    _workflowRevealSubscription = ref.listenManual<int>(
      workflowPanelRevealProvider,
      (previous, next) {
        if (next != previous) _controller.openParameterDrawer();
      },
    );
    _historyViewport = widget.historyViewport ?? OwnedViewportOffset();
    _ownsPromptInputController = widget.promptInputController == null;
    _promptInputKey =
        widget.promptInputKey ??
        GlobalKey(debugLabel: 'mobile-generation-prompt');
    final params = ref.read(generationParamsNotifierProvider);
    _promptInputController =
        widget.promptInputController ??
        PromptInputController(
          prompt: params.prompt,
          negativePrompt: params.negativePrompt,
        );
  }

  @override
  void dispose() {
    _workflowRevealSubscription.close();
    _controller.dispose();
    if (_ownsPromptInputController) _promptInputController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final batchStatus = ref.watch(
      imageGenerationNotifierProvider.select(selectGenerationButtonViewData),
    );
    final cooldownState = ref.watch(generationCooldownProvider);
    final isAuthenticated = ref.watch(
      authNotifierProvider.select((state) => state.isAuthenticated),
    );
    final supportsKrita = PlatformCapabilities.current.supportsKritaBridge;
    final isKritaGenerating = supportsKrita
        ? ref.watch(kritaBridgeNotifierProvider).isBridgeGenerating
        : false;
    final isPromptMaximized = ref.watch(promptMaximizeNotifierProvider);
    final isSelectionMode = ref.watch(
      generationImageCardSelectionProvider.select((state) => state.isActive),
    );
    final showRandomTools = ref.watch(randomPromptToolsVisibilityProvider);
    final isUpscaleMode = ref.watch(
      imageWorkflowControllerProvider.select((workflow) => workflow.isUpscale),
    );
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        // The outer navigation Scaffold may consume the descendant MediaQuery
        // inset, so IME visibility intentionally uses both sources.
        final keyboardVisible =
            MediaQuery.viewInsetsOf(context).bottom > 0 ||
            View.of(context).viewInsets.bottom > 0;
        _controller.updateKeyboardVisibility(keyboardVisible);
        final isLauncherGenerating = batchStatus.isGenerating;
        final isGenerating = isLauncherGenerating || isKritaGenerating;
        final data = MobileGenerationViewData(
          batchStatus: batchStatus,
          cooldownRemainingSeconds: cooldownState.remainingSeconds,
          isPromptMaximized: isPromptMaximized,
          isSelectionMode: isSelectionMode,
          isFixedTagsOverlayVisible: widget.fixedTagsOverlayVisible,
          keyboardVisible: keyboardVisible,
          isGenerating: isGenerating,
          isLauncherGenerating: isLauncherGenerating,
          requiresLogin: !isAuthenticated && !isGenerating,
          showRandomTools: showRandomTools,
          isUpscaleMode: isUpscaleMode,
        );
        return MobileGenerationShell(
          controller: _controller,
          data: data,
          historyViewport: _historyViewport,
          promptInputController: _promptInputController,
          promptInputKey: _promptInputKey,
        );
      },
    );
  }
}
