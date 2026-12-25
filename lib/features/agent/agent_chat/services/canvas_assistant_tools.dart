import '../../../../infrastructure/gateway/local_composition.dart';
import '../../../creation/agent_chat/services/canvas_command.dart';
import '../../../creation/application/canvas_model_operations.dart';
import '../../agent/agent_types.dart';
import 'defined_agent_tool.dart';
import 'toolbox_json.dart';

List<AgentTool> buildCanvasAssistantTools(
  CanvasModelOperations operations,
  CanvasAgentCreationEdits edits,
) => [
  DefinedAgentTool(
    name: 'list_canvas_loras',
    label: 'List canvas LoRAs',
    description:
        'Read the current model’s published LoRAs and their availability, '
        'strength ranges, required reference roles, and ordered selections.',
    parameters: toolboxObject(),
    executeFn: (_, _) async {
      if (!edits.current) return _stale();
      final baseline = edits.baseline;
      final choices = operations.loraChoices(baseline, agent: true);
      return agentToolJsonResult({
        'model': baseline.selection,
        'workflow': baseline.original?.model.id,
        'available': [
          for (final item in choices)
            {
              'id': item.id,
              'availability': item.availability.name,
              if (item.option case final option?) ...{
                'name': option.name,
                'min_strength': option.min,
                'max_strength': option.max,
                'default_strength': option.initial,
                'allows_text_encoder': option.clip,
                'agent_writable': option.agent,
              },
              if (item.reason case final reason?) 'reason': reason,
              if (item.requiredRole case final role?) 'required_role': role,
            },
        ],
        'selections': baseline.selectedLoras
            .map((item) => item.toJson())
            .toList(),
      });
    },
  ),
  DefinedAgentTool(
    name: 'set_canvas_loras',
    label: 'Edit canvas LoRAs',
    description:
        'Update the ordered LoRA selections for this canvas and model. '
        'Read list_canvas_loras first. The selections are the complete new '
        'list. Preserve unchanged and non-writable entries. Disabled entries '
        'stay in the current model’s memory without affecting generation.',
    parameters: toolboxObject(
      properties: const {
        'selections': {
          'type': 'array',
          'items': {
            'type': 'object',
            'properties': {
              'id': {'type': 'string', 'minLength': 1},
              'strength_model': {'type': 'number'},
              'strength_clip': {'type': 'number'},
              'enabled': {'type': 'boolean'},
            },
            'required': ['id', 'strength_model', 'enabled'],
            'additionalProperties': false,
          },
        },
      },
      required: const ['selections'],
    ),
    executionModeOverride: ToolExecutionMode.sequential,
    plan: (_, args, _) {
      final baseline = edits.baseline;
      if (!edits.current) {
        return AgentToolPlan.rejectedResult(_stale());
      }
      final selections = List<LoraSelection>.unmodifiable([
        for (final item in (args['selections'] as List).cast<Map>())
          LoraSelection(
            LocalLora.fromJson(item),
            enabled: item['enabled'] as bool,
          ),
      ]);
      return AgentToolPlan(
        current: () => edits.current && identical(edits.baseline, baseline),
        requiresApproval: false,
        approvalArgs: {
          ..._target(baseline),
          'selections': selections.map((item) => item.toJson()).toList(),
          'conditions': {
            'loras': [
              for (final item in selections)
                if (item.enabled) item.configuration.toRequestJson(),
            ],
          },
        },
        execute: (signal, _) async {
          throwIfAborted(signal);
          final result = await edits.changeLoras(
            selections,
            stillCurrent: () => signal?.aborted != true,
          );
          return switch (result.status) {
            CreationEditStatus.applied => agentToolJsonResult({
              'ok': true,
              ..._target(edits.baseline),
              'selections': edits.baseline.selectedLoras
                  .map((item) => item.toJson())
                  .toList(),
            }),
            CreationEditStatus.stale => _stale(),
            CreationEditStatus.locked => agentToolError(
              'locked_terms_violation',
              'The edit would modify protected terms.',
            ),
            CreationEditStatus.rejected => agentToolError(
              'incompatible_loras',
              result.reason ?? 'The LoRA selection was rejected.',
            ),
          };
        },
      );
    },
  ),
  DefinedAgentTool(
    name: 'draw_canvas_random_tags',
    label: 'Draw canvas tags',
    description:
        'Draw and apply tags from the current canvas dictionary. '
        'Preserves protected tags. Specify field 0 for the positive prompt '
        'or field 1 for the negative prompt. Do not submit generation.',
    parameters: toolboxObject(
      properties: const {
        'field': {'type': 'integer', 'minimum': 0, 'maximum': 1},
        'group': {'type': 'integer', 'minimum': 0},
        'seed': {'type': 'integer', 'minimum': 0},
      },
    ),
    executionModeOverride: ToolExecutionMode.sequential,
    plan: (_, args, _) {
      final baseline = edits.baseline;
      if (!edits.current) {
        return AgentToolPlan.rejectedResult(_stale());
      }
      final field = args['field'] as int? ?? 0;
      final group = args['group'] as int?;
      final seed = args['seed'] as int?;
      return AgentToolPlan(
        current: () => edits.current && identical(edits.baseline, baseline),
        requiresApproval: false,
        approvalArgs: {
          ..._target(baseline),
          'field': field,
          if (group != null) 'group': group,
          if (seed != null) 'seed': seed,
        },
        execute: (signal, _) async {
          throwIfAborted(signal);
          final applied = await edits.changeTagRandom(
            field: field,
            group: group,
            seed: seed,
            stillCurrent: () => signal?.aborted != true,
          );
          return applied != null
              ? agentToolJsonResult({
                  'ok': true,
                  'field': field,
                  'prompt': applied,
                })
              : edits.current
              ? agentToolError(
                  'random_draw_rejected',
                  'The canvas dictionary did not apply a draw.',
                )
              : _stale();
        },
      );
    },
  ),
];

Map<String, Object?> _target(CanvasModelEdit baseline) => {
  'target': 'current_canvas',
  'computer': baseline.pairingTarget,
  'model': baseline.selection,
  'workflow': baseline.original?.model.id,
};

AgentToolResult _stale() => agentToolError(
  'target_changed',
  'The canvas changed. Inspect the current canvas again.',
);
