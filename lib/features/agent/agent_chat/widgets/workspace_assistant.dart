import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../shared/widgets/common/app_toast.dart';
import '../../../generation/screens/generation/widgets/parameter_menu.dart';
import '../providers/agent_chat_notifier.dart';
import 'agent_chat_entry_button.dart';
import 'agent_chat_panel.dart';

const newImageTarget = 'generation';
String artworkTarget(String id) => 'artwork:$id';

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
      builder: (ctx) => Scaffold(
        body: SafeArea(
          child: AgentChatPanel(
            fullScreen: true,
            onClose: () => Navigator.pop(ctx),
          ),
        ),
      ),
    ),
  );
}

Future<bool> activateChat(
  WidgetRef ref,
  String? target, {
  bool fresh = false,
  String? artwork,
}) async {
  final context = ref.context;
  final active = await ref
      .read(agentChatNotifierProvider.notifier)
      .enterTarget(
        target,
        fresh: fresh,
        artwork: target?.startsWith('artwork:') == true ? target : artwork,
      );
  if (!context.mounted) return false;
  if (!active) AppToast.info(context, context.l10n.studio_composer);
  return active;
}

class GeneralAssistant extends ConsumerWidget {
  const GeneralAssistant({super.key, this.open, this.artwork});
  final String? artwork;
  final VoidCallback? open;

  @override
  Widget build(BuildContext context, WidgetRef ref) => AgentChatEntryButton(
    onPressed: () async {
      if (await activateChat(ref, null, artwork: artwork) && context.mounted) {
        (open ?? () => openCanvasChat(context))();
      }
    },
  );
}

class CanvasAssistant extends ConsumerWidget {
  const CanvasAssistant({
    super.key,
    required this.target,
    required this.title,
    required this.open,
    this.onTarget,
  });

  final String target;
  final String title;
  final VoidCallback open;
  final VoidCallback? onTarget;

  Future<void> history(BuildContext context, WidgetRef ref) async {
    final chat = ref.read(agentChatNotifierProvider.notifier);
    await chat.ensureInitialized();
    if (!context.mounted) return;
    final state = ref.read(agentChatNotifierProvider);
    final id = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (sheet) => ListView(
        shrinkWrap: true,
        children: [
          for (final item in state.sessions)
            ListTile(
              selected: item.id == state.activeSessionId,
              title: Text(
                item.name.isEmpty ? context.l10n.agentChat_newChat : item.name,
              ),
              onTap: () => Navigator.pop(sheet, item.id),
            ),
        ],
      ),
    );
    if (!context.mounted || id == null) return;
    await chat.switchSession(id);
    if (context.mounted &&
        ref.read(agentChatNotifierProvider).activeSessionId == id) {
      open();
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    return ParameterMenu(
      button: (toggle) => AgentChatEntryButton(
        labeled: true,
        target: target,
        onPressed: toggle,
      ),
      content: (close) {
        Widget option(IconData icon, String label, VoidCallback action) =>
            ListTile(
              leading: Icon(icon),
              title: Text(label),
              onTap: () {
                close();
                action();
              },
            );
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            option(Icons.check, title, () async {
              if (await activateChat(ref, target) && context.mounted) {
                (onTarget ?? open)();
              }
            }),
            option(Icons.auto_awesome, l.workspace_general, () async {
              if (await activateChat(
                    ref,
                    null,
                    artwork: target == newImageTarget ? null : target,
                  ) &&
                  context.mounted) {
                open();
              }
            }),
            option(
              Icons.history,
              l.workspace_history,
              () => history(context, ref),
            ),
            option(Icons.add, l.workspace_newChat, () async {
              if (await activateChat(ref, target, fresh: true) &&
                  context.mounted) {
                open();
              }
            }),
          ],
        );
      },
    );
  }
}
