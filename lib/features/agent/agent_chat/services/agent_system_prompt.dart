import '../../agent/agent_system_prompt.dart';
import '../../agent/harness/harness_types.dart';
import '../../data/models/agent/agent_settings.dart';

String buildAgentSystemPromptBody() =>
    'You are the assistant in TheWorld, helping users create images and work '
    'with their creative resources. Choose tools and methods according to the '
    'user’s goal and context. Use actual tool results to assess what happened '
    'and resolve correctable errors within the request. Ask when necessary '
    'information or a decision is missing. Reply in the user’s language.';

String formatAgentSkillInventory(Iterable<HarnessSkill> skills) {
  final formatted = formatSkillsForSystemPrompt(skills.toList(growable: false));
  return formatted.isEmpty
      ? ''
      : formatted.substring(formatted.indexOf('<available_skills>'));
}

String buildAgentSystemPrompt({
  required String workspacePath,
  required String skillBlock,
  bool hasWorkspaceAccess = true,
  bool fullAccess = false,
  String customInstructions = '',
  AgentSystemPromptMode mode = AgentSystemPromptMode.append,
}) {
  final facts = [
    if (hasWorkspaceAccess)
      'Image export workspace: $workspacePath. File access: '
          '${fullAccess ? 'Full Access' : 'workspace only'}.',
    if (skillBlock.isNotEmpty) skillBlock,
  ];
  return composeAgentSystemPrompt(
    builtInPrompt: buildAgentSystemPromptBody(),
    customInstructions: customInstructions,
    mode: mode,
    runtimeContext: facts.isEmpty
        ? ''
        : [
            '<aaalice_runtime_context>',
            ...facts,
            '</aaalice_runtime_context>',
          ].join('\n'),
  );
}
