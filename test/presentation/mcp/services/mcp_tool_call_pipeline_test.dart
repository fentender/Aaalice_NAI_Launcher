import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dart_mcp/server.dart' show CallToolResult, TextContent;
import 'package:dart_mcp/server.dart' as mcp;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:nai_launcher/features/agent/agent/agent_types.dart';
import 'package:nai_launcher/features/agent/agent/permissions/permissions.dart';
import 'package:nai_launcher/features/agent/agent/audit/audit_sink.dart';
import 'package:nai_launcher/features/agent/agent/resources/agent_chat_resource_reference.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/agent_image_observation_ledger.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/agent_resource_resolver.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/defined_agent_tool.dart';
import 'package:nai_launcher/desktop/presentation/mcp/services/mcp_approval_coordinator.dart';
import 'package:nai_launcher/desktop/presentation/mcp/services/mcp_external_tool_registry_factory.dart';
import 'package:nai_launcher/desktop/presentation/mcp/services/mcp_tool_call_pipeline.dart';
import 'package:nai_launcher/desktop/presentation/mcp/services/mcp_image_response_service.dart';
import 'package:nai_launcher/desktop/presentation/mcp/services/mcp_tool_session_scope.dart';
import 'package:nai_launcher/desktop/core/mcp/mcp_tool_executor.dart';
import 'package:nai_launcher/desktop/core/mcp/mcp_image_http_endpoint.dart';
import 'package:nai_launcher/features/prompt/data/models/prompt_assistant/prompt_assistant_models.dart';

import '../mcp_test_tools.dart';

