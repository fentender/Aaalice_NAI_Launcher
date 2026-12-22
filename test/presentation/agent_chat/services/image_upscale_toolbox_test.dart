import 'dart:convert';
import 'package:nai_launcher/core/storage/secure_storage_service.dart';
import 'package:nai_launcher/features/generation/providers/generation/local_generation_controller.dart';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:nai_launcher/features/agent/agent/agent_types.dart';
import 'package:nai_launcher/features/agent/agent/permissions/permissions.dart';
import 'package:nai_launcher/features/agent/agent/resources/agent_chat_resource_reference.dart';
import 'package:nai_launcher/features/agent/agent/resources/agent_chat_resource_reference_codec.dart';
import 'package:nai_launcher/features/generation/services/anlas_calculator.dart';
import 'package:nai_launcher/features/generation/data/datasources/remote/local_image_api.dart';
import 'package:nai_launcher/features/generation/data/models/image/image_params.dart';
import 'package:nai_launcher/features/settings/data/models/user/user_subscription.dart';
import 'package:nai_launcher/features/gallery/data/services/metadata/unified_metadata_parser.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/agent_image_source_loader.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/agent_resource_resolver.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/generated_image_export_writer.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/generation_image_read_contract.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/generation_image_resource.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/generation_save_path_exporter.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/generation_save_path_validator.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/generation_workspace_path_resolver.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/image_upscale_toolbox.dart';
import 'package:nai_launcher/features/generation/providers/generation/image_upscale_coordinator.dart';
import 'package:nai_launcher/features/generation/providers/generation/novel_ai_upscale_task_provider.dart';
import 'package:nai_launcher/features/generation/providers/image_generation_provider.dart';
import 'package:nai_launcher/features/settings/providers/subscription_provider.dart';

import '../../../helpers/stale_opus_subscription.dart';

final _refProvider = Provider<Ref>((ref) => ref);

Map<String, dynamic> _json(AgentToolResult result) =>
    jsonDecode(result.content.whereType<ToolResultTextContent>().first.text)
        as Map<String, dynamic>;

Uint8List _png(int width, int height) =>
    Uint8List.fromList(img.encodePng(img.Image(width: width, height: height)));

final _sourceRef = AgentChatResourceReferenceCodec.encodeJsonMap(
  generationImageResourceReference('source'),
);

