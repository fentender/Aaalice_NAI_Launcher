import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/utils/localization_extension.dart';
import '../providers/agent_chat_notifier.dart';

/// Keeps background conversation progress visible when the workspace is closed.
class AgentChatEntryButton extends ConsumerWidget {
  const AgentChatEntryButton({
    super.key,
    required this.onPressed,
    this.labeled = false,
    this.target,
  });
  const AgentChatEntryButton.indicator({super.key})
    : labeled = false,
      target = null,
      onPressed = null;

  final bool labeled;
  final String? target;

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(
      agentChatNotifierProvider.select(
        (state) => (
          running:
              state.status == AgentChatRunStatus.running || state.compacting,
          compacting: state.compacting,
          approval: state.approvalRequest != null,
          question: state.questionRequest != null,
          error: state.error.isNotEmpty,
        ),
      ),
    );
    final l10n = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final active = ref.watch(
      agentChatNotifierProvider.select((s) => s.activeSessionId),
    );
    final here = onPressed == null || active.isEmpty
        ? !labeled
        : ref.read(agentChatNotifierProvider.notifier).viewingTarget(target);
    final status = !here
        ? null
        : state.question
        ? l10n.userQuestion_waiting
        : state.approval
        ? l10n.agentChat_phaseAwaitingApproval
        : state.compacting
        ? l10n.agentChat_compacting
        : state.running
        ? l10n.agentChat_phaseResponding
        : state.error
        ? l10n.common_error
        : null;
    final icon = !here
        ? const Icon(Icons.auto_awesome)
        : state.question
        ? Icon(
            Icons.help_rounded,
            key: const ValueKey('agent-chat-entry-question'),
            color: colors.primary,
          )
        : state.approval
        ? Icon(Icons.pending_actions_rounded, color: colors.primary)
        : state.running
        ? SizedBox.square(
            dimension: 22,
            child: CircularProgressIndicator(
              key: const ValueKey('agent-chat-entry-running'),
              strokeWidth: 2,
              value: MediaQuery.disableAnimationsOf(context) ? 0.75 : null,
            ),
          )
        : state.error
        ? Icon(Icons.error_outline_rounded, color: colors.error)
        : const Icon(Icons.auto_awesome);
    final tooltip = status == null
        ? l10n.agentChat_tab
        : '${l10n.agentChat_tab} · $status';
    if (onPressed == null) {
      return Tooltip(
        message: tooltip,
        child: status == null
            ? Icon(
                Icons.auto_awesome_outlined,
                size: 19,
                color: colors.onSurfaceVariant,
              )
            : icon,
      );
    }
    const key = ValueKey('generation-agent-drawer-action');
    if (labeled) {
      return Tooltip(
        message: tooltip,
        child: TextButton(
          key: const ValueKey('canvas-agent-menu'),
          onPressed: onPressed,
          style: TextButton.styleFrom(
            foregroundColor: colors.onSurface,
            padding: const EdgeInsets.symmetric(horizontal: 6),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                status == null
                    ? const Icon(Icons.auto_awesome, size: 18)
                    : icon,
                const SizedBox(width: 6),
                Text(l10n.creation_ai),
                const Icon(Icons.keyboard_arrow_down, size: 16),
              ],
            ),
          ),
        ),
      );
    }
    return IconButton(
      key: key,
      tooltip: tooltip,
      onPressed: onPressed,
      icon: icon,
    );
  }
}
