import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/infrastructure/storage/local_storage_service.dart';
import 'package:nai_launcher/infrastructure/storage/secure_storage_service.dart';
import 'package:nai_launcher/infrastructure/gateway/local_composition.dart';
import 'package:nai_launcher/infrastructure/gateway/local_image_api.dart';
import 'package:nai_launcher/infrastructure/gateway/local_model_resource.dart';
import 'package:nai_launcher/features/generation/data/models/image/image_params.dart';
import 'package:nai_launcher/features/creation/domain/image_workflow_models.dart';
import 'package:nai_launcher/features/generation/providers/generation/local_generation_controller.dart';
import 'package:nai_launcher/features/model_catalog/model_catalog.dart';
import 'package:nai_launcher/features/model_catalog/showroom_cache.dart';

import '../../../helpers/memory_local_storage.dart';

void main() {
  test('登记变化刷新整个目录，304 和磁盘缓存保留状态及关联', () async {
    final temp = await Directory.systemTemp.createTemp('model-registry-');
    addTearDown(() => temp.delete(recursive: true));
    final cache = _Cache(temp);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var reason = 'Missing decoder';
    var notModified = false;
    server.listen((request) async {
      final response = request.response;
      response.headers.contentType = ContentType.json;
      final registry = [_registryEntry(reason)];
      final tag = LocalImageApi.catalogContentVersion(
        [_videoModel],
        [],
        registry,
      );
      if (request.headers.value('If-None-Match') == '"$tag"') {
        notModified = true;
        response.statusCode = 304;
      } else {
        response.write(
          jsonEncode({
            'models': [_videoModel],
            'registry': registry,
          }),
        );
      }
      await response.close();
    });
    final api = LocalImageApi('http://127.0.0.1:${server.port}', 'fixture');
    addTearDown(api.close);
    final initial = await ModelCatalog.load(
      api,
      cache: cache,
      peerKey: 'fixture',
    );
    await cache.persisted;
    expect(initial.registry.single.reason, reason);

    reason = 'Not installed';
    final updated = await ModelCatalog.load(api, existing: initial);
    await cache.persisted;
    expect(updated.version, isNot(initial.version));
    expect(updated.registry.single.reason, reason);
    final fromCache = (await ModelCatalog.fromCache(cache, 'fixture'))!;
    expect(fromCache.registry.single.toJson(), _registryEntry(reason));
    final unchanged = await ModelCatalog.load(api, existing: fromCache);
    expect(notModified, isTrue);
    expect(unchanged.registry, same(fromCache.registry));
    expect(
      unchanged.withUpdatedCard({'id': 'wan'}).registry,
      unchanged.registry,
    );
    await cache.persisted;
  });

  test('LoRA 展示资料在目录和保存回执中保留权重版本及样例出处', () async {
    final original = {
      'resource_id': 'lora-resource',
      'resource_version': 'weight-v1',
      'version': 'display-v1',
      'display_name': 'Watercolor',
      'description': null,
      'categories': ['style'],
      'tags': ['watercolor'],
      'cover_id': null,
      'samples': [],
    };
    final sample = {
      'id': 'photo',
      'resource_version': 'weight-v1',
      'image': 'lora_original',
      'thumbnail': 'lora_thumbnail',
      'x': 0.3,
      'y': 0,
      'attribution': {
        'model_id': 'illustrious',
        'operation': 'txt2img',
        'base_resources': [
          {'resource_id': 'base-resource', 'resource_version': 'base-v1'},
        ],
        'loras': [
          {
            'id': 'alias',
            'resource_id': 'lora-resource',
            'resource_version': 'weight-v1',
            'strength_model': 0.5,
          },
        ],
      },
    };
    final saved = {
      ...original,
      'version': 'display-v2',
      'cover_id': 'photo',
      'samples': [sample],
    };
    final bodies = <Map>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      final response = request.response;
      response.headers.contentType = ContentType.json;
      if (request.uri.path == '/lora-showcase') {
        bodies.add(jsonDecode(await utf8.decoder.bind(request).join()) as Map);
        response.write(jsonEncode(saved));
      } else {
        response.write(
          jsonEncode({
            'models': [],
            'registry': [
              {
                ..._registryEntry(''),
                'id': 'lora-resource',
                'kind': 'lora',
                'resource_version': 'weight-v1',
                'profile': original,
              },
            ],
          }),
        );
      }
      await response.close();
    });
    final api = LocalImageApi('http://127.0.0.1:${server.port}', 'fixture');
    addTearDown(api.close);
    final registry = (await api.fetchModels()).registry.single;
    expect(registry.resourceVersion, 'weight-v1');
    expect(registry.loraProfile!.version, 'display-v1');
    expect(LocalModelResource.fromJson(registry.toJson()).loraProfile!.tags, [
      'watercolor',
    ]);
    final savedProfile = await api.updateLoraProfile(
      registry.loraProfile!,
      samples: [
        LoraSampleEdit(
          id: 'photo',
          x: 0.3,
          bytes: Uint8List.fromList([1, 2]),
          imageProofs: ['proof'],
        ),
      ],
    );
    expect(bodies.single['samples'], [
      {
        'id': 'photo',
        'x': 0.3,
        'y': 0,
        'data': 'AQI=',
        'image_proofs': ['proof'],
      },
    ]);
    expect(savedProfile.version, 'display-v2');
    expect(savedProfile.toJson(), saved);
    final lora = savedProfile.samples.single.attribution!.loras.single;
    expect(lora.resourceId, 'lora-resource');
    expect(lora.toRequestJson(), {
      'id': 'alias',
      'strength_model': 0.5,
      'resource_version': 'weight-v1',
    });
    final receipt = LocalGenerationReceipt.fromJson({
      'model_id': 'illustrious',
      'operation': 'txt2img',
      'inputs': <String, Object>{},
      'output_names': <String, Object>{},
      'image_proofs': ['proof'],
    });
    expect(LocalGenerationReceipt.fromJson(receipt.toJson()).imageProofs, [
      'proof',
    ]);
    expect(
      LocalGenerationReceipt.fromJson(
        {...receipt.toJson()}..remove('image_proofs'),
      ).imageProofs,
      isEmpty,
    );
  });

  test('图生视频沿用模型操作和素材绑定，视频完成后作为下载结果', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final bodies = <Map>[];
    final downloads = <String>[];
    server.listen((request) async {
      final response = request.response;
      response.headers.contentType = ContentType.json;
      switch (request.uri.path) {
        case '/models':
          response.write(
            jsonEncode({
              'models': [_videoModel],
            }),
          );
        case '/generate':
          bodies.add(
            jsonDecode(await utf8.decoder.bind(request).join()) as Map,
          );
          response.statusCode = 202;
          response.write(jsonEncode({'id': 'video-job'}));
        case '/tasks/video-job':
          response.write(
            jsonEncode({
              'status': 'completed',
              'workflow': 'wan-video',
              'canvas': _videoModel['canvas'],
              'output_names': {'result': 'Video'},
              'outputs': {
                'result': [
                  {'type': 'video', 'resource': 'clip', 'filename': 'clip.mp4'},
                ],
              },
            }),
          );
        default:
          downloads.add(request.uri.path);
          response.statusCode = 404;
      }
      await response.close();
    });
    final scope = ProviderContainer(
      overrides: [
        secureStorageServiceProvider.overrideWith((_) => _Storage()),
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
      ],
    );
    addTearDown(scope.dispose);
    final computer = scope.read(localGenerationProvider);
    await computer.connect('http://127.0.0.1:${server.port}', 'fixture');
    await computer.canvas.selectCanvas('wan');
    const workflow = ImageWorkflowState();
    final params = ImageParams(
      prompt: 'move',
      negativePrompt: 'flash',
      sourceImage: Uint8List.fromList([1, 2]),
    );
    expect(
      computer.canvas.canvasOperation(workflow, const ImageParams()),
      'img2video',
    );
    final draft = computer.canvas.canvasDraft('img2video')!;
    expect(draft.needsWorkflowForm, isTrue);
    expect(
      () => computer.canvas.prepareCanvas(workflow, params),
      throwsFormatException,
    );
    final pose = draft.editableFields.singleWhere(
      (field) => field.id == 'pose_video',
    );
    draft.setMedia(pose, 0, Uint8List.fromList([3, 4]), 'pose.mp4');
    expect(
      () => computer.canvas.prepareCanvas(workflow, params),
      throwsFormatException,
    );
    draft.editableFields
        .singleWhere((field) => field.id == 'low_model')
        .setValue(0, 'low');
    computer.canvas.editConditions(
      const LocalConditions(loras: [LocalLora('motion', 0.4, null)]),
    );

    final request = computer.canvas.prepareCanvas(workflow, params);
    final prepared = computer.prepareGeneration(
      request,
      workflow: computer.captureWorkflow(draft.model),
      source: GenerationSource.canvas,
    );
    await computer.submitPrepared(prepared);
    expect(computer.phase, LocalPhase.done);
    expect(computer.results.values.single.single, (
      resource: 'clip',
      filename: 'clip.mp4',
    ));
    expect(downloads, isEmpty);
    expect(bodies.single, {
      'request_id': startsWith('req-'),
      'model_id': 'wan',
      'operation': 'img2video',
      'revision': 'video-v1',
      'mode': 'manual',
      'inputs': {
        'image': {'base64': 'AQI='},
        'prompt': 'move',
        'negative_prompt': 'flash',
        'pose_video': {'base64': 'AwQ='},
        'low_model': 'low',
        'width': 512,
        'height': 512,
        'length': 17,
      },
      'loras': [
        {'id': 'motion', 'strength_model': 0.4},
      ],
      'outputs': ['result'],
    });
  });
}

