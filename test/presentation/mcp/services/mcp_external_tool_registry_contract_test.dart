import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:nai_launcher/features/agent/agent/agent_types.dart';
import 'package:nai_launcher/features/agent/agent/permissions/permissions.dart';
import 'package:nai_launcher/features/agent/memory/agent_memory_toolbox.dart';
import 'package:nai_launcher/infrastructure/storage/local_storage_service.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/agent_image_observation_ledger.dart';
import 'package:nai_launcher/features/agent/agent_settings/providers/agent_settings_provider.dart';
import 'package:nai_launcher/desktop/presentation/mcp/services/mcp_external_tool_registry_factory.dart';
import 'package:nai_launcher/features/prompt/data/models/prompt_assistant/prompt_assistant_models.dart';

final _refProvider = Provider<Ref>((ref) => ref);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late ProviderContainer container;
  late McpExternalToolRegistryFactory factory;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('mcp_tool_surface_');
    container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(_MemoryLocalStorage()),
        agentSettingsProvider.overrideWith(
          () => AgentSettingsNotifier(
            supportDirectory: root,
            workspaceDirectory: root,
            environment: const {},
          ),
        ),
      ],
    );
    factory = McpExternalToolRegistryFactory(
      ref: container.read(_refProvider),
      supportDir: root,
      workspaceDir: root.path,
      isHostAlive: () => true,
    );
  });

  tearDown(() async {
    container.dispose();
    if (await root.exists()) await root.delete(recursive: true);
  });

  test('external surface exposes unique strict tool contracts', () {
    final registry = factory.build(
      AgentPermissionMode.askBeforeSensitiveActions,
    );
    final names = registry.tools.map((tool) => tool.name).toList();

    expect(names, isNotEmpty);
    expect(names.toSet(), hasLength(names.length));
    for (final tool in registry.tools) {
      expect(tool.parameters['type'], 'object', reason: tool.name);
      expect(
        tool.parameters['additionalProperties'],
        isFalse,
        reason: tool.name,
      );
      expect(
        () => describeAgentToolPermission(tool.name),
        returnsNormally,
        reason: tool.name,
      );
      expect(
        () => registry.catalog.descriptorFor(tool.name),
        returnsNormally,
        reason: tool.name,
      );
    }
  });

  test('external MCP does not expose retired precise reference tools', () {
    for (final mode in AgentPermissionMode.values) {
      final names = factory.build(mode).tools.map((tool) => tool.name);
      for (final name in [
        'list_precise_reference_library',
        'create_precise_reference_entry',
        'update_precise_reference_entry',
      ]) {
        expect(names, isNot(contains(name)), reason: mode.name);
      }
    }
  });

  test('external MCP has no memory tools even with full access', () {
    for (final mode in AgentPermissionMode.values) {
      final tools = factory.build(mode).dispatchTools.map((tool) => tool.name);
      expect(AgentMemoryToolbox.names.intersection(tools.toSet()), isEmpty);
    }
  });

  test('external tool schemas never declare a default keyword', () {
    for (final mode in AgentPermissionMode.values) {
      for (final tool in factory.build(mode).tools) {
        expect(
          _defaultKeywordPaths(tool.parameters, tool.name),
          isEmpty,
          reason:
              '$mode/${tool.name}: external MCP clients materialize schema '
              'default into arguments while validate_tool_arguments never '
              'does, so an omitted field arrives populated',
        );
      }
    }
  });

  test('default keyword sweep separates keywords from property names', () {
    expect(
      _defaultKeywordPaths({
        'type': 'object',
        'properties': {
          'mode': {'type': 'string', 'default': 'ai_choice'},
          'nested': {
            'type': 'array',
            'items': {
              'type': 'object',
              'properties': {
                'deep': {'type': 'integer', 'default': 1},
              },
            },
          },
        },
      }, 'probe'),
      [
        'probe/properties/mode',
        'probe/properties/nested/items/properties/deep',
      ],
    );
    expect(
      _defaultKeywordPaths({
        'type': 'object',
        'properties': {
          'default': {'type': 'string'},
        },
        'required': ['default'],
      }, 'probe'),
      isEmpty,
    );
  });

  test('chat-only tools never reach external clients', () {
    for (final mode in AgentPermissionMode.values) {
      final names = factory.build(mode).tools.map((tool) => tool.name).toSet();
      for (final excluded in McpExternalToolSurface.excludedToolNames) {
        expect(names, isNot(contains(excluded)), reason: '$mode/$excluded');
      }
    }
  });

  test('autopilot exposes exactly the full access tool surface', () {
    List<String> names(AgentPermissionMode mode) =>
        factory.build(mode).tools.map((tool) => tool.name).toList();

    expect(
      names(AgentPermissionMode.autopilot),
      names(AgentPermissionMode.fullAccess),
    );
  });

  test('repeated builds keep tool order stable', () {
    final first = factory
        .build(AgentPermissionMode.askBeforeSensitiveActions)
        .tools
        .map((tool) => tool.name)
        .toList();
    final second = factory
        .build(AgentPermissionMode.askBeforeSensitiveActions)
        .tools
        .map((tool) => tool.name)
        .toList();

    expect(second, first);
  });

  test('external image tools use full-resolution path-free contracts', () {
    final tools = factory.build(AgentPermissionMode.fullAccess).tools;
    expect(tools.map((tool) => tool.name), contains('display_images'));
    for (final name in ['display_images', 'inspect_images']) {
      final tool = tools.singleWhere((tool) => tool.name == name);
      expect(tool.description, contains('full-resolution MCP ImageContent'));
      expect(tool.description, contains('top-level display_markdown'));
      expect(tool.description, contains('final answer'));
      expect(tool.description, contains('ImageContent alone is not'));
      expect(tool.description, isNot(contains('workspace-relative')));
      expect(tool.description, isNot(contains('NOT shown to the user')));
    }
    for (final name in ['display_images']) {
      expect(
        tools.singleWhere((tool) => tool.name == name).description,
        contains('its own turn'),
      );
    }
    expect(
      tools.singleWhere((tool) => tool.name == 'inspect_images').description,
      isNot(contains('its own turn')),
    );
    final recent = tools.singleWhere(
      (tool) => tool.name == 'get_recent_images',
    );
    expect(recent.description, contains('not image bytes or local paths'));
    final display = tools.singleWhere((tool) => tool.name == 'display_images');
    expect(
      display.parameters['properties']['include_display_file']['type'],
      'boolean',
    );
    expect(display.description, contains('display_markdown'));
    expect(
      display.parameters['properties']['include_display_url']['type'],
      'boolean',
    );
    expect(display.description, contains('Cherry Studio'));
    expect(display.description, contains('HTTP reference'));
    for (final name in ['display_images', 'inspect_images']) {
      expect(
        tools.singleWhere((tool) => tool.name == name).description.length,
        lessThan(1200),
      );
    }
  });

  test('existing queue controls require the preparation and confirmation', () {
    final tools = factory.build(AgentPermissionMode.fullAccess).tools;
    final names = tools.map((tool) => tool.name);
    expect(names, contains('prepare_generation_queue_execution'));
    expect(names, isNot(contains('enqueue_current_canvas')));
    for (final name in ['start_generation_queue', 'resume_generation_queue']) {
      final tool = tools.singleWhere((tool) => tool.name == name);
      expect(tool.parameters['required'], [
        'queue_preparation_id',
        'confirmed',
      ]);
      expect(tool.parameters['properties']['confirmed']['const'], true);
    }
  });

  test('safe mode exposes read operations only', () {
    final registry = factory.build(AgentPermissionMode.safe);

    expect(registry.tools, isNotEmpty);
    for (final tool in registry.tools) {
      expect(
        registry.catalog.descriptorFor(tool.name).operation,
        AgentPermissionOperation.read,
        reason: tool.name,
      );
    }
  });

  test('one client never inherits another observation', () async {
    final ledger = AgentImageObservationLedger();
    final source = File('${root.path}/source.png');
    await source.writeAsBytes(_png(512, 512));
    ledger.recordToolResult('session-a', _observedImage(source.path));

    bool observed(String owner) =>
        ledger.hasObserved(owner, paths: [source.path], sourceLongSide: 512);
    expect(observed('session-b'), isFalse);
    expect(observed('session-a'), isTrue);

    ledger.retainSessions(const ['session-b']);
    expect(observed('session-a'), isFalse);
  });

  test('full access exposes write operations', () {
    final registry = factory.build(AgentPermissionMode.fullAccess);
    final operations = registry.tools
        .map((tool) => registry.catalog.descriptorFor(tool.name).operation)
        .toSet();

    expect(operations, contains(AgentPermissionOperation.read));
    expect(
      operations.any((operation) => operation != AgentPermissionOperation.read),
      isTrue,
    );
  });
}

