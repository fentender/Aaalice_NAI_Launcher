import 'package:flutter/material.dart';

import '../../../agent/agent_chat/widgets/agent_chat_panel.dart';
import '../../../../shared/widgets/common/owned_scroll_controller.dart';
import 'mobile_generation_chrome.dart';
import 'mobile_generation_controller.dart';
import 'mobile_generation_gestures.dart';
import 'mobile_generation_view_data.dart';
import 'mobile_generation_workspace.dart';
import '../../../prompt/screens/generation/widgets/prompt_input_controller.dart';

class MobileGenerationShell extends StatelessWidget {
  const MobileGenerationShell({
    super.key,
    required this.controller,
    required this.data,
    required this.historyViewport,
    required this.promptInputController,
    required this.promptInputKey,
  });

  final MobileGenerationController controller;
  final MobileGenerationViewData data;
  final OwnedViewportOffset historyViewport;
  final PromptInputController promptInputController;
  final GlobalKey promptInputKey;

  @override
  Widget build(BuildContext context) {
    return PopScope<void>(
      canPop: controller.canPopRoute(data),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) controller.handleBack(data);
      },
      child: MobileGenerationChrome(
        controller: controller,
        data: data,
        historyViewport: historyViewport,
        body: LayoutBuilder(
          builder: (context, size) {
            final half = controller.agentHalfScreen;
            final visible = controller.agentOpen;
            // 系统键盘已压缩 Scaffold 的高度，优先留出可编辑、可滚动的对话区。
            final height = size.maxHeight;
            final scale = MediaQuery.textScalerOf(context).scale(1);
            final sheetHeight = half && !data.keyboardVisible
                ? (height * .55)
                      .clamp(
                        (320 + 64 * (scale - 1)).clamp(0.0, height),
                        height,
                      )
                      .toDouble()
                : height;
            return Stack(
              key: const ValueKey('generation-mobile-primary-workspaces'),
              children: [
                Positioned.fill(
                  bottom: half && sheetHeight < height ? sheetHeight : 0,
                  child: MobileGenerationWorkspace(
                    controller: controller,
                    data: data,
                    promptInputController: promptInputController,
                    promptInputKey: promptInputKey,
                  ),
                ),
                if (controller.agentHasOpened)
                  Positioned(
                    bottom: 0,
                    left: 0,
                    right: 0,
                    height: sheetHeight,
                    child: MobileWorkspaceMotion(
                      active: visible,
                      hiddenOffset: const Offset(0, .08),
                      child: TickerMode(
                        enabled: visible,
                        child: Material(
                          key: const ValueKey('generation-agent-fullscreen'),
                          color: Theme.of(context).colorScheme.surface,
                          clipBehavior: Clip.antiAlias,
                          borderRadius: BorderRadius.vertical(
                            top: Radius.circular(half ? 18 : 0),
                          ),
                          child: FocusScope(
                            node: controller.agentFocusScope,
                            canRequestFocus: visible,
                            descendantsAreFocusable: visible,
                            child: AgentChatPanel(
                              key: const ValueKey(
                                'generation-agent-chat-panel',
                              ),
                              fullScreen: true,
                              generationCanvas: true,
                              onExpand: half ? controller.openAgentChat : null,
                              onClose: controller.handleAgentBack,
                              onOpenSettings: () =>
                                  controller.openAgentSettings(context),
                              headerWrapper: (child) =>
                                  MobileVerticalCloseGesture(
                                    key: const ValueKey(
                                      'generation-agent-close-drag-handle',
                                    ),
                                    closeDirection: AxisDirection.down,
                                    onClose: controller.closeAgentChat,
                                    onExpand: half
                                        ? controller.openAgentChat
                                        : null,
                                    child: child,
                                  ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
