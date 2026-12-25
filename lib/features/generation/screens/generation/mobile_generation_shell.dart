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
    final assistantVisible = controller.agentFullScreen;
    return PopScope<void>(
      canPop: controller.canPopRoute(data),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) controller.handleBack(data);
      },
      child: MobileGenerationChrome(
        controller: controller,
        data: data,
        historyViewport: historyViewport,
        body: Stack(
          key: const ValueKey('generation-mobile-primary-workspaces'),
          fit: StackFit.expand,
          children: [
            MobileGenerationWorkspace(
              controller: controller,
              data: data,
              promptInputController: promptInputController,
              promptInputKey: promptInputKey,
            ),
            if (controller.agentHasOpened)
              MobileWorkspaceMotion(
                active: assistantVisible,
                hiddenOffset: const Offset(0, .08),
                child: TickerMode(
                  enabled: assistantVisible,
                  child: Material(
                    key: const ValueKey('generation-agent-fullscreen'),
                    color: Theme.of(context).colorScheme.surface,
                    clipBehavior: Clip.antiAlias,
                    child: FocusScope(
                      node: controller.agentFocusScope,
                      canRequestFocus: assistantVisible,
                      descendantsAreFocusable: assistantVisible,
                      child: AgentChatPanel(
                        key: const ValueKey('generation-agent-chat-panel'),
                        fullScreen: true,
                        generationCanvas: true,
                        onClose: controller.handleAgentBack,
                        headerWrapper: (child) => MobileVerticalCloseGesture(
                          key: const ValueKey(
                            'generation-agent-close-drag-handle',
                          ),
                          closeDirection: AxisDirection.down,
                          onClose: controller.closeAgentChat,
                          child: child,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