Uint8List _png(int width, int height) =>
    Uint8List.fromList(img.encodePng(img.Image(width: width, height: height)));

AgentToolResult _observedImage(String path) => AgentToolResult(
  content: [
    ToolResultImageContent(
      ImageContent(
        source: ImageSource.base64(
          mimeType: 'image/png',
          base64Data: base64Encode(_png(512, 512)),
        ),
      ),
    ),
  ],
  details: <String, dynamic>{
    'files': [path],
  },
);

// Keys under properties/$defs are parameter names, not keywords, so a parameter
// literally named default must not be reported.
List<String> _defaultKeywordPaths(Object? node, String path) {
  const nameKeyedGroups = {'properties', r'$defs', 'definitions'};
  final hits = <String>[];
  if (node is Map) {
    if (node.containsKey('default')) hits.add(path);
    for (final entry in node.entries) {
      final key = entry.key.toString();
      final childPath = '$path/$key';
      final value = entry.value;
      if (nameKeyedGroups.contains(key) && value is Map) {
        for (final named in value.entries) {
          hits.addAll(
            _defaultKeywordPaths(named.value, '$childPath/${named.key}'),
          );
        }
        continue;
      }
      hits.addAll(_defaultKeywordPaths(value, childPath));
    }
  } else if (node is List) {
    for (var index = 0; index < node.length; index++) {
      hits.addAll(_defaultKeywordPaths(node[index], '$path/$index'));
    }
  }
  return hits;
}

class _MemoryLocalStorage extends LocalStorageService {
  final Map<String, Object?> _values = {};

  @override
  T? getSetting<T>(String key, {T? defaultValue}) {
    final value = _values[key];
    return value == null ? defaultValue : value as T;
  }

  @override
  Future<void> setSetting<T>(String key, T value) async {
    _values[key] = value;
  }
}