void main() {
  late _Harness harness;

  setUp(() => harness = _Harness());
  tearDown(() => harness.dispose());

  test('unknown tool fails without touching the permission gate', () async {
    final result = await harness.call('u1', 'no_such_tool');

    expect(result.isError, isTrue);
    expect(harness.auditIds, contains('u1.lookup'));
    expect(harness.executed, isEmpty);
    expect(harness.coordinator.current, isNull);
  });

  test('invalid arguments fail before the permission gate', () async {
    final result = await harness.call(
      'x1',
      'set_positive_prompt',
      arguments: const {'unknown': 'field'},
    );

    expect(result.isError, isTrue);
    expect(harness.auditIds, contains('x1.validation'));
    expect(harness.executed, isEmpty);
    expect(harness.coordinator.current, isNull);
  });

  test(
    'model switch preserves its preparation rejection and audits it separately',
    () async {
      final pipeline = _Harness(
        toolOverrides: [
          DefinedAgentTool(
            name: 'switch_generation_model',
            label: 'Switch model',
            description: 'Switch the selected model.',
            parameters: const {'type': 'object'},
            plan: (_, _, _) => AgentToolPlan.rejected(
              'model_locked',
              'The current model is locked.',
              details: {
                'locked': ['model'],
              },
            ),
            executeFn: (_, _) async =>
                throw StateError('Rejected switch executed'),
          ),
        ],
      );
      addTearDown(pipeline.dispose);
      final result = await pipeline.call('locked', 'switch_generation_model');
      expect(result.isError, isTrue);
      expect(result.structuredContent, containsPair('code', 'model_locked'));
      expect(jsonDecode(_textOf(result)!), containsPair('locked', ['model']));
      expect(pipeline.coordinator.current, isNull);
      expect(pipeline.auditIds, ['locked.preparation']);
    },
  );

  test('读取不阻塞待审批的写入，批准后只执行一次并留下审计记录', () async {
    final write = harness.call('w1', 'set_positive_prompt');
    await harness.waitForApproval('w1');
    expect(harness.executed, isEmpty);

    final read = await harness.call('r1', 'get_generation_settings');

    expect(read.isError, isNot(isTrue));
    expect(harness.executed, ['get_generation_settings']);
    expect(harness.coordinator.current?.toolCallId, 'w1');
    expect(harness.auditIds, containsAll(['r1.decision', 'r1.result']));

    expect(harness.coordinator.current?.clientLabel, 'codex 1.0.0');
    harness.coordinator.resolve('w1', true);
    final result = await write;
    expect(harness.executed, [
      'get_generation_settings',
      'set_positive_prompt',
    ]);
    expect(harness.coordinator.current, isNull);
    expect(result.isError, isNot(isTrue));
    expect(_textOf(result), 'ok:set_positive_prompt');
    expect(
      harness.auditIds,
      containsAll(['w1.decision', 'w1.approval', 'w1.result']),
    );
  });

  test('declined write never executes', () async {
    final pending = harness.call('w1', 'set_positive_prompt');
    await harness.waitForApproval('w1');

    harness.coordinator.resolve('w1', false);

    final result = await pending;
    expect(result.isError, isTrue);
    expect(harness.executed, isEmpty);
  });

  test('expired approval declines instead of hanging', () async {
    final expiring = _Harness(timeout: const Duration(milliseconds: 40));
    addTearDown(expiring.dispose);

    final result = await expiring.call('w1', 'set_positive_prompt');

    expect(result.isError, isTrue);
    expect(expiring.executed, isEmpty);
    expect(expiring.coordinator.current, isNull);
  });

  test('client abort resolves the pending approval as declined', () async {
    final controller = AbortController();
    final pending = harness.call(
      'w1',
      'set_positive_prompt',
      signal: controller.signal,
    );
    await harness.waitForApproval('w1');

    controller.abort();

    final result = await pending;
    expect(result.isError, isTrue);
    expect(harness.executed, isEmpty);
    expect(harness.coordinator.current, isNull);
  });

  test('a write cancelled while queued never asks for approval', () async {
    final controller = AbortController();
    final first = harness.call('w1', 'set_positive_prompt');
    await harness.waitForApproval('w1');
    final second = harness.call(
      'w2',
      'delete_fixed_tag',
      signal: controller.signal,
    );
    expect(harness.coordinator.current?.toolCallId, 'w1');

    controller.abort();
    harness.coordinator.resolve('w1', true);
    expect((await first).isError, isNot(isTrue));

    final result = await second;
    expect(result.isError, isTrue);
    expect(_textOf(result), 'Operation aborted');
    expect(harness.executed, ['set_positive_prompt']);
    expect(harness.coordinator.current, isNull);
    expect(harness.auditIds, contains('w2.result'));
    expect(harness.auditIds, isNot(contains('w2.decision')));
  });

  test('a second write queues instead of cancelling the first', () async {
    final first = harness.call('w1', 'set_positive_prompt');
    await harness.waitForApproval('w1');
    final second = harness.call('w2', 'delete_fixed_tag');
    expect(harness.coordinator.current?.toolCallId, 'w1');
    expect(harness.executed, isEmpty);

    harness.coordinator.resolve('w1', true);
    expect((await first).isError, isNot(isTrue));
    await harness.waitForApproval('w2');
    expect(harness.executed, ['set_positive_prompt']);
    harness.coordinator.resolve('w2', true);
    expect((await second).isError, isNot(isTrue));
    expect(harness.executed, ['set_positive_prompt', 'delete_fixed_tag']);
  });

  test('full access confirms only saved-data deletes and charges', () async {
    final full = _Harness(mode: AgentPermissionMode.fullAccess);
    addTearDown(full.dispose);

    final plain = await full.call('w1', 'set_positive_prompt');
    expect(plain.isError, isNot(isTrue));
    expect(full.coordinator.current, isNull);

    final pageState = await full.call('w2', 'clear_generation_source_image');
    expect(pageState.isError, isNot(isTrue));
    expect(full.coordinator.current, isNull);
    expect(full.executed, [
      'set_positive_prompt',
      'clear_generation_source_image',
    ]);

    final deletion = full.call('w3', 'delete_fixed_tag');
    await full.waitForApproval('w3');
    expect(full.executed, [
      'set_positive_prompt',
      'clear_generation_source_image',
    ]);
    full.coordinator.resolve('w3', true);
    expect((await deletion).isError, isNot(isTrue));
    expect(full.executed.last, 'delete_fixed_tag');

    final charged = full.call(
      'w4',
      'upscale_image',
      arguments: const {'save_path': 'upscale-1.png'},
    );
    await full.waitForApproval('w4');
    expect(full.coordinator.current?.request.estimatedAnlas, 24);
    full.coordinator.resolve('w4', false);
    expect((await charged).isError, isTrue);
    expect(full.executed, [
      'set_positive_prompt',
      'clear_generation_source_image',
      'delete_fixed_tag',
    ]);
  });

  test(
    'autopilot charges below the threshold, still guards the rest',
    () async {
      final autopilot = _Harness(
        mode: AgentPermissionMode.autopilot,
        chargeConfirmThreshold: 25,
      );
      addTearDown(autopilot.dispose);

      final charged = autopilot.call(
        'a1',
        'upscale_image',
        arguments: const {'save_path': 'upscale-1.png'},
      );
      expect((await charged).isError, isNot(isTrue));
      expect(autopilot.coordinator.current, isNull);
      expect(autopilot.executed, ['upscale_image']);

      autopilot.chargeConfirmThreshold = 24;
      final costly = autopilot.call(
        'a2',
        'upscale_image',
        arguments: const {'save_path': 'upscale-2.png'},
      );
      await autopilot.waitForApproval('a2');
      expect(autopilot.coordinator.current?.request.estimatedAnlas, 24);
      autopilot.coordinator.resolve('a2', false);
      expect((await costly).isError, isTrue);

      final deletion = autopilot.call('a3', 'delete_fixed_tag');
      await autopilot.waitForApproval('a3');
      autopilot.coordinator.resolve('a3', false);
      expect((await deletion).isError, isTrue);
      expect(autopilot.executed, ['upscale_image']);
    },
  );

  test('tools reflect the currently built registry', () {
    expect(
      harness.executor.tools.map((tool) => tool.name),
      containsAll(['get_generation_settings', 'set_positive_prompt']),
    );
  });

  test('history lookup and display return a sanitized visible image', () async {
    var displays = 0;
    var reads = 0;
    var writes = 0;
    final bytes = Uint8List.fromList(
      img.encodePng(img.Image(width: 64, height: 64)),
    );
    final reference = {
      'version': 1,
      'kind': 'generatedImage',
      'source': 'generation_history',
      'resourceId': 'new-image',
    };
    final tools = McpExternalToolSurface.filter(
      fakeToolRegistry([
        FakeAgentTool(
          name: 'get_recent_images',
          runner: (args, signal) async => agentToolJsonResult({
            'ok': true,
            'images': [
              {'resource_ref': reference},
            ],
          }),
        ),
        FakeAgentTool(
          name: 'display_images',
          parameters: const {
            'type': 'object',
            'properties': {
              'resource_refs': {'type': 'array'},
            },
            'required': ['resource_refs'],
            'additionalProperties': false,
          },
          runner: (args, signal) async {
            expect(args, {
              'resource_refs': [reference],
            });
            displays++;
            return agentToolJsonResult({
              'ok': true,
              'images': [
                {'resource_ref': reference},
              ],
            });
          },
        ),
      ], mode: AgentPermissionMode.fullAccess),
    ).tools;
    final pipeline = _Harness(
      mode: AgentPermissionMode.fullAccess,
      toolOverrides: tools,
      imageResponses: McpImageResponseService(
        resolve: (ref) async {
          reads++;
          return ResolvedAgentResource(
            reference: ref,
            label: 'new image',
            bytes: bytes,
          );
        },
        shouldStripMetadata: () => true,
        writeDisplayFile: (image) async {
          writes++;
          return File(p.join(Directory.systemTemp.path, 'new-display.png'));
        },
        publishDisplayImage:
            (bytes, {required mimeType, required metadataStripped}) =>
                McpImageDisplayLink(
                  Uri.parse('http://127.0.0.1:20624/mcp/images/new.png'),
                  DateTime.utc(2026, 9, 16),
                ),
      ),
    );
    addTearDown(pipeline.dispose);
    final recent = await pipeline.call('recent', 'get_recent_images');
    expect(displays, 0);
    final images = recent.structuredContent!['images'] as List;
    final result = await pipeline.call(
      'display',
      'display_images',
      arguments: {
        'resource_refs': [(images.single as Map)['resource_ref']],
      },
    );
    expect(result.isError, isFalse);
    expect(displays, 1);
    expect(reads, 1);
    expect(writes, 1);
    expect(result.content.where((c) => c.isImage), hasLength(1));
    final descriptor =
        (result.structuredContent!['images'] as List).single as Map;
    expect(descriptor['display_markdown'], descriptor['display_file_markdown']);
    expect(descriptor['display_markdown'], contains('new-display.png'));
    expect(
      result.structuredContent!['display_markdown'],
      descriptor['display_markdown'],
    );
    expect(
      (result.content.lastWhere((c) => c.isText) as TextContent).text,
      descriptor['display_markdown'],
    );
    expect(descriptor['display_url_markdown'], contains('/mcp/images/new.png'));
    expect(
      result.structuredContent!['display_instructions'].toString().length,
      lessThan(600),
    );
    expect(
      pipeline.auditIds.where((id) => id.endsWith('.result')),
      hasLength(2),
    );
  });

  test(
    'tools/call sends sanitized full-resolution ImageContent on the wire',
    () async {
      final source = img.Image(width: 320, height: 448, numChannels: 4)
        ..textData = {'Comment': 'private prompt'};
      source.clear(img.ColorRgba8(20, 40, 60, 255));
      final bytes = Uint8List.fromList(img.encodePng(source));
      final raw = agentToolJsonResult({
        'ok': true,
        'files': ['C:/private/original.png'],
        'images': [
          {
            'path': 'private-12345.png',
            'resource_ref': {
              'version': 1,
              'kind': 'generatedImage',
              'source': 'generation_history',
              'resourceId': 'test-1',
            },
          },
        ],
      });
      Uint8List? displayBytes;
      final displayPath = p.join(
        Directory.systemTemp.path,
        'display-cache',
        'image.png',
      );
      final markdownPath = p.absolute(displayPath).replaceAll('\\', '/');
      final displayUrl = Uri.parse(
        'http://127.0.0.1:20624/mcp/images/test.png',
      );
      var publishes = 0;
      final pipeline = _Harness(
        sourceResult: raw,
        imageResponses: McpImageResponseService(
          resolve: (AgentChatResourceReference ref) async =>
              ResolvedAgentResource(
                reference: ref,
                label: 'private',
                bytes: bytes,
              ),
          shouldStripMetadata: () => true,
          publishDisplayImage:
              (bytes, {required mimeType, required metadataStripped}) {
                publishes++;
                expect(metadataStripped, isTrue);
                return McpImageDisplayLink(
                  displayUrl,
                  DateTime.utc(2026, 9, 14),
                );
              },
          writeDisplayFile: (image) async {
            displayBytes = image.bytes;
            return File(displayPath);
          },
        ),
      );
      addTearDown(pipeline.dispose);
      final result = await pipeline.call(
        'image-1',
        'display_images',
        arguments: {'include_display_file': true},
      );
      expect(result.isError, isFalse);
      final content =
          result.content.singleWhere((c) => c.isImage) as mcp.ImageContent;
      final decoded = img.decodePng(base64Decode(content.data))!;
      expect([decoded.width, decoded.height], [320, 448]);
      expect(decoded.textData ?? {}, isEmpty);
      expect(result.structuredContent?['metadata_stripped'], isTrue);
      expect(_textOf(result), isNot(contains('private')));
      expect(result.structuredContent?.containsKey('files'), isFalse);
      expect(displayBytes, orderedEquals(base64Decode(content.data)));
      expect(
        result.structuredContent?['display_status'],
        'requires_client_rendering',
      );
      expect(result.structuredContent?.containsKey('displayed_count'), isFalse);
      final descriptor =
          (result.structuredContent!['images'] as List).single as Map;
      expect(
        descriptor['display_markdown'],
        '![Generated image](<$markdownPath>)',
      );
      expect(pipeline.coordinator.current, isNull);
      expect(pipeline.auditIds, contains('image-1.result'));
      expect(descriptor['display_url'], displayUrl.toString());
      final cherry = await pipeline.call(
        'image-2',
        'display_images',
        arguments: {'include_display_file': true},
        clientLabel: 'CherryStudio 2.0.14',
      );
      final cherryImage =
          (cherry.structuredContent!['images'] as List).single as Map;
      expect(
        cherryImage['display_markdown'],
        '![Generated image]($displayUrl)',
      );
      expect(
        cherryImage['display_file_markdown'],
        '![Generated image](<$markdownPath>)',
      );
      final desktop = await pipeline.call(
        'image-4',
        'display_images',
        clientLabel: 'claude-ai 0.1.0',
      );
      final desktopImage =
          (desktop.structuredContent!['images'] as List).single as Map;
      expect(
        desktopImage['display_markdown'],
        '![Generated image]($displayUrl)',
      );
      expect(
        desktopImage['display_link_markdown'],
        '[Generated image 320x448](<$displayUrl>)',
      );
      expect(
        desktop.structuredContent?['display_instructions'],
        contains('one-click reveal'),
      );
      expect(
        desktop.structuredContent?['display_instructions'],
        contains('clickable link'),
      );

      final cli = await pipeline.call(
        'image-5',
        'display_images',
        clientLabel: 'claude-code 2.0.0',
      );
      final cliImage = (cli.structuredContent!['images'] as List).single as Map;
      expect(
        cliImage['display_markdown'],
        '[Generated image 320x448](<$displayUrl>)',
      );
      expect(cliImage['display_markdown'], cliImage['display_link_markdown']);
      expect(cliImage['display_path'], markdownPath);
      expect(
        cli.structuredContent?['display_instructions'],
        contains('clickable link'),
      );

      final disabled = await pipeline.call(
        'image-3',
        'display_images',
        arguments: {'include_display_url': false},
      );
      expect(
        ((disabled.structuredContent!['images'] as List).single as Map)
            .containsKey('display_url'),
        isFalse,
      );

      final cliDisabled = await pipeline.call(
        'image-6',
        'display_images',
        arguments: {'include_display_url': false},
        clientLabel: 'claude-code 2.0.0',
      );
      final cliDisabledImage =
          (cliDisabled.structuredContent!['images'] as List).single as Map;
      expect(cliDisabledImage.containsKey('display_url'), isFalse);
      expect(cliDisabledImage['display_path'], markdownPath);
      expect(
        cliDisabledImage['display_markdown'],
        '[Generated image 320x448](<$markdownPath>)',
      );
      expect(publishes, 4);
    },
  );

  test(
    'the observation hook sees the prepared result, not the raw one',
    () async {
      final observed = <AgentToolResult>[];
      final pipeline = _Harness(
        sourceResult: agentToolJsonResult({'ok': true, 'stage': 'raw'}),
        imageResponses: _PreparedStageImageResponses(),
        observeResult: (_, result) => observed.add(result),
      );
      addTearDown(pipeline.dispose);

      final result = await pipeline.call('observe-1', 'display_images');

      expect(result.isError, isFalse);
      expect(observed, hasLength(1));
      expect(observed.single.details['stage'], 'prepared');
    },
  );

  test('an image is only observable by the session that asked', () async {
    const path = r'C:\work\session-scoped.png';
    final ledger = AgentImageObservationLedger();
    final pipeline = _Harness(
      sourceResult: AgentToolResult(
        content: [_pngContent(512, 512)],
        details: <String, dynamic>{
          'files': [path],
        },
      ),
      observeResult: ledger.recordToolResult,
    );
    addTearDown(pipeline.dispose);

    final result = await pipeline.call(
      'r1',
      'get_generation_settings',
      sessionId: 'session-a',
    );

    expect(result.isError, isFalse);
    expect(
      ledger.hasObserved('session-a', paths: [path], sourceLongSide: 512),
      isTrue,
    );
    expect(
      ledger.hasObserved('session-b', paths: [path], sourceLongSide: 512),
      isFalse,
      reason: 'a second client must view the image itself before trusting it',
    );
  });

  test('concurrent read calls each keep their own session in scope', () async {
    final entered = <String?>[];
    final resumed = <String?>[];
    final bothEntered = Completer<void>();
    final barrier = Completer<void>();
    final pipeline = _Harness(
      toolOverrides: [
        FakeAgentTool(
          name: 'get_generation_settings',
          runner: (args, signal) async {
            entered.add(McpToolSessionScope.currentSessionId);
            if (entered.length == 2) bothEntered.complete();
            await barrier.future;
            resumed.add(McpToolSessionScope.currentSessionId);
            return AgentToolResult(
              content: [const ToolResultTextContent('ok')],
              details: null,
            );
          },
        ),
      ],
    );
    addTearDown(pipeline.dispose);

    final first = pipeline.call(
      'r1',
      'get_generation_settings',
      sessionId: 'session-a',
    );
    final second = pipeline.call(
      'r2',
      'get_generation_settings',
      sessionId: 'session-b',
    );
    try {
      await bothEntered.future.timeout(const Duration(seconds: 5));
      expect(entered, unorderedEquals(['session-a', 'session-b']));
    } finally {
      barrier.complete();
    }
    await Future.wait([first, second]);

    expect(resumed, unorderedEquals(['session-a', 'session-b']));
  });
}