const _sourceComment = '{"prompt":"1girl, smile","seed":42}';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('upscale_image is a charged tool in the generation domain', () {
    final descriptor = describeAgentToolPermission('upscale_image');

    expect(descriptor.domain, AgentPermissionDomain.generation);
    expect(descriptor.operation, AgentPermissionOperation.update);
    expect(descriptor.mayConsumeAnlas, isTrue);
    expect(descriptor.deletesStoredData, isFalse);
  });

  test('NovelAI is estimated by source area and ComfyUI is free', () async {
    final payg = await _Harness.create(source: _png(832, 1216));
    final opusSmall = await _Harness.create(
      source: _png(640, 640),
      subscriptionTier: 3,
    );
    final oversized = await _Harness.create(source: _png(2048, 2048));
    addTearDown(payg.dispose);
    addTearDown(opusSmall.dispose);
    addTearDown(oversized.dispose);

    expect(await payg.estimate({'resource_ref': _sourceRef}), 1);
    expect(await opusSmall.estimate({'resource_ref': _sourceRef}), 0);
    expect(
      await oversized.estimate({'resource_ref': _sourceRef}),
      AnlasCalculator.invalidCost,
    );
    expect(
      await payg.estimate({'resource_ref': _sourceRef, 'backend': 'comfyui'}),
      0,
    );
    // 参数本身不成立的调用不会发出请求。
    expect(
      await payg.estimate({'resource_ref': _sourceRef, 'backend': 'other'}),
      0,
    );
  });

  for (final (outcome, free) in [
    (StaleOpusRefreshOutcome.stillFresh, true),
    (StaleOpusRefreshOutcome.failed, false),
  ]) {
    test(
      'the NovelAI quote refreshes stale data first (${outcome.name})',
      () async {
        final subscription = StaleOpusSubscription(outcome);
        final harness = await _Harness.create(
          source: _png(640, 640),
          subscription: () => subscription,
        );
        addTearDown(harness.dispose);

        final estimate = await harness.estimate({'resource_ref': _sourceRef});

        expect(subscription.billingChecks, 1);
        expect(estimate, free ? 0 : greaterThan(0));
      },
    );
  }

  test('a paid NovelAI upscale runs only at the approved price', () async {
    final harness = await _Harness.create(source: _png(832, 1216));
    addTearDown(harness.dispose);
    final args = {'resource_ref': _sourceRef, 'backend': 'novelai'};

    final unapproved = await harness.upscale(args);
    expect(_json(unapproved)['code'], 'upscale_cost_changed');
    expect(harness.coordinator.requests, isEmpty);

    await harness.estimate(args);
    final result = await harness.upscale(args);

    expect(result.isError, isFalse, reason: '${_json(result)}');
    final payload = _json(result);
    expect(payload['backend'], 'novelai');
    expect(payload['upscaler'], 'novelai');
    expect(payload['source_size'], '832x1216');
    final image = (payload['images'] as List).single as Map;
    expect(image['resource_ref'], isA<Map>());
    expect(image['size'], '1664x2432');
    expect(harness.coordinator.requests, hasLength(1));
    final registered = harness.registrar.registrations.single;
    expect(registered.embedNaiMetadata, isFalse);
    expect(registered.saveToLocal, isTrue);
    expect(registered.replaceCurrentDisplay, isTrue);
    expect(
      UnifiedMetadataParser.extractPngTextData(registered.bytes)['Comment'],
      _sourceComment,
    );
    expect(harness.registrar.restoreCalls, 1);
  });

  test('an approved price survives reconfiguring the toolbox', () async {
    final harness = await _Harness.create(source: _png(832, 1216));
    addTearDown(harness.dispose);
    final args = {'resource_ref': _sourceRef};

    await harness.estimate(args);
    harness.reconfigure();
    final result = await harness.upscale(args);

    expect(result.isError, isFalse, reason: '${_json(result)}');
    expect(harness.coordinator.requests, hasLength(1));
  });

  test('an approval for another source does not authorize this one', () async {
    final harness = await _Harness.create(source: _png(832, 1216));
    addTearDown(harness.dispose);

    final otherCost = await harness.estimate({
      'resource_ref': AgentChatResourceReferenceCodec.encodeJsonMap(
        generationImageResourceReference('other'),
      ),
    });
    final result = await harness.upscale({'resource_ref': _sourceRef});

    expect(otherCost, 1);
    expect(_json(result)['code'], 'upscale_cost_changed');
    expect(harness.coordinator.requests, isEmpty);
  });

  test(
    'external MCP cannot select a computer directly or by default',
    () async {
      final h = await _Harness.create(
        source: _png(32, 32),
        allowComputer: false,
      );
      addTearDown(h.dispose);
      for (final backend in [null, 'computer', 'comfyui']) {
        final result = await h.upscale({
          'resource_ref': _sourceRef,
          if (backend != null) 'backend': backend,
        });
        expect(_json(result)['code'], 'invalid_backend');
      }
      expect(h.coordinator.requests, isEmpty);
    },
  );
  test('invalid arguments are rejected before any request', () async {
    final harness = await _Harness.create(source: _png(832, 1216));
    final oversized = await _Harness.create(source: _png(2048, 2048));
    addTearDown(harness.dispose);
    addTearDown(oversized.dispose);

    final cases = <String, Map<String, dynamic>>{
      'invalid_source': {'resource_ref': _sourceRef, 'image_path': 'a.png'},
      'invalid_backend': {'resource_ref': _sourceRef, 'backend': 'other'},
      'scale_unsupported': {'resource_ref': _sourceRef, 'scale': 1.5},
      'invalid_scale': {
        'resource_ref': _sourceRef,
        'backend': 'comfyui',
        'scale': -1,
      },
      'invalid_save_path': {
        'resource_ref': _sourceRef,
        'save_path': 'up-{seed}.png',
      },
    };
    for (final MapEntry(key: code, value: args) in cases.entries) {
      expect(_json(await harness.upscale(args))['code'], code, reason: code);
    }
    expect(
      _json(await oversized.upscale({'resource_ref': _sourceRef}))['code'],
      'upscale_source_too_large',
    );
    expect(harness.coordinator.requests, isEmpty);
    expect(oversized.coordinator.requests, isEmpty);
  });

  test('backend failures are reported with their cause', () async {
    final failed = await _Harness.create(
      source: _png(832, 1216),
      result: const ImageUpscaleRejected(
        ImageUpscaleFailure.requestFailed,
        detail: '服务器返回错误: 402',
      ),
    );
    final signedOut = await _Harness.create(
      source: _png(832, 1216),
      result: const ImageUpscaleRejected(
        ImageUpscaleFailure.authenticationRequired,
      ),
    );
    addTearDown(failed.dispose);
    addTearDown(signedOut.dispose);
    final args = {'resource_ref': _sourceRef};

    await failed.estimate(args);
    await signedOut.estimate(args);
    final failure = _json(await failed.upscale(args));
    final unauthenticated = _json(await signedOut.upscale(args));

    expect(failure['code'], 'upscale_failed');
    expect(failure['message'], contains('402'));
    expect(unauthenticated['code'], 'authentication_required');
  });

  test(
    'published computer upscale uses agent permissions and delivers one saved result',
    () => HttpOverrides.runWithHttpOverrides(() async {
      final h = await _Harness.create(source: _png(32, 32));
      addTearDown(h.dispose);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final submitted = <Map>[];
      const canvas = {
        'model': 'anime',
        'name': 'Anime',
        'operation': 'upscale',
        'bindings': {'image': 'original'},
      };
      final model = {
        'id': 'anime',
        'name': 'Anime',
        'description': '',
        'canvas': canvas,
        'inputs': [
          {
            'id': 'original',
            'name': 'Image',
            'type': 'image',
            'required': true,
            'agent': true,
          },
          {'id': 'scale', 'name': 'Scale', 'type': 'number', 'agent': true},
          {'id': 'tile', 'name': 'Tile', 'type': 'integer', 'agent': false},
        ],
        'outputs': [
          {'id': 'result', 'name': 'Result', 'type': 'image', 'default': true},
        ],
      };
      var polls = 0;
      server.listen((request) async {
        final response = request.response;
        response.headers.contentType = ContentType.json;
        switch (request.uri.path) {
          case '/models':
            response.write(
              jsonEncode({
                'models': [model],
              }),
            );
          case '/generate':
            submitted.add(
              jsonDecode(await utf8.decoder.bind(request).join()) as Map,
            );
            response.write(jsonEncode({'id': 'job'}));
          case '/tasks/job':
            response.write(
              jsonEncode(
                polls++ == 0
                    ? {
                        'status': 'in_progress',
                        'progress': {
                          'stage': 'upscaling',
                          'step': 1,
                          'total': 3,
                        },
                      }
                    : {
                        'status': 'completed',
                        'canvas': canvas,
                        'workflow': 'anime',
                        'workflow_name': 'Anime',
                        'inputs': {'scale': 2},
                        'output_names': {'result': 'Result'},
                        'outputs': {
                          'result': [
                            {'type': 'image', 'resource': 'r1'},
                          ],
                        },
                      },
              ),
            );
          case '/images/r1':
            response.headers.contentType = ContentType('image', 'png');
            response.add(_png(64, 64));
          default:
            response.statusCode = 404;
        }
        await response.close();
      });
      final pc = h.container.read(localGenerationProvider);
      await pc.connect('http://127.0.0.1:${server.port}', 'test');
      final args = {
        'resource_ref': _sourceRef,
        'backend': 'computer',
        'workflow': 'anime',
        'scale': 2,
        'save_path': 'out/pc.png',
      };
      final denied = await h.upscale({
        ...args,
        'inputs': {'tile': 512},
      });
      expect(_json(denied)['code'], 'invalid_workflow_request');
      expect(submitted, isEmpty);
      expect(await h.estimate(args), 0);
      final result = await h.upscale(args);
      final payload = _json(result);
      expect(payload['task_id'], 'job', reason: payload.toString());
      expect(submitted.single['mode'], 'agent');
      expect(submitted.single['inputs']['original'], contains('base64'));
      expect(h.registrar.receipts.single?.inputs['scale'], 2);
      expect(h.registrar.receipts.single?.source?['prompt'], '1girl, smile');
      expect(h.registrar.receipts.single?.source?['seed'], 42);
      final published = (await pc.agentModels()).single;
      expect(published.toJson()['canvas']['operation'], 'upscale');
      expect(
        published.agentInputs.keys,
        unorderedEquals(['original', 'scale']),
      );
      await pc.agentSubmit(published, {'original': h.registrar.output!.bytes});
      expect(submitted.last['inputs']['original'], {'resource': 'r1'});
      expect(
        File(
          (payload['images'] as List).single['saved_path'] as String,
        ).existsSync(),
        isTrue,
      );
      expect(h.coordinator.requests, isEmpty);
      expect(pc.watching, isEmpty);
    }, _Loopback()),
  );

  test('save_path writes a copy of the upscaled image', () async {
    final harness = await _Harness.create(source: _png(832, 1216));
    addTearDown(harness.dispose);
    final args = {'resource_ref': _sourceRef, 'save_path': 'out/up-{id}.png'};

    await harness.estimate(args);
    final result = await harness.upscale(args);

    expect(result.isError, isFalse, reason: '${_json(result)}');
    final image = (_json(result)['images'] as List).single as Map;
    final savedPath = image['saved_path'] as String;
    expect(image['saved_path_source'], 'caller');
    expect(savedPath, endsWith('out/up-registered-1.png'));
    expect(File(savedPath).existsSync(), isTrue);
  });

  test('an upscale waiting on a busy backend stops when aborted', () async {
    final harness = await _Harness.create(
      source: _png(832, 1216),
      novelAiRunning: true,
    );
    addTearDown(harness.dispose);
    final args = {'resource_ref': _sourceRef};
    await harness.estimate(args);
    final controller = AbortController();

    final pending = harness.upscale(args, signal: controller.signal);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    controller.abort();

    await expectLater(pending, throwsStateError);
    expect(harness.coordinator.requests, isEmpty);
  });
}

