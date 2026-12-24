import '../../../agent/agent/agent_types.dart';
import '../../../agent/agent_chat/services/defined_agent_tool.dart';
import '../../application/canvas_model_operations.dart';

AgentToolPlan canvasAgentToolPlan(
  CanvasModelOperations operations,
  CanvasAgentPreparation preparation, {
  required bool Function() current,
  void Function(CanvasModelEdit)? onCommitted,
  required Future<AgentToolResult> Function(
    CanvasAgentApplication,
    AbortSignal?,
  )
  complete,
}) {
  if (preparation case CanvasAgentPreparationRejected(:final outcome)) {
    return AgentToolPlan.rejected(
      outcome.code!,
      outcome.message!,
      details: outcome.details,
    );
  }
  final edit = preparation as PreparedCanvasAgentEdit;
  bool targetCurrent() => current() && edit.baseline.current;
  final locked = Set<String>.unmodifiable(edit.lockedChanges.keys);
  final version = edit.model.operationVersion;
  final composition = edit.composition;
  return AgentToolPlan(
    current: targetCurrent,
    requiresApproval: locked.isNotEmpty || edit.switchesToTextOnly,
    approvalArgs: {
      'target': 'current_canvas',
      'computer': edit.baseline.pairingTarget,
      'model': edit.modelId,
      'workflow': edit.model.id,
      if (version != null) 'operation_revision': version.revision,
      if (composition != null && !composition.isEmpty)
        'conditions': {
          ...composition.toJson(),
          if (composition.references.isNotEmpty)
            'references': [
              for (final reference in composition.references)
                reference.toJson()..remove('image'),
            ],
        },
      if (locked.isNotEmpty) 'locked_changes': edit.lockedChanges,
      if (edit.switchesToTextOnly)
        'operation': 'switch_to_text_generation_and_keep_source_image',
    },
    execute: (signal, _) async {
      final application = await operations.applyPreparedCanvasEdit(
        edit,
        current: () => current() && signal?.aborted != true,
        approvedLocked: locked,
        approveTextOnly: edit.switchesToTextOnly,
        onCommitted: onCommitted,
      );
      if (application case CanvasAgentApplicationRejected(:final outcome)) {
        return agentToolError(
          outcome.code!,
          outcome.message!,
          details: outcome.details,
        );
      }
      return complete(application, signal);
    },
  );
}
