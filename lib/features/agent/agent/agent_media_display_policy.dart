enum AgentToolMediaPresentation { none, modelOnly, conversation }

/// Product-level presentation rules for tool media in persisted transcripts.
const Map<String, AgentToolMediaPresentation> agentToolMediaPresentation = {
  'inspect_images': AgentToolMediaPresentation.modelOnly,
  'inspect_local_generation_images': AgentToolMediaPresentation.modelOnly,
  'deliver_local_generation_images': AgentToolMediaPresentation.conversation,
  'display_images': AgentToolMediaPresentation.conversation,
  'generate_image': AgentToolMediaPresentation.conversation,
  'submit_generation': AgentToolMediaPresentation.conversation,
  'submit_generation_target': AgentToolMediaPresentation.conversation,

  // Historical conversations used this tool as an explicit display action.
  'preview_generated_image': AgentToolMediaPresentation.conversation,
};

bool agentToolDisplaysMedia(String toolName) =>
    agentToolMediaPresentation[toolName] ==
    AgentToolMediaPresentation.conversation;