final class _Harness {
  _Harness._({
    required this.container,
    required this.toolbox,
    required this.coordinator,
    required this.registrar,
    required this.workspace,
    required this.reconfigure,
  });

  static Future<_Harness> create({
    required Uint8List source,
    bool allowComputer = true,
    int subscriptionTier = 1,
    SubscriptionNotifier Function()? subscription,
    bool novelAiRunning = false,
    ImageUpscaleResult? result,
  }) async {
    final workspace = await Directory.systemTemp.createTemp('agent-upscale-');
    final registrar = _Registrar(workspace);
    final container = ProviderContainer(
      overrides: [
        secureStorageServiceProvider.overrideWith((ref) => _Storage()),
        subscriptionNotifierProvider.overrideWith(
          subscription ?? () => _TestSubscription(subscriptionTier),
        ),
        imageUpscaleCoordinatorProvider.overrideWith(
          (ref) => _FakeCoordinator(ref, result),
        ),
        imageGenerationNotifierProvider.overrideWith(() => registrar),
        novelAiUpscaleTaskProvider.overrideWith(
          () => _StubNovelAiTask(running: novelAiRunning),
        ),
      ],
    );
    final coordinator =
        container.read(imageUpscaleCoordinatorProvider) as _FakeCoordinator;
    final ref = container.read(_refProvider);
    final pathResolver = GenerationWorkspacePathResolver(
      workspaceDir: workspace.path,
    );
    final writer = GeneratedImageExportWriter(env: pathResolver.env);
    final toolbox = ImageUpscaleToolbox(ref, allowComputer: allowComputer);
    void configure() => toolbox.configure(
      sourceLoader: AgentImageSourceLoader(
        resolver: _BytesResolver(ref, _withComment(source)),
        pathResolver: pathResolver,
      ),
      savePathValidator: GenerationSavePathValidator(
        pathResolver: pathResolver,
        exportWriter: writer,
      ),
      exporter: GenerationSavePathExporter(writer: writer),
      readContract: GenerationImageReadContract(pathResolver),
      referencesGalleryOriginal: false,
    );
    configure();
    return _Harness._(
      container: container,
      toolbox: toolbox,
      coordinator: coordinator,
      registrar: registrar,
      workspace: workspace,
      reconfigure: configure,
    );
  }

