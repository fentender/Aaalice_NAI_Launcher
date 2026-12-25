import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../design_system/components/themed_button.dart';
import '../../../../design_system/feedback/app_toast.dart';
import '../../../../design_system/layouts/adaptive_presenter.dart';
import '../../../../infrastructure/gateway/local_composition.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../creation/application/canvas_model_operations.dart';
import '../../../creation/presentation/generation_summary.dart';
import 'creation_status.dart';

class AgentChatCanvasChangeActions extends ConsumerStatefulWidget {
  const AgentChatCanvasChangeActions({
    super.key,
    required this.sessionId,
    required this.change,
    required this.controlsLocked,
    this.openConversation,
  });

  final String sessionId;
  final CanvasCreationChange change;
  final bool controlsLocked;
  final Widget? openConversation;

  @override
  ConsumerState<AgentChatCanvasChangeActions> createState() =>
      _AgentChatCanvasChangeActionsState();
}

class _AgentChatCanvasChangeActionsState
    extends ConsumerState<AgentChatCanvasChangeActions> {
  bool _undoing = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final changes = ThemedButton(
      compact: true,
      style: ThemedButtonStyle.text,
      onPressed: _showChanges,
      label: Text(l10n.canvasAssistant_showChanges),
    );
    final undo = ThemedButton(
      compact: true,
      style: ThemedButtonStyle.text,
      isLoading: _undoing,
      onPressed: widget.controlsLocked ? null : _undo,
      label: Text(l10n.canvasAssistant_undo),
    );
    final open = widget.openConversation;
    if (open == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Wrap(spacing: 4, children: [changes, undo]),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final minimumRowWidth =
            300 * (MediaQuery.textScalerOf(context).scale(14) / 14);
        if (constraints.maxWidth < minimumRowWidth) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [changes, undo, open],
          );
        }
        return Row(
          spacing: 4,
          children: [
            Expanded(flex: 4, child: changes),
            Expanded(flex: 3, child: undo),
            Expanded(flex: 5, child: open),
          ],
        );
      },
    );
  }

  Future<void> _showChanges() {
    final change = widget.change;
    return AdaptivePresenter.showPanel<void>(
      context: context,
      title: context.l10n.canvasAssistant_showChanges,
      builder: (context, scrollController) => ListView(
        controller: scrollController,
        padding: const EdgeInsets.all(16),
        children: [
          _CanvasChangeSnapshot(
            title: context.l10n.editor_original,
            snapshot: change.before,
          ),
          const SizedBox(height: 16),
          _CanvasChangeSnapshot(
            title: context.l10n.creation_updated,
            snapshot: change.after,
          ),
        ],
      ),
    );
  }

  Future<void> _undo() async {
    if (_undoing) return;
    final session = widget.sessionId;
    final change = widget.change;
    final replies = ref.read(canvasAssistantRepliesProvider.notifier);
    setState(() => _undoing = true);
    try {
      if (await change.undo()) {
        replies.finishUndo(session, change);
      } else if (mounted) {
        AppToast.warning(context, context.l10n.canvasAssistant_undoConflict);
      }
    } finally {
      if (mounted) setState(() => _undoing = false);
    }
  }
}

class _CanvasChangeSnapshot extends StatelessWidget {
  const _CanvasChangeSnapshot({required this.title, required this.snapshot});

  final String title;
  final CanvasCreationSnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final fields = snapshot.prompt.effectiveFields;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        Text(title, style: Theme.of(context).textTheme.titleMedium),
        GenerationSummary(
          data: GenerationSummaryData(
            model: snapshot.modelId,
            operation: snapshot.operation,
            parameters: snapshot.parameters?.values ?? const {},
            locks: snapshot.parameters?.locks,
            conditions: LocalConditions(
              references: snapshot.conditions.references,
              upscaler: snapshot.conditions.upscaler,
              upscaleInputs: snapshot.conditions.upscaleInputs,
            ),
          ),
        ),
        if (fields.isNotEmpty)
          SelectableText('${l10n.prompt_positivePrompt} · ${fields.first}'),
        if (fields.length > 1)
          SelectableText('${l10n.prompt_negativePrompt} · ${fields[1]}'),
        for (final lora in snapshot.loras)
          Text(
            [
              lora.id,
              '${l10n.composition_modelStrength} ${lora.modelStrength}',
              if (lora.clipStrength case final strength?)
                '${l10n.composition_clipStrength} $strength',
              if (!lora.enabled) l10n.common_disabled,
            ].join(' · '),
          ),
      ],
    );
  }
}
