import '../../../agent/agent/agent_types.dart';
import '../../../agent/agent/resources/agent_chat_resource_reference_codec.dart';
import '../../../agent/agent_chat/services/defined_agent_tool.dart';
import 'generation_history_service.dart';
import 'generation_interrogation_service.dart';
import 'generation_status_service.dart';
import 'generation_tool_limits.dart';

class GenerationToolDefinitions {
  GenerationToolDefinitions({
    required GenerationInterrogationService interrogation,
    required GenerationStatusService status,
    required Map<String, dynamic> Function() settings,
    required GenerationHistoryService history,
  }) : _interrogation = interrogation,
       _status = status,
       _settings = settings,
       _history = history;

  final GenerationInterrogationService _interrogation;
  final GenerationStatusService _status;
  final Map<String, dynamic> Function() _settings;
  final GenerationHistoryService _history;

  List<AgentTool> tools() {
    return [
      DefinedAgentTool(
        name: 'interrogate_image',
        label: 'Interrogate Image',
        description:
            'Reverse-engineer a prompt from an image. '
            'Returns English comma-separated tags. Routing: uses the '
            'current chat model directly when it supports image input; '
            'the dedicated "reverse" vision model (Settings > '
            'Integrations) is only a fallback and is NOT required. '
            'Provide exactly one source: attachment_index for an inline image '
            'in the latest user message (1-based in message order), '
            'resource_ref for an application image, or path for an existing '
            'local image file. Inline attachments have no file path; never '
            'invent a path for them.',
        parameters: const {
          'type': 'object',
          'properties': {
            'attachment_index': {
              'type': 'integer',
              'minimum': 1,
              'description': '1-based image index in the latest user message.',
            },
            'resource_ref': AgentChatResourceReferenceCodec.jsonSchema,
            'path': {
              'type': 'string',
              'description':
                  'Image file path (workspace-relative or absolute).',
            },
          },
          'required': <String>[],
          'additionalProperties': false,
        },
        executeWithControl: _interrogation.interrogate,
      ),
      DefinedAgentTool(
        name: 'get_generation_status',
        label: 'Get Generation Status',
        description:
            'Report current generation progress, queue statistics, '
            'and stable references for recently generated images.',
        parameters: const {
          'type': 'object',
          'properties': <String, dynamic>{},
          'required': <String>[],
          'additionalProperties': false,
        },
        executeFn: (_, __) async => agentToolJsonResult(_status.statusJson()),
      ),
      DefinedAgentTool(
        name: 'get_recent_images',
        label: 'Get Recent Images',
        description:
            'Return the newest saved images in generation history, including '
            'queue outputs. The path field '
            'is the exact workspace-relative argument for read and '
            'resource_ref is the application-owned identity for resource '
            'tools. Never derive one from the other. "limit" is required on '
            'every call. When the user '
            'requests a specific number, pass that exact number.',
        parameters: const {
          'type': 'object',
          'properties': {
            'limit': {
              'type': 'integer',
              'minimum': 1,
              'maximum': generationToolMaxRecentImageLimit,
              'description':
                  'Required number of newest images to return. Use the exact '
                  'number requested by the user; maximum '
                  '$generationToolMaxRecentImageLimit.',
            },
          },
          'required': ['limit'],
          'additionalProperties': false,
        },
        executeFn: (_, params) => _history.recentImages(params),
      ),
      DefinedAgentTool(
        name: 'get_generation_settings',
        label: 'Get Generation Settings',
        description:
            'Read the current computer canvas operation and its workflow '
            'draft parameters. The selected workflow determines valid fields.',
        parameters: const {
          'type': 'object',
          'properties': <String, dynamic>{},
          'additionalProperties': false,
        },
        executeFn: (_, __) async => agentToolJsonResult(_settings()),
      ),
    ];
  }
}