  final ProviderContainer container;
  final ImageUpscaleToolbox toolbox;
  final _FakeCoordinator coordinator;
  final _Registrar registrar;
  final Directory workspace;

  /// 权限档切换重建注册表时会重新配置同一个工具箱。
  final void Function() reconfigure;

  Future<int?> estimate(Map<String, dynamic> args) =>
      toolbox.estimateAnlas(args);

  Future<AgentToolResult> upscale(
    Map<String, dynamic> args, {
    AbortSignal? signal,
  }) => toolbox.tools().single.execute('upscale', args, signal);

  Future<void> dispose() async {
    container.dispose();
    await workspace.delete(recursive: true);
  }

  static Uint8List _withComment(Uint8List png) =>
      UnifiedMetadataParser.embedTextChunkOnly(png, 'Comment', _sourceComment);
}

final class _FakeCoordinator extends ImageUpscaleCoordinator {
  _FakeCoordinator(super.ref, this._result);

  final ImageUpscaleResult? _result;
  final requests = <ImageUpscaleRequest>[];

  @override
  Future<ImageUpscaleResult> execute(
    ImageUpscaleRequest request, {
    required ImageUpscaleAdopter adopt,
  }) async {
    requests.add(request);
    final result = _result;
    if (result != null) return result;
    await adopt(
      ImageUpscaleOutput(
        bytes: _png(1664, 2432),
        kind: ImageUpscaleKind.novelAi,
        width: 1664,
        height: 2432,
      ),
    );
    return const ImageUpscaleSuccess(
      kind: ImageUpscaleKind.novelAi,
      width: 1664,
      height: 2432,
    );
  }
}

