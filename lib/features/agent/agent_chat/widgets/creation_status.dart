import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../design_system/feedback/app_toast.dart';
import '../../../creation/agent_chat/services/canvas_command.dart';
import 'workspace_assistant.dart';
import '../../../creation/agent_chat/services/creation_command.dart';
import '../services/creation_images.dart';
import '../services/canvas_assistant_tools.dart';
import '../services/agent_chat_inline_image_policy.dart';
import '../../../creation/application/canvas_model_operations.dart';
import '../../../generation/providers/generation/local_generation_controller.dart';
import '../../../model_catalog/screens/model_candidates.dart';
import '../../../model_catalog/model_selection.dart';
import '../../agent/llm_types.dart';
import '../providers/agent_chat_notifier.dart';
import '../../../../shared/utils/localization_extension.dart';

typedef CanvasReply = ({String message, ModelCandidates? candidates});
typedef CanvasAssistantFeedback = ({
  CanvasReply? reply,
  CanvasCreationChange? change,
});

final canvasAssistantRepliesProvider =
    NotifierProvider<
      CanvasAssistantReplies,
      Map<String, CanvasAssistantFeedback>
    >(CanvasAssistantReplies.new);

class CanvasAssistantReplies
    extends Notifier<Map<String, CanvasAssistantFeedback>> {
  @override
  Map<String, CanvasAssistantFeedback> build() => const {};

  void setReply(String session, CanvasReply? reply) {
    state = {...state, session: (reply: reply, change: state[session]?.change)};
  }

  void setChange(String session, CanvasCreationChange change) {
    state = {...state, session: (reply: state[session]?.reply, change: change)};
  }

  void finishUndo(String session, CanvasCreationChange change) {
    if (!identical(state[session]?.change, change)) return;
    state = {...state}..remove(session);
  }
}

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

/// 返回是否由画布命令处理。无可编辑工作流时交回普通问答。
Future<bool> sendCanvasInstruction(
  WidgetRef ref,
  String instruction,
  List<UserContent> content, {
  required ValueChanged<CanvasReply?> status,
  required bool Function() stillCurrent,
  required bool Function() scopeCurrent,
  required Future<void> Function() onAccepted,
  void Function(CanvasCreationChange change)? onChanged,
}) async {
  final context = ref.context;
  final l = context.l10n;
  void updated() => status((message: l.creation_updated, candidates: null));
  late final CreationCommand? command;
  command = canvasCommand(
    ref,
    instruction,
    mounted: scopeCurrent,
    updated: updated,
    onChanged: onChanged,
    buildCanvasTools: (edits) => buildCanvasAssistantTools(
      ref.read(canvasModelOperationsProvider),
      edits,
    ),
    recommend: (items) {
      final current = command!.current;
      status((
        message: l.creation_working,
        candidates: ModelCandidates(
          key: ObjectKey(items),
          items: items,
          selected: ref.read(localGenerationProvider).canvas.selection ?? '',
          current: current,
          apply: (page, id, {recipe}) => selectCanvasModel(
            ref,
            id,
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
  if (command == null) return false;
  final state = ref.read(agentChatNotifierProvider);
  if (!state.routeReady || !command.available) {
    AppToast.info(context, l.studio_localOnly);
    return true;
  }
  if (state.status == AgentChatRunStatus.running) return true;

  final chat = ref.read(agentChatNotifierProvider.notifier);
  final bool sent;
  try {
    sent = await chat.sendCanvasComposerContent(
      command,
      content,
      current: stillCurrent,
      onAccepted: onAccepted,
    );
  } on CreationImageError catch (error) {
    if (context.mounted && error == CreationImageError.vision) {
      AppToast.warning(context, l.creation_noVision);
    }
    return true;
  }
  if (!sent && context.mounted && stillCurrent()) {
    AppToast.warning(context, l.studio_unavailable);
  }
  return true;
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
    final related = chat.hasOperationForTarget(target);
    final last = related
        ? state.messages.whereType<AssistantMessage>().lastOrNull
        : null;
    final busy = related && state.status == AgentChatRunStatus.running;
    final needsInput =
        related &&
        (state.approvalRequest != null || state.questionRequest != null);
    final text = needsInput
        ? context.l10n.common_confirm
        : busy
        ? message
        : related && state.error.isNotEmpty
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
