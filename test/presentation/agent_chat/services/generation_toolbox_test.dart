import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image/image.dart' as image_lib;
import 'package:nai_launcher/features/agent/agent/agent_types.dart';
import 'package:nai_launcher/features/agent/data/models/agent/agent_settings.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/defined_agent_tool.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/execution_toolbox.dart';
import 'package:nai_launcher/features/generation/agent_chat/services/generation_toolbox.dart';
import 'package:nai_launcher/features/prompt/data/models/prompt_assistant/prompt_assistant_models.dart';
import 'package:nai_launcher/features/generation/providers/image_generation_provider.dart';

import '../../../helpers/queue_execution_harness.dart';

final _refProvider = Provider<Ref>((ref) => ref);

Ref _makeRef(ProviderContainer container) => container.read(_refProvider);

Map<String, dynamic> _json(AgentToolResult result) =>
    jsonDecode(result.content.whereType<ToolResultTextContent>().single.text)
        as Map<String, dynamic>;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('registers image generation tools', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final tools = GenerationToolbox(_makeRef(container)).tools();
    expect(
      tools.map((t) => t.name),
      containsAll([
        'interrogate_image',
        'get_recent_images',
        'get_generation_settings',
        'get_generation_status',
        'get_generation_source_image',
        'set_generation_source_image',
        'clear_generation_source_image',
      ]),
    );
  });

  test(
    'image capability follows AgentSettings instead of legacy chat routing',
    () {
      final defaults = PromptAssistantConfigState.defaults();
      final promptAssistant = defaults.copyWith(
        providers: const [
          ProviderConfig(
            id: 'legacy-provider',
            name: 'Legacy',
            baseUrl: 'https://legacy.test',
            allowImageInput: true,
          ),
          ProviderConfig(
            id: 'agent-provider',
            name: 'Agent',
            baseUrl: 'https://agent.test',
            allowImageInput: false,
          ),
        ],
        models: const [
          ModelConfig(
            providerId: 'legacy-provider',
            name: 'legacy-model',
            displayName: 'Legacy',
            forTask: AssistantTaskType.chat,
          ),
          ModelConfig(
            providerId: 'agent-provider',
            name: 'agent-model',
            displayName: 'Agent',
            forTask: AssistantTaskType.chat,
          ),
        ],
        routing: defaults.routing.copyWith(
          chatProviderId: 'legacy-provider',
          chatModel: 'legacy-model',
        ),
      );

      expect(
        GenerationToolbox.agentChatSupportsImage(
          settings: const AgentSettings(
            chat: AgentChatConfig(
              modelReference: AgentModelReference(
                providerId: 'agent-provider',
                model: 'agent-model',
              ),
            ),
          ),
          promptAssistant: promptAssistant,
        ),
        isFalse,
      );
      expect(
        GenerationToolbox.agentChatSupportsImage(
          settings: const AgentSettings(
            chat: AgentChatConfig(
              modelReference: AgentModelReference(
                providerId: 'legacy-provider',
                model: 'legacy-model',
              ),
            ),
          ),
          promptAssistant: promptAssistant.copyWith(routing: defaults.routing),
        ),
        isTrue,
      );
    },
  );

  test('interrogate_image observes an already aborted signal', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final tool = GenerationToolbox(
      _makeRef(container),
    ).tools().firstWhere((t) => t.name == 'interrogate_image');
    final controller = AbortController()..abort();

    expect(
      () => tool.execute('t-interrogate-abort', const {
        'path': 'unused.png',
      }, controller.signal),
      throwsStateError,
    );
  });

  test('error details cannot replace the fixed result keys', () {
    final json = _json(
      agentToolError(
        'real_code',
        'real message',
        details: const {
          'ok': true,
          'code': 'forged',
          'message': 'forged',
          'extra': 1,
        },
      ),
    );

    expect(json['ok'], isFalse);
    expect(json['code'], 'real_code');
    expect(json['message'], 'real message');
    expect(json['extra'], 1);
  });

  test('get_recent_images honors the requested newest-image limit', () async {
    final workspace = await Directory.systemTemp.createTemp(
      'generation-history-',
    );
    addTearDown(() => workspace.delete(recursive: true));
    final imageBytes = Uint8List.fromList(
      image_lib.encodePng(image_lib.Image(width: 1, height: 1)),
    );
    final history = [
      for (var index = 0; index < 25; index++)
        GeneratedImage(
          id: 'image-$index',
          bytes: imageBytes,
          width: 832,
          height: 1216,
          filePath: (await File(
            '${workspace.path}/image-$index.png',
          ).writeAsBytes(imageBytes)).path,
        ),
      GeneratedImage(
        id: 'unsaved',
        bytes: Uint8List(0),
        width: 832,
        height: 1216,
      ),
    ];
    final container = ProviderContainer(
      overrides: [
        imageGenerationNotifierProvider.overrideWith(
          () => _TestImageGenerationNotifier(history),
        ),
      ],
    );
    addTearDown(container.dispose);
    final tool = GenerationToolbox(
      _makeRef(container),
      workspaceDir: workspace.path,
    ).tools().firstWhere((t) => t.name == 'get_recent_images');

    final properties = tool.parameters['properties'] as Map<String, dynamic>;
    expect(properties['limit'], {
      'type': 'integer',
      'minimum': 1,
      'maximum': GenerationToolbox.maxRecentImageLimit,
      'description': isA<String>(),
    });
    expect(tool.parameters['required'], ['limit']);
    final missingResult = await tool.execute('t-history-missing', const {});
    final requestedResult = await tool.execute('t-history-requested', const {
      'limit': 2,
    });

    expect(missingResult.isError, isTrue);
    expect(
      missingResult.content.whereType<ToolResultTextContent>().single.text,
      contains('required'),
    );
    expect(requestedResult.isError, isFalse);
    expect(requestedResult.details['images'], hasLength(2));
    final images = requestedResult.details['images'] as List;
    expect(images.first['resource_ref']['resourceId'], 'image-0');
    expect(images.first['path'], 'image-0.png');
    expect(images.last['resource_ref']['resourceId'], 'image-1');
    expect(images.last['path'], 'image-1.png');
    expect(
      jsonEncode(requestedResult.details),
      isNot(contains(workspace.path)),
    );

    final readResult = await ExecutionToolbox(
      workspace.path,
    ).tools().single.execute('read-recent', {'path': images.first['path']});
    expect(readResult.isError, isFalse);
    expect(
      readResult.content.whereType<ToolResultImageContent>(),
      hasLength(1),
    );
  });

  test('get_recent_images rejects invalid limits', () async {
    final container = ProviderContainer(overrides: []);
    addTearDown(container.dispose);
    final tool = GenerationToolbox(
      _makeRef(container),
    ).tools().firstWhere((t) => t.name == 'get_recent_images');

    for (final limit in [0, 1.5, GenerationToolbox.maxRecentImageLimit + 1]) {
      final result = await tool.execute('t-history-invalid-$limit', {
        'limit': limit,
      });
      expect(result.isError, isTrue, reason: '$limit');
      expect(
        result.content.whereType<ToolResultTextContent>().single.text,
        contains('limit'),
        reason: '$limit',
      );
    }
  });

  test('get_generation_status reports generation and queue sections', () async {
    final container = ProviderContainer(overrides: memoryQueueStorageOverrides());
    addTearDown(container.dispose);
    final tool = GenerationToolbox(
      _makeRef(container),
    ).tools().firstWhere((t) => t.name == 'get_generation_status');
    final result = await tool.execute('t3', {});
    final text = result.content
        .whereType<ToolResultTextContent>()
        .map((c) => c.text)
        .join();
    expect(text, contains('"generation"'));
    expect(text, contains('"queue"'));
    expect(result.isError, isFalse);
  });

  test('interrogate_image rejects a path outside the workspace', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final tool = GenerationToolbox(
      _makeRef(container),
    ).tools().firstWhere((t) => t.name == 'interrogate_image');
    final result = await tool.execute('t4', {'path': 'Z:/no_such.png'});
    final text = result.content
        .whereType<ToolResultTextContent>()
        .map((c) => c.text)
        .join();
    expect(text, contains('not permitted'));
  });
}

class _TestImageGenerationNotifier extends ImageGenerationNotifier {
  _TestImageGenerationNotifier(this.history);

  final List<GeneratedImage> history;

  @override
  ImageGenerationState build() => ImageGenerationState(history: history);
}