Map<String, Object> _registryEntry(String reason) => {
  'id': 'video-resource',
  'name': 'Video base',
  'kind': 'diffusion',
  'family': 'wan',
  'state': 'unavailable',
  'reason': reason,
  'models': ['wan'],
};

Map<String, Object> field(
  String id,
  String type, [
  Map<String, Object> values = const {},
]) => {
  'id': id,
  'name': id,
  'description': '',
  'type': type,
  'required': false,
  ...values,
};

final _videoModel = {
  'id': 'wan-video',
  'name': 'Wan Video',
  'description': '',
  'canvas': {
    'model': 'wan',
    'name': 'Wan',
    'operation': 'img2video',
    'bindings': {
      'image': 'image',
      'prompt': 'prompt',
      'negative_prompt': 'negative_prompt',
    },
  },
  'inputs': [
    field('image', 'image', {'required': true}),
    field('prompt', 'text', {'required': true}),
    field('negative_prompt', 'text'),
    field('pose_video', 'video', {'required': true}),
    field('low_model', 'choice', {
      'required': true,
      'choices': ['low'],
    }),
    field('width', 'integer', {'default': 512}),
    field('height', 'integer', {'default': 512}),
    field('length', 'integer', {'default': 17}),
  ],
  'outputs': [
    field('result', 'video', {'default': true}),
  ],
  'composition': {
    'revision': 'video-v1',
    'family': 'wan',
    'references': {'max_count': 0, 'roles': []},
    'loras': {
      'max_count': 1,
      'items': [
        {'id': 'motion', 'name': 'Motion', 'min': 0, 'max': 1, 'stage': 'low'},
      ],
    },
  },
};

class _Cache extends ShowroomCache {
  _Cache(Directory directory) : super(directoryProvider: () async => directory);
  Future<void>? persisted;

  @override
  Future<void> saveCatalog(
    String peerKey, {
    required String version,
    required List<LocalImageModel> models,
    required Map<String, Map<String, dynamic>> showcase,
    List<LocalModelResource> registry = const [],
  }) => persisted = super.saveCatalog(
    peerKey,
    version: version,
    models: models,
    showcase: showcase,
    registry: registry,
  );
}

class _Storage extends SecureStorageService {
  @override
  Future<String?> read(String key) async => null;

  @override
  Future<void> write(String key, String value) async {}

  @override
  Future<void> delete(String key) async {}
}
