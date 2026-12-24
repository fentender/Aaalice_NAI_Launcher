import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/core/storage/local_storage_service.dart';
import 'package:nai_launcher/core/storage/secure_storage_service.dart';
import 'package:nai_launcher/features/generation/data/datasources/remote/local_composition.dart';
import 'package:nai_launcher/features/generation/data/datasources/remote/local_image_api.dart';
import 'package:nai_launcher/features/generation/data/datasources/remote/local_model_resource.dart';
import 'package:nai_launcher/features/generation/data/models/image/image_params.dart';
import 'package:nai_launcher/features/generation/providers/generation/image_workflow_models.dart';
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
        localGenerationProvider.overrideWith(_Computer.new),
        secureStorageServiceProvider.overrideWith((_) => _Storage()),
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
      ],
    );
    addTearDown(scope.dispose);
    final computer = scope.read(localGenerationProvider);
    await computer.connect('http://127.0.0.1:${server.port}', 'fixture');
    await computer.selectCanvas('wan');
    const workflow = ImageWorkflowState();
    final params = ImageParams(
      prompt: 'move',
      negativePrompt: 'flash',
      sourceImage: Uint8List.fromList([1, 2]),
    );
    expect(
      computer.canvasOperation(workflow, const ImageParams()),
      'img2video',
    );
    final draft = computer.canvasDraft('img2video')!;
    expect(draft.needsWorkflowForm, isTrue);
    expect(
      () => computer.prepareCanvas(workflow, params),
      throwsFormatException,
    );
    final pose = draft.editableFields.singleWhere(
      (field) => field.id == 'pose_video',
    );
    draft.setMedia(pose, 0, Uint8List.fromList([3, 4]), 'pose.mp4');
    expect(
      () => computer.prepareCanvas(workflow, params),
      throwsFormatException,
    );
    draft.editableFields
        .singleWhere((field) => field.id == 'low_model')
        .setValue(0, 'low');
    computer.editConditions(
      const LocalConditions(loras: [LocalLora('motion', 0.4, null)]),
    );

    await computer.generateCanvas(workflow, params);
    expect(computer.phase, LocalPhase.done);
    expect(computer.results.values.single.single, (
      resource: 'clip',
      filename: 'clip.mp4',
    ));
    expect(downloads, isEmpty);
    expect(bodies.single, {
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
  Future<void> write(String key, String value) async {}

  @override
  Future<void> delete(String key) async {}
}

class _Computer extends LocalGenerationController {
  _Computer(super.ref);
  @override
  ({String positive, String negative}) canvasPrompts(
    ImageParams params, {
    LocalImageModel? workflow,
  }) => (positive: params.prompt, negative: params.negativePrompt);
}
