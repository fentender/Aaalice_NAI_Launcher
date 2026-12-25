import 'package:flutter/material.dart';

import '../../../../shared/widgets/common/owned_scroll_controller.dart';
import 'mobile_generation_chrome.dart';
import 'mobile_generation_controller.dart';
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
        body: MobileGenerationWorkspace(
          key: const ValueKey('generation-mobile-primary-workspaces'),
          controller: controller,
          data: data,
          promptInputController: promptInputController,
          promptInputKey: promptInputKey,
        ),
      ),
    );
  }
}