final class _Registration {
  const _Registration({
    required this.bytes,
    required this.saveToLocal,
    required this.replaceCurrentDisplay,
    required this.embedNaiMetadata,
  });

  final Uint8List bytes;
  final bool saveToLocal;
  final bool replaceCurrentDisplay;
  final bool embedNaiMetadata;
}

final class _Loopback extends HttpOverrides {}

final class _Storage extends SecureStorageService {
  @override
  Future<void> write(String key, String value) async {}
}

final class _Registrar extends ImageGenerationNotifier {
  _Registrar(this._directory);

  final Directory _directory;
  final registrations = <_Registration>[];
  int restoreCalls = 0;
  final receipts = <LocalGenerationReceipt?>[];
  GeneratedImage? output;
  @override
  Future<List<GeneratedImage>> registerBatch(
    List<(Uint8List, LocalGenerationReceipt?)> entries, {
    String? batchId,
    Uint8List? source,
  }) async {
    receipts.add(entries.single.$2);
    output = GeneratedImage(
      id: 'output',
      bytes: entries.single.$1,
      width: 64,
      height: 64,
    );
    return [output!];
  }

  @override
  ImageGenerationState build() => const ImageGenerationState();

  @override
  Future<void> ensureGenerationHistoryRestored() async => restoreCalls++;

  @override
  Future<GeneratedImage?> registerExternalImageEntry(
    Uint8List imageBytes, {
    required ImageParams params,
    int? width,
    int? height,
    Uint8List? comparisonSourceImage,
    bool saveToLocal = false,
    String? saveDirectoryPath,
    bool syncToGalleryIndex = true,
    bool addToDisplay = false,
    bool replaceCurrentDisplay = false,
    LocalGenerationReceipt? computerReceipt,
    bool embedNaiMetadata = true,
    String fileNameSuffix = '',
    DateTime? createdAt,
  }) async {
    registrations.add(
      _Registration(
        bytes: imageBytes,
        saveToLocal: saveToLocal,
        replaceCurrentDisplay: replaceCurrentDisplay,
        embedNaiMetadata: embedNaiMetadata,
      ),
    );
    final id = 'registered-${registrations.length}';
    final file = File('${_directory.path}/gallery/$id.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(imageBytes);
    return GeneratedImage(
      id: id,
      bytes: imageBytes,
      width: 1664,
      height: 2432,
      filePath: file.path,
    );
  }
}

final class _BytesResolver extends AgentResourceResolver {
  _BytesResolver(super.ref, this._bytes);

  final Uint8List _bytes;

  @override
  Future<ResolvedAgentResource?> resolve(
    AgentChatResourceReference requested,
  ) async => ResolvedAgentResource(
    reference: requested,
    label: 'source',
    bytes: _bytes,
  );
}

final class _TestSubscription extends SubscriptionNotifier {
  _TestSubscription(this._tier);

  final int _tier;

  @override
  SubscriptionState build() =>
      SubscriptionState.loaded(UserSubscription(tier: _tier, active: true));
}

final class _StubNovelAiTask extends NovelAiUpscaleTaskNotifier {
  _StubNovelAiTask({required this.running});

  final bool running;

  @override
  NovelAiUpscaleTaskState build() => NovelAiUpscaleTaskState(
    status: running
        ? NovelAiUpscaleTaskStatus.running
        : NovelAiUpscaleTaskStatus.idle,
  );
}
