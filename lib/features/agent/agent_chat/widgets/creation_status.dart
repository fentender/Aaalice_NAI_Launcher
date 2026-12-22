import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../shared/widgets/common/app_toast.dart';
import '../services/canvas_command.dart';
import 'workspace_assistant.dart';
import '../services/creation_command.dart';
import '../services/creation_images.dart';
import '../services/agent_chat_inline_image_policy.dart';
import '../../../generation/providers/generation/image_workflow_controller.dart';
import '../../../generation/providers/generation/local_generation_controller.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../../model_catalog/screens/model_candidates.dart';
import '../../../model_catalog/model_selection.dart';
import '../../agent/llm_types.dart';
import '../providers/agent_chat_notifier.dart';
import '../../../../shared/utils/localization_extension.dart';

typedef CanvasReply = ({String message, ModelCandidates? candidates});

Future<String?> dispatchCreation(WidgetRef ref, CreationCommand command) async {
  final l = ref.context.l10n;
  try {
    final sent = await ref
        .read(agentChatNotifierProvider.notifier)
        .sendCreation(command);
    return sent ? null : l.studio_unavailable;
  } on CreationImageError catch (e) {
    return switch (e) {
      CreationImageError.vision => l.creation_noVision,
      CreationImageError.tooLarge => l.agentChat_imageTooLarge(
        l.studio_ref,
        AgentChatInlineImagePolicy.maxMegabytes,
      ),
      CreationImageError.invalid => l.imagePicker_fileDataUnavailable,
    };
  }
}

Future<void> sendCanvasInstruction(
  WidgetRef ref,
  TextEditingController input,
  ValueChanged<CanvasReply?> status, {
  required void Function(String) fallback,
  bool fromComposer = false,
}) async {
  final context = ref.context;
  final draft = input.value;
  final goal = draft.text.trim();
  final l = context.l10n;
  void updated() => status((message: l.creation_updated, candidates: null));
  late final CreationCommand? command;
  command = canvasCommand(
    ref,
    goal,
    mounted: () => context.mounted,
    updated: updated,
    recommend: (items) {
      final current = command!.current;
      status((
        message: l.creation_working,
        candidates: ModelCandidates(
          key: ObjectKey(items),
          items: items,
          selected: ref.read(localGenerationProvider).selection ?? '',
          cloudModel: ref.read(generationParamsNotifierProvider).model,
          current: current,
          apply: (page, id, model, {recipe}) => selectCanvasModel(
            ref,
            id,
            model,
            recipe: recipe,
            context: page,
            current: () => page.mounted && current(),
            onApplied: updated,
          ),
          close: updated,
        ),
      ));
    },
  );
  if (command == null || goal.isEmpty) {
    if (ref.read(imageWorkflowControllerProvider).mode ==
            ImageWorkflowMode.base &&
        ref.read(generationParamsNotifierProvider).sourceImage != null) {
      if (goal.isNotEmpty) AppToast.warning(context, l.studio_unavailable);
      return;
    }
    fallback(goal);
    return;
  }
  if (!fromComposer && !await activateChat(ref, newImageTarget)) return;
  if (!context.mounted || input.text != draft.text) return;
  final state = ref.read(agentChatNotifierProvider);
  if (!state.routeReady || !command.available) {
    AppToast.info(context, l.studio_localOnly);
    return;
  }
  if (state.status == AgentChatRunStatus.running ||
      !fromComposer && state.composerText.isNotEmpty) {
    AppToast.warning(context, l.studio_composer);
    return;
  }
  input.clear();
  status((message: l.creation_working, candidates: null));
  final failure = await dispatchCreation(ref, command);
  if (!context.mounted ||
      failure == null ||
      (fromComposer &&
          ref.read(agentChatNotifierProvider).activeSessionId !=
              state.activeSessionId)) {
    return;
  }
  if (input.text.isEmpty) input.value = draft;
  status(null);
  AppToast.warning(context, failure);
}

class CreationStatus extends ConsumerWidget {
  const CreationStatus({
    super.key,
    required this.message,
    required this.open,
    required this.target,
    this.candidates,
  });
  CreationStatus.canvas(CanvasReply reply, {super.key, required this.open})
    : target = newImageTarget,
      message = reply.message,
      candidates = reply.candidates;
  final ModelCandidates? candidates;
  final String target;
  final String message;
  final VoidCallback open;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(agentChatNotifierProvider);
    final chat = ref.read(agentChatNotifierProvider.notifier);
    if (!chat.viewingTarget(target)) return const SizedBox.shrink();
    final last = state.messages.whereType<AssistantMessage>().lastOrNull;
    final busy = state.status == AgentChatRunStatus.running;
    final needsInput =
        state.approvalRequest != null || state.questionRequest != null;
    final text = needsInput
        ? context.l10n.common_confirm
        : busy
        ? message
        : state.error.isNotEmpty
        ? state.error
        : last?.text.trim() ?? message;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (candidates?.current() == true) candidates!,
        InkWell(
          onTap: open,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xffe5c790),
                    ),
                  ),
                ),
                if (busy)
                  TextButton(
                    onPressed: chat.abort,
                    child: Text(context.l10n.agentChat_stop),
                  ),
                const Icon(Icons.chevron_right, size: 16),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