ToolResultImageContent _pngContent(int width, int height) =>
    ToolResultImageContent(
      ImageContent(
        source: ImageSource.base64(
          mimeType: 'image/png',
          base64Data: base64Encode(
            img.encodePng(img.Image(width: width, height: height)),
          ),
        ),
      ),
    );

/// Marks every prepared result so the hook cannot be satisfied by the raw one.
class _PreparedStageImageResponses extends McpImageResponseService {
  _PreparedStageImageResponses()
    : super(resolve: (_) async => null, shouldStripMetadata: () => false);

  @override
  Future<AgentToolResult> prepare(
    String toolName,
    AgentToolResult result, {
    AbortSignal? signal,
    bool? includeDisplayFile,
    bool? includeDisplayUrl,
    McpImageDisplayStyle style = McpImageDisplayStyle.inlineUrl,
  }) async => agentToolJsonResult({'ok': true, 'stage': 'prepared'});
}

String? _textOf(CallToolResult result) {
  final content = result.content;
  if (content.isEmpty || !content.first.isText) return null;
  return (content.first as TextContent).text;
}

class _Harness {
  _Harness({
    Duration timeout = const Duration(minutes: 5),
    AgentPermissionMode mode = AgentPermissionMode.askBeforeSensitiveActions,
    McpImageResponseService? imageResponses,
    this.sourceResult,
    List<AgentTool>? toolOverrides,
    int estimatedAnlas = 24,
    this.chargeConfirmThreshold,
    void Function(String sessionId, AgentToolResult result)? observeResult,
  }) {
    tools =
        toolOverrides ??
        [
          FakeAgentTool(
            name: 'get_generation_settings',
            runner: _runner('get_generation_settings'),
          ),
          FakeAgentTool(
            name: 'display_images',
            parameters: const {
              'type': 'object',
              'properties': {
                'include_display_file': {'type': 'boolean'},
                'include_display_url': {'type': 'boolean'},
              },
            },
            runner: _runner('display_images'),
          ),
          FakeAgentTool(
            name: 'set_positive_prompt',
            runner: _runner('set_positive_prompt'),
          ),
          FakeAgentTool(
            name: 'delete_fixed_tag',
            runner: _runner('delete_fixed_tag'),
          ),
          FakeAgentTool(
            name: 'clear_generation_source_image',
            runner: _runner('clear_generation_source_image'),
          ),
          FakeAgentTool(
            name: 'upscale_image',
            parameters: const {
              'type': 'object',
              'properties': {
                'save_path': {'type': 'string'},
              },
              'additionalProperties': false,
            },
            runner: _runner('upscale_image'),
          ),
        ];
    coordinator = McpApprovalCoordinator(
      auditSink: audit,
      estimateAnlas: (_, args) async =>
          args['save_path'] is String ? estimatedAnlas : null,
      describeFileTargets: (_, _) => const [],
      chargeConfirmThreshold: () => chargeConfirmThreshold,
      isMounted: () => true,
      timeout: timeout,
    );
    final registry = fakeToolRegistry(
      tools,
      mode: mode,
      descriptors: const {
        'upscale_image': AgentToolPermissionDescriptor(
          toolName: 'upscale_image',
          domain: AgentPermissionDomain.generation,
          operation: AgentPermissionOperation.update,
          mayConsumeAnlas: true,
        ),
      },
    );
    coordinator.configure(registry);
    executor = LauncherMcpToolExecutor(
      registry: () => registry,
      approvals: coordinator,
      auditSink: audit,
      imageResponses:
          imageResponses ??
          McpImageResponseService(
            resolve: (_) async => null,
            shouldStripMetadata: () => false,
          ),
      observeResult: observeResult,
    );
  }

