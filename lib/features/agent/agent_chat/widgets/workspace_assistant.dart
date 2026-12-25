import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../design_system/feedback/app_toast.dart';
import '../providers/agent_chat_notifier.dart';
import 'agent_chat_entry_button.dart';
import 'agent_chat_panel.dart';

export '../../../creation/agent_chat/services/creation_command.dart'
    show artworkTarget;
export 'canvas_assistant_input.dart'
    show
        CanvasAssistantInput,
        attachCanvasAssistantImages,
        hasUnsentCanvasAssistantDraft;

const newImageTarget = 'generation';

class AssistantHost extends InheritedWidget {
  const AssistantHost({super.key, required this.open, required super.child});
  final VoidCallback open;

  @override
  bool updateShouldNotify(AssistantHost oldWidget) => open != oldWidget.open;
}

void openCanvasChat(BuildContext context) {
  final host = context.getInheritedWidgetOfExactType<AssistantHost>();
  if (host != null) {
    host.open();
    return;
  }
  Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (ctx) => PopScope<void>(
        canPop: MediaQuery.viewInsetsOf(ctx).bottom == 0,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) FocusManager.instance.primaryFocus?.unfocus();
        },
        child: Scaffold(
          body: SafeArea(
            child: AgentChatPanel(
              fullScreen: true,
              onClose: () => Navigator.maybePop(ctx),
            ),
          ),
        ),
      ),
    ),
  );
}

Future<bool> activateChat(WidgetRef ref, String? target) async {
  final context = ref.context;
  final chat = ref.read(agentChatNotifierProvider.notifier);
  final active = await chat.activateTarget(target);
  if (!context.mounted) return false;
  if (active) chat.clearArtworkBinding();
  if (!active) AppToast.info(context, context.l10n.studio_composer);
  return active;
}

class GeneralAssistant extends ConsumerWidget {
  const GeneralAssistant({super.key, this.open});
  final VoidCallback? open;

  @override
  Widget build(BuildContext context, WidgetRef ref) => AgentChatEntryButton(
    onPressed: () async {
      if (await activateChat(ref, null) && context.mounted) {
        (open ?? () => openCanvasChat(context))();
      }
    },
  );
}

class CanvasAssistant extends ConsumerWidget {
  const CanvasAssistant({super.key, required this.target, required this.open});

  final String target;
  final VoidCallback open;

  @override
  Widget build(BuildContext context, WidgetRef ref) => AgentChatEntryButton(
    labeled: true,
    target: target,
    onPressed: () async {
      if (await activateChat(ref, target) && context.mounted) open();
    },
  );
}
