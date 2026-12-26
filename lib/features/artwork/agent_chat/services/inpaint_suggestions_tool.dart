import '../../../agent/agent_chat/services/defined_agent_tool.dart';
import '../../../agent/agent_chat/services/toolbox_json.dart';

DefinedAgentTool inpaintSuggestionsTool({
  required String label,
  required bool Function() current,
  required void Function(List<String>) showSuggestions,
}) => DefinedAgentTool(
  name: 'suggest_local_prompts',
  label: label,
  description:
      'Offer positive prompt alternatives for the selected image region.',
  parameters: toolboxObject(
    properties: {
      'prompts': {
        'type': 'array',
        'items': {'type': 'string'},
      },
    },
    required: ['prompts'],
  ),
  executeFn: (_, args) async {
    if (!current()) {
      return agentToolError('target_changed', 'Selection changed');
    }
    final values = (args['prompts'] as List)
        .cast<String>()
        .where((value) => value.trim().isNotEmpty)
        .toList();
    showSuggestions(values);
    return agentToolJsonResult({'suggested': values.length});
  },
);