  final MemoryAgentAuditSink audit = MemoryAgentAuditSink();
  final AgentToolResult? sourceResult;
  int? chargeConfirmThreshold;
  final List<String> executed = [];
  late final List<AgentTool> tools;
  late final McpApprovalCoordinator coordinator;
  late final LauncherMcpToolExecutor executor;

  Iterable<String> get auditIds => audit.events.map((event) => event.id);

  FakeToolRunner _runner(String name) => (args, signal) async {
    executed.add(name);
    return sourceResult ??
        AgentToolResult(
          content: [ToolResultTextContent('ok:$name')],
          details: null,
        );
  };

  Future<CallToolResult> call(
    String callId,
    String toolName, {
    Map<String, dynamic> arguments = const {},
    AbortSignal? signal,
    String clientLabel = 'codex 1.0.0',
    String sessionId = 'session-1',
  }) {
    return executor.call(
      McpToolCallRequest(
        sessionId: sessionId,
        callId: callId,
        toolName: toolName,
        arguments: arguments,
        signal: signal ?? AbortController().signal,
        clientLabel: clientLabel,
      ),
    );
  }

  Future<void> waitForApproval(String callId) async {
    final pending =
        coordinator.current ??
        await coordinator.changes
            .firstWhere((request) => request != null)
            .timeout(const Duration(seconds: 5));
    expect(pending?.toolCallId, callId);
    expect(coordinator.current?.toolCallId, callId);
  }

  void dispose() => coordinator.dispose();
}
