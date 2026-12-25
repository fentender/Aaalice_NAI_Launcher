import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:hive_ce_flutter/hive_ce_flutter.dart';
import 'package:nai_launcher/core/constants/storage_keys.dart';
import 'package:nai_launcher/infrastructure/storage/local_storage_service.dart';
import 'package:nai_launcher/features/library/services/generation_history_storage_service.dart';
import 'package:nai_launcher/features/library/storage/generation_history_box_storage.dart';
import 'package:nai_launcher/infrastructure/gateway/local_image_api.dart';
import 'package:nai_launcher/infrastructure/gateway/local_model_resource.dart';
import 'package:nai_launcher/features/generation/providers/generation/local_generation_controller.dart';
import 'package:nai_launcher/features/generation/providers/generation/local_workflow_draft.dart';
import 'package:nai_launcher/features/generation/providers/image_generation_provider.dart';
import 'package:nai_launcher/features/model_catalog/model_catalog.dart';
import 'package:nai_launcher/features/model_catalog/screens/model_showroom.dart';
import 'package:nai_launcher/features/model_catalog/screens/showroom_sample.dart';
import 'package:nai_launcher/features/model_catalog/showroom_cache.dart';
import 'package:nai_launcher/features/model_catalog/workflow_definition.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';

import '../../../helpers/memory_local_storage.dart';

final _testPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

Map<String, dynamic> _sampleMap(String id, {String? theme}) => {
  'image': id,
  'thumbnail': '$id-thumb',
  if (theme != null) 'theme': theme,
  'source': 'standard',
  'scope': 'general',
};

LocalImageModel _workflow({String id = 'wf_txt2img', String model = 'm1'}) =>
    LocalImageModel.fromJson({
      'id': id,
      'name': 'Model $model',
      'description': '',
      'inputs': [
        {
          'id': 'text_1',
          'name': 'Prompt',
          'type': 'text',
          'required': true,
          'agent': true,
        },
        {'id': 'text_2', 'name': 'Negative', 'type': 'text', 'required': false},
      ],
      'outputs': [
        {'id': 'result', 'name': 'Image', 'type': 'image', 'default': true},
      ],
      'canvas': {
        'model': model,
        'name': 'Model $model',
        'operation': 'txt2img',
        'bindings': {'prompt': 'text_1', 'negative_prompt': 'text_2'},
      },
    });

Map<String, dynamic> _card({
  required List<Map?> featured,
  required List<Map> samples,
  String id = 'm1',
  String version = 'v1',
}) => {
  'id': id,
  'version': version,
  'profile': {'name': 'Test Model', 'family': 'SDXL'},
  'featured': featured,
  'samples': samples,
};

LocalImageModel _editableWorkflow({
  String description = '',
  int defaultSteps = 20,
  int minimumSteps = 1,
  bool agentMayTune = true,
  bool reordered = false,
  bool hiddenRequired = false,
  bool hasNewField = false,
}) {
  final base = _workflow().toJson();
  final inputs = [
    for (final field in base['inputs'] as List<Map<String, dynamic>>)
      {...field, 'agent': true},
    {
      'id': 'steps',
      'name': 'Steps',
      'type': 'integer',
      'default': defaultSteps,
      'min': minimumSteps,
      'max': 60,
      'agent': true,
    },
    {
      'id': 'guidance',
      'name': 'Guidance',
      'type': 'number',
      if (!hiddenRequired) 'default': 2,
      'min': 1,
      'max': 8,
      'agent': agentMayTune,
      'display': 'hidden',
      'required': hiddenRequired,
    },
    {
      'id': 'batch_size',
      'name': 'Batch',
      'type': 'integer',
      'default': 1,
      'min': 1,
      'max': 4,
      'agent': false,
    },
    if (hasNewField)
      {
        'id': 'cfg',
        'name': 'CFG',
        'type': 'number',
        'default': 0.5,
        'min': 0,
        'max': 1,
        'agent': true,
      },
  ];
  return LocalImageModel.fromJson({
    ...base,
    'name': reordered ? 'Renamed' : base['name'],
    'description': description,
    'inputs': reordered ? inputs.reversed.toList() : inputs,
    'outputs': [
      ...base['outputs'] as List<Map<String, dynamic>>,
      {'id': 'extra', 'name': 'Extra', 'type': 'image', 'default': false},
    ],
  });
}

GeneratedImage _work(String id, {String model = 'm1'}) => GeneratedImage(
  id: id,
  bytes: _testPng,
  width: 1,
  height: 1,
  computerReceipt: LocalGenerationReceipt.fromJson({
    'workflow': 'wf_txt2img',
    'inputs': <String, dynamic>{},
    'output_names': <String, String>{},
    'canvas': {
      'model': model,
      'name': 'Model $model',
      'operation': 'txt2img',
      'bindings': {'prompt': 'text_1', 'negative_prompt': 'text_2'},
    },
  }),
);

// 目录在后台写入。保留真实文件操作，离线重开前只等待已发起的写入。
class _DiskCache extends ShowroomCache {
  _DiskCache(Directory root) : super(directoryProvider: () async => root);

  final _writes = <Future<void>>[];

  @override
  Future<void> saveCatalog(
    String peerKey, {
    required String version,
    required List<LocalImageModel> models,
    required Map<String, Map<String, dynamic>> showcase,
    List<LocalModelResource> registry = const [],
  }) {
    final write = super.saveCatalog(
      peerKey,
      version: version,
      models: models,
      showcase: showcase,
      registry: registry,
    );
    _writes.add(write);
    return write;
  }

  @override
  Future<void> writeSample(String resource, Uint8List bytes) {
    final write = super.writeSample(resource, bytes);
    _writes.add(write);
    return write;
  }

  Future<void> flush() async {
    await Future.wait(_writes);
    _writes.clear();
  }
}

class _FakeLocalApi extends LocalImageApi {
  _FakeLocalApi({required this.handler, this.resourceHandler})
    : super('http://127.0.0.1:1', 'tok');

  final Future<CatalogResponse> Function(String? ifNoneMatch) handler;
  final Future<Uint8List> Function(String id)? resourceHandler;
  final requestedIfNoneMatch = <String?>[];
  final requestedResources = <String>[];

  @override
  Future<CatalogResponse> fetchModels({String? ifNoneMatch}) {
    requestedIfNoneMatch.add(ifNoneMatch);
    return handler(ifNoneMatch);
  }

  @override
  Future<Uint8List> resource(String id) async {
    requestedResources.add(id);
    if (resourceHandler != null) return resourceHandler!(id);
    return _testPng;
  }
}

class HttpClientAdapterStub implements HttpClientAdapter {
  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    throw UnimplementedError();
  }
}

class _ShowroomTestPc extends LocalGenerationController {
  _ShowroomTestPc(super.ref, {this.onSync});

  final Future<bool> Function(
    Map<String, dynamic> snapshot,
    List<Map<String, Object>?> slots,
  )?
  onSync;

  Map<String, dynamic>? _card;
  final _samples = <String, Uint8List>{};
  int networkFetches = 0;

  void setCard(Map<String, dynamic> value) {
    _card = value;
    notifyListeners();
  }

  void seedSample(String id, Uint8List bytes) => _samples[id] = bytes;

  @override
  bool get connected => true;

  @override
  bool get busy => false;

  @override
  bool get hasJob => false;

  @override
  String get code => 'test-pc';

  @override
  List<LocalImageModel> get models => [_workflow()];

  @override
  Map<String, String> get canvasChoices => const {'m1': 'Test Model'};

  @override
  Map<String, dynamic>? showcase(String model) => model == 'm1' ? _card : null;

  @override
  Uint8List? sampleSync(String resource) => _samples[resource];

  @override
  Future<Uint8List> sample(String resource) async {
    networkFetches++;
    return _samples[resource] ?? _testPng;
  }

  @override
  Future<bool> syncDisplay(
    Map<String, dynamic> snapshot,
    List<Map<String, Object>?> slots,
  ) async {
    if (onSync != null) return onSync!(snapshot, slots);
    _card = {
      ...snapshot,
      'version': 'v2',
      'featured': [
        for (var i = 0; i < slots.length; i++)
          slots[i] == null ? null : _sampleMap('synced-$i'),
      ],
    };
    notifyListeners();
    return true;
  }
}

class _WorkBox extends GenerationHistoryBoxStorage {
  final values = <String, Object?>{};
  @override
  bool get isOpen => true;
  @override
  List<String> keysWithPrefix(String prefix) =>
      values.keys.where((k) => k.startsWith(prefix)).toList();
  @override
  Future<void> putAll(Map<String, Object?> entries) async =>
      values.addAll(entries);
  @override
  Future<Object?> read(String key) async => values[key];
}

class _WorkStorage extends GenerationHistoryStorageService {
  _WorkStorage() : super(boxStorage: _WorkBox());
}

class _EmptyHistory extends ImageGenerationNotifier {
  @override
  ImageGenerationState build() => const ImageGenerationState(history: []);
}

List<String> _visibleThumbResources(WidgetTester tester) => tester
    .widgetList<ShowroomSample>(find.byType(ShowroomSample).hitTestable())
    .map((w) => w.resource)
    .toList();

void main() {
  group('工作流定义与草稿', () {
    const prompts = {'prompt': 'forest', 'negative_prompt': 'rain'};

    test('定义版本忽略展示变化并识别权限和参数约束', () {
      final baseline = workflowDefinitionVersion(_editableWorkflow());
      expect(
        workflowDefinitionVersion(
          _editableWorkflow(description: 'New description', reordered: true),
        ),
        baseline,
      );
      expect(
        workflowDefinitionVersion(_editableWorkflow(agentMayTune: false)),
        isNot(baseline),
      );
      expect(
        workflowDefinitionVersion(_editableWorkflow(minimumSteps: 12)),
        isNot(baseline),
      );
      final published = _editableWorkflow().toJson();
      final canvas = published['canvas'] as Map;
      final swapped = LocalImageModel.fromJson({
        ...published,
        'canvas': {
          ...canvas,
          'bindings': {'prompt': 'text_2', 'negative_prompt': 'text_1'},
        },
      });
      expect(workflowDefinitionVersion(swapped), isNot(baseline));
    });

    test('隐藏字段可由授权的 Agent 编辑，手动专属字段保持原值', () {
      final draft = LocalWorkflowDraft(_editableWorkflow());
      final original = draft.parameters;
      expect(original.fields, isNot(contains('guidance')));
      expect(
        draft.editableFields.map((field) => field.id),
        isNot(contains('guidance')),
      );
      expect(original.canAgentWrite('guidance'), isTrue);
      expect(original.canAgentWrite('batch_size'), isFalse);
      expect(
        () => original.change({'batch_size': 2}, agent: true),
        throwsFormatException,
      );
      final manual = draft.snapshot(prompts);
      expect(manual.inputs, isNot(contains('guidance')));
      expect(manual.inputs['batch_size'], 1);
      draft.applyParameters(original.change({'guidance': 4.5}, agent: true));
      final gateway = draft.snapshot(prompts, agent: true);
      expect(gateway.inputs['guidance'], 4.5);
      expect(gateway.inputs, isNot(contains('batch_size')));
      expect(gateway.inputs['text_1'], 'forest');
      expect(() => draft.snapshot(prompts), throwsFormatException);
      expect(() => gateway.forManual(draft.model), throwsFormatException);
      expect(draft.parameters.values['guidance'], 4.5);
      draft.applyParameters(
        draft.parameters.change({'guidance': 2}, agent: true),
      );
      expect(draft.snapshot(prompts).inputs, isNot(contains('guidance')));
    });

    test('必填隐藏参数保留在目录中的 Agent 工作流', () async {
      final workflow = _editableWorkflow(hiddenRequired: true);
      final catalog = await ModelCatalog.load(
        _FakeLocalApi(
          handler: (_) async =>
              CatalogResponse(notModified: false, models: [workflow]),
        ),
      );
      expect(catalog.models, isEmpty);
      expect(catalog.definitions.single, same(workflow));
      final draft = LocalWorkflowDraft(catalog.definitions.single);
      draft.applyParameters(
        draft.parameters.change({'guidance': 4.5}, agent: true),
      );
      expect(draft.snapshot(prompts, agent: true).inputs['guidance'], 4.5);
      expect(() => draft.snapshot(prompts), throwsFormatException);
    });

    test('刷新时继承默认但保留显式值、输出和配对目标隔离', () {
      final store = WorkflowDraftStore();
      final first = _editableWorkflow();
      LocalWorkflowDraft resolve(
        String pairing,
        String target,
        LocalImageModel model,
      ) => store.resolve(pairing: pairing, target: target, model: model);
      final canvas = resolve('pc-a', 'canvas', first);
      final work = resolve('pc-a', 'artwork-1', first);
      canvas.applyParameters(canvas.parameters.change({'steps': 20}));
      canvas.selectOutput('extra', true);
      final revision = canvas.revision;
      final renamed = _editableWorkflow(
        description: 'Refreshed',
        reordered: true,
      );
      store.reconcile(pairing: 'pc-a', models: [renamed]);
      expect(canvas.revision, revision);
      expect(resolve('pc-a', 'canvas', renamed), same(canvas));
      expect(canvas.model.name, 'Renamed');

      final newDefaults = _editableWorkflow(
        defaultSteps: 32,
        hasNewField: true,
      );
      store.reconcile(pairing: 'pc-a', models: [newDefaults]);
      expect(canvas.snapshot(prompts).inputs['steps'], 20);
      expect(canvas.snapshot(prompts).inputs['cfg'], 0.5);
      expect(canvas.snapshot(prompts).outputs, contains('extra'));
      expect(work.snapshot(prompts).inputs['steps'], 32);
      expect(
        resolve(
          'pc-b',
          'canvas',
          newDefaults,
        ).snapshot(prompts).inputs['steps'],
        32,
      );

      final preview = store.preview(
        pairing: 'pc-a',
        target: 'canvas',
        model: newDefaults,
      );
      preview.applyParameters(preview.parameters.change({'steps': 35}));
      preview.selectOutput('extra', false);
      expect(preview.snapshot(prompts).inputs['steps'], 35);
      expect(canvas.snapshot(prompts).inputs['steps'], 20);
      expect(canvas.includesOutput('extra'), isTrue);
    });

    test('下架保留草稿，锁定冲突必须修复后才允许提交', () {
      final store = WorkflowDraftStore();
      final initial = _editableWorkflow();
      final draft = store.resolve(
        pairing: 'pc',
        target: 'canvas',
        model: initial,
      );
      final unlocked = store.resolve(
        pairing: 'pc',
        target: 'artwork',
        model: initial,
      );
      unlocked.applyParameters(unlocked.parameters.change({'steps': 20}));
      draft.updateLocks({'steps'});
      store.reconcile(pairing: 'pc', models: []);
      expect(draft.available, isFalse);
      expect(() => draft.snapshot(prompts), throwsFormatException);
      store.reconcile(
        pairing: 'pc',
        models: [_editableWorkflow(defaultSteps: 30, minimumSteps: 25)],
      );
      expect(draft.available, isTrue);
      expect(draft.conflicts, {'steps'});
      expect(unlocked.adjustedFields, {'steps'});
      expect(unlocked.snapshot(prompts).inputs['steps'], 30);
      expect(() => draft.snapshot(prompts), throwsFormatException);
      expect(
        () => draft.parameters.change({'steps': 30}, agent: true),
        throwsFormatException,
      );
      store.reconcile(pairing: 'pc', models: [initial]);
      expect(draft.conflicts, isEmpty);
      expect(draft.snapshot(prompts).inputs['steps'], 20);
      expect(unlocked.snapshot(prompts).inputs['steps'], 20);
      store.reconcile(
        pairing: 'pc',
        models: [_editableWorkflow(defaultSteps: 30, minimumSteps: 25)],
      );
      draft.applyParameters(
        draft.parameters.change(
          {'steps': 35},
          agent: true,
          explicit: {'steps'},
        ),
      );
      expect(draft.parameters.locks, {'steps'});
      expect(draft.snapshot(prompts).inputs['steps'], 35);
    });
  });
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Hive.openBox<dynamic>(StorageKeys.settingsBox, bytes: Uint8List(0));
  });
  tearDownAll(() async {
    await Hive.close();
  });

  group('ShowroomModel scene fallback & custom tail', () {
    test('前 3 位为空时自动按主题回退默认标准样片，并紧接第 4+ 位自定义展图', () {
      final sPortrait = _sampleMap('std-p', theme: 'portrait');
      final sLandscape = _sampleMap('std-l', theme: 'landscape');
      final sCity = _sampleMap('std-c', theme: 'city');
      final custom1 = _sampleMap('cust-1');
      final custom2 = _sampleMap('cust-2');
      final customScene = _sampleMap('cust-scene');

      final model = ShowroomModel(
        'm1',
        'Test Model',
        _card(
          featured: [null, customScene, null, custom1, null, custom2],
          samples: [sCity, sPortrait, sLandscape],
        ),
        [_workflow()],
      );

      expect(model.editable, isTrue);
      expect(model.isSceneDefault(0), isTrue);
      expect(model.isSceneDefault(1), isFalse);
      expect(model.isSceneDefault(2), isTrue);
      expect(model.display.map((m) => m?['image']).toList(), [
        'std-p',
        'cust-scene',
        'std-c',
        'cust-1',
        'cust-2',
      ]);
    });
  });

  group('ShowroomCache & ModelCatalog persistence / ETag 304', () {
    late Directory tempDir;
    late _DiskCache cache;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('showroom_cache_test_');
      cache = _DiskCache(tempDir);
    });

    tearDown(() async {
      await cache.flush();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('LoRA 样例缓存随配对和展示版本隔离，工作流刷新仍可离线读取', () async {
      LocalModelResource resource(String display) => LocalModelResource.fromJson({
        'id': 'texture',
        'name': 'Texture',
        'family': 'SDXL',
        'kind': 'lora',
        'state': 'ready',
        'reason': '',
        'models': ['m1'],
        'resource_version': 'weights-v1',
        'profile': {
          'resource_id': 'texture',
          'resource_version': 'weights-v1',
          'version': display,
          'display_name': 'Texture',
          'categories': [],
          'tags': [],
          'samples': [
            {
              'id': 'sample',
              'image': 'full',
              'thumbnail': 'thumb',
              'resource_version': 'weights-v1',
              'x': 0,
              'y': 0,
            },
          ],
        },
      });
      Future<void> publish(String peer, String workflow, LocalModelResource item) =>
          cache.saveCatalog(peer, version: workflow, models: [_workflow()],
            showcase: {}, registry: [item]);

      final original = resource('display-v1');
      final profile = original.loraProfile!;
      final sample = profile.samples.single;
      await publish('peer-a', 'workflow-v1', original);
      await publish('peer-b', 'workflow-v1', original);
      final key = loraSampleCacheKey(showroomPeerScope('peer-a'), profile, sample, sample.thumbnail);
      await cache.writeSample(key, _testPng);
      await publish('peer-a', 'workflow-v2', original);
      final fromA = (await ModelCatalog.fromCache(cache, 'peer-a'))!;
      expect(await fromA.loraSample(profile, sample, thumbnail: true), _testPng);
      final fromB = (await ModelCatalog.fromCache(cache, 'peer-b'))!;
      await expectLater(fromB.loraSample(profile, sample, thumbnail: true), throwsStateError);

      final edited = resource('display-v2');
      await publish('peer-a', 'workflow-v2', edited);
      expect(await cache.readSample(key), isNull);
      final replaced = (await ModelCatalog.fromCache(cache, 'peer-a'))!;
      final nextProfile = edited.loraProfile!;
      await expectLater(
        replaced.loraSample(nextProfile, nextProfile.samples.single, thumbnail: true),
        throwsStateError,
      );
    });

    test('目录快照持久化、304/同哈希复用内存缓存、磁盘样片命中与过期清理', () async {
      final modelList = [_workflow()];
      final showcaseV1 = {
        'm1': _card(
          featured: [null, null, null, _sampleMap('extra1')],
          samples: [
            _sampleMap('p1', theme: 'portrait'),
            _sampleMap('l1', theme: 'landscape'),
            _sampleMap('c1', theme: 'city'),
          ],
          version: 'hash-v1',
        ),
      };
      final api = _FakeLocalApi(
        handler: (ifNoneMatch) async {
          if (ifNoneMatch == 'hash-v1') {
            return const CatalogResponse(
              notModified: true,
              version: 'hash-v1',
              models: [],
              showcase: {},
            );
          }
          return CatalogResponse(
            notModified: false,
            version: 'hash-v1',
            models: modelList,
            showcase: showcaseV1,
          );
        },
        resourceHandler: (_) async => Uint8List.fromList(_testPng),
      );

      final loaded = await ModelCatalog.load(
        api,
        cache: cache,
        peerKey: 'peer-a',
      );
      expect(loaded.version, 'hash-v1');
      expect(api.requestedIfNoneMatch, [null]);

      // 首次拉取落盘。
      final fetched = await loaded.sample('p1-thumb');
      expect(fetched, isNotEmpty);
      expect(api.requestedResources, ['p1-thumb']);
      expect(loaded.sampleSync('p1-thumb'), isNotNull);

      await cache.flush();

      // 新建目录从缓存秒开，无需再访问网络即可读取已落盘样片。
      final restored = await ModelCatalog.fromCache(cache, 'peer-a');
      expect(restored, isNotNull);
      expect(restored!.version, 'hash-v1');
      expect(restored.sampleSync('p1-thumb'), isNull);
      final fromDisk = await restored.sample('p1-thumb');
      expect(fromDisk, _testPng);
      expect(api.requestedResources, ['p1-thumb']); // 未触发第二次网络下载

      // 带 If-None-Match 刷新返回 304，直接复用模型与内存图片。
      final after304 = await ModelCatalog.load(
        api,
        existing: restored,
        cache: cache,
        peerKey: 'peer-a',
      );
      expect(api.requestedIfNoneMatch.last, 'hash-v1');
      expect(after304.version, 'hash-v1');
      expect(after304.sampleSync('p1-thumb'), isNotNull);

      // 旧网关返回 200 但内容哈希相同时，同样复用原内存图片。
      final sameHashApi = _FakeLocalApi(
        handler: (_) async => CatalogResponse(
          notModified: false,
          version: 'hash-v1',
          models: modelList,
          showcase: showcaseV1,
        ),
      );
      final afterSameHash = await ModelCatalog.load(
        sameHashApi,
        existing: after304,
        cache: cache,
        peerKey: 'peer-a',
      );
      expect(afterSameHash.sampleSync('p1-thumb'), isNotNull);

      // 过期清理：写入一个未引用资源后更新目录，确认过期文件被删、仍引用文件保留。
      await cache.writeSample('stale-thumb', _testPng);
      final staleFile = File('${tempDir.path}/samples/stale-thumb');
      final liveFile = File('${tempDir.path}/samples/p1-thumb');
      expect(staleFile.existsSync(), isTrue);
      expect(liveFile.existsSync(), isTrue);

      final v2Api = _FakeLocalApi(
        handler: (_) async => CatalogResponse(
          notModified: false,
          version: 'hash-v2',
          models: modelList,
          showcase: {
            'm1': _card(
              featured: [null, null, null],
              samples: [_sampleMap('p1', theme: 'portrait')],
              version: 'hash-v2',
            ),
          },
        ),
      );
      await ModelCatalog.load(
        v2Api,
        existing: afterSameHash,
        cache: cache,
        peerKey: 'peer-a',
      );
      await cache.flush();
      expect(staleFile.existsSync(), isFalse);
      expect(liveFile.existsSync(), isTrue);

      // withUpdatedCard 局部更新内存并清空 version。
      final patched = afterSameHash.withUpdatedCard(
        _card(
          featured: [_sampleMap('new-0'), null, null],
          samples: [_sampleMap('p1', theme: 'portrait')],
          version: 'card-v2',
        ),
      );
      expect(patched.version, isEmpty);
      expect(patched.showcase['m1']?['version'], 'card-v2');
      expect(patched.sampleSync('p1-thumb'), isNotNull);
      await cache.flush();
      final offline = await ModelCatalog.fromCache(cache, 'peer-a');
      expect(offline!.version, isEmpty);
      expect(offline.showcase['m1']?['version'], 'card-v2');
    });
  });

  group('展厅卡片严格按每页 3 张翻页', () {
    for (final count in [1, 2, 3, 4, 6, 7]) {
      testWidgets('$count 张展图分页正确、不重复、仅多页时显示指示器', (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.reset);
        SharedPreferences.setMockInitialValues({});

        final samples = [
          for (var i = 0; i < count && i < 3; i++)
            _sampleMap('f$i', theme: ShowroomModel.sceneThemes[i]),
        ];
        final featured = <Map?>[
          for (var i = 0; i < count; i++) _sampleMap('f$i'),
        ];

        final container = ProviderContainer(
          overrides: [
            localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
            generationHistoryStorageServiceProvider.overrideWithValue(
              _WorkStorage(),
            ),
            localGenerationProvider.overrideWith(_ShowroomTestPc.new),
            imageGenerationNotifierProvider.overrideWith(_EmptyHistory.new),
          ],
        );
        addTearDown(container.dispose);
        final pc = container.read(localGenerationProvider) as _ShowroomTestPc;
        pc.setCard(_card(featured: featured, samples: samples));
        for (var i = 0; i < count; i++) {
          pc.seedSample('f$i-thumb', _testPng);
          pc.seedSample('f$i', _testPng);
        }

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              locale: const Locale('zh'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(body: ModelSwitcher(openChat: () {})),
            ),
          ),
        );
        await tester.tap(find.byType(ModelSwitcher));
        await tester.pumpAndSettle();

        final expectedPages = (count / 3).ceil();
        if (expectedPages == 1) {
          expect(find.byType(PageView), findsNothing);
          expect(
            find.byKey(const ValueKey('showroom.pageIndicator')),
            findsNothing,
          );
          expect(_visibleThumbResources(tester), [
            for (var i = 0; i < count; i++) 'f$i-thumb',
          ]);
        } else {
          expect(find.byType(PageView), findsOneWidget);
          expect(
            find.byKey(const ValueKey('showroom.pageIndicator')),
            findsOneWidget,
          );
          expect(_visibleThumbResources(tester), [
            'f0-thumb',
            'f1-thumb',
            'f2-thumb',
          ]);

          for (var p = 1; p < expectedPages; p++) {
            await tester.drag(find.byType(PageView), const Offset(-360, 0));
            await tester.pumpAndSettle();
            final start = p * 3;
            final end = (start + 3).clamp(0, count);
            expect(_visibleThumbResources(tester), [
              for (var i = start; i < end; i++) 'f$i-thumb',
            ]);
          }

          // 点击最后一页首张图，验证进入大图预览时是真实全局索引。
          final lastPageStart = (expectedPages - 1) * 3;
          await tester.tap(
            find
                .byWidgetPredicate(
                  (w) =>
                      w is ShowroomSample &&
                      w.resource == 'f$lastPageStart-thumb',
                )
                .hitTestable(),
          );
          await tester.pumpAndSettle();
          expect(find.text('${lastPageStart + 1} / $count'), findsOneWidget);
        }
      });
    }
  });

  testWidgets('ShowroomSample 命中内存缓存时同步渲染，无占位闪烁', (tester) async {
    final container = ProviderContainer(
      overrides: [localGenerationProvider.overrideWith(_ShowroomTestPc.new)],
    );
    addTearDown(container.dispose);
    final pc = container.read(localGenerationProvider) as _ShowroomTestPc;
    pc.seedSample('cached-thumb', _testPng);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: ShowroomSample('cached-thumb')),
        ),
      ),
    );
    // 首帧不 pumpAndSettle，直接断言同步渲染 Image.memory，无 FutureBuilder / 占位图标。
    expect(find.byType(Image), findsOneWidget);
    expect(find.byType(FutureBuilder<Uint8List>), findsNothing);
    expect(find.byIcon(Icons.image_outlined), findsNothing);
    expect(pc.networkFetches, 0);
  });

  testWidgets('一体化「展图与作品」页：追加/排序/移至场景/移出/恢复/400兼容/320px不溢出', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 740);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});

    late final Completer<int> rejectedSlots;
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        generationHistoryStorageServiceProvider.overrideWithValue(
          _WorkStorage(),
        ),
        localGenerationProvider.overrideWith(
          (ref) => _ShowroomTestPc(
            ref,
            onSync: (snapshot, slots) async {
              if (slots.length > 3) {
                rejectedSlots.complete(slots.length);
                throw DioException(
                  requestOptions: RequestOptions(path: '/showcase'),
                  response: Response(
                    requestOptions: RequestOptions(path: '/showcase'),
                    statusCode: 400,
                  ),
                );
              }
              return true;
            },
          ),
        ),
        imageGenerationNotifierProvider.overrideWith(_EmptyHistory.new),
      ],
    );
    addTearDown(container.dispose);
    final pc = container.read(localGenerationProvider) as _ShowroomTestPc;
    pc.setCard(
      _card(
        featured: [null, null, null],
        samples: [
          _sampleMap('p1', theme: 'portrait'),
          _sampleMap('l1', theme: 'landscape'),
          _sampleMap('c1', theme: 'city'),
        ],
      ),
    );
    for (final id in ['p1-thumb', 'l1-thumb', 'c1-thumb']) {
      pc.seedSample(id, _testPng);
    }
    final w1 = _work('w1');
    final w2 = _work('w2');
    final model = ShowroomModel(
      'm1',
      'Test Model',
      pc.showcase('m1'),
      pc.models,
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => openShowroomWorkspace(
                  context,
                  model: model,
                  works: [w1, w2],
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // 320px 窄宽无溢出，前 3 场景位展示特殊角标与默认/封面标记。
    expect(tester.takeException(), isNull);
    expect(find.text('1 · 人像'), findsOneWidget);
    expect(find.text('2 · 风景'), findsOneWidget);
    expect(find.text('3 · 城市'), findsOneWidget);
    expect(find.text('封面'), findsOneWidget);
    expect(find.text('默认'), findsNWidgets(3));

    // 追加两张作品到自由展图区第 4、5 位。
    final addButtons = find.text('展图');
    expect(addButtons, findsNWidgets(2));
    await tester.tap(addButtons.first);
    await tester.pumpAndSettle();
    expect(find.text('展图 4'), findsOneWidget);

    await tester.tap(find.text('展图').first);
    await tester.pumpAndSettle();
    expect(find.text('展图 5'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 选中第 5 位（w2）并前移。
    expect(find.text('前移'), findsOneWidget);
    await tester.tap(find.text('前移'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('display.slot.3')), findsOneWidget);

    // 移至场景 -> 2 · 风景。
    await tester.tap(find.text('移至场景').hitTestable());
    await tester.pumpAndSettle();
    await tester.tap(find.text('2 · 风景').last);
    await tester.pumpAndSettle();
    expect(find.text('默认'), findsNWidgets(2));

    // 此时选中在场景 2，未在该槽位的作品按钮变为「替换」；当前队列仍有 4 位，模拟旧网关 400 拒绝并验证友好提示。
    expect(find.text('替换'), findsOneWidget);
    expect(find.text('展图 4'), findsOneWidget);
    await tester.runAsync(() async {
      rejectedSlots = Completer<int>();
      await tester.tap(find.text('同步到电脑'));
      expect(await rejectedSlots.future.timeout(const Duration(seconds: 3)), 4);
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('仅支持 3 张展图'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 移出第 4 位后列表恢复为 3 位。
    final slot3 = find.byKey(const ValueKey('display.slot.3'));
    await tester.ensureVisible(slot3);
    await tester.pumpAndSettle();
    await tester.tap(slot3);
    await tester.pumpAndSettle();
    await tester.tap(find.text('移出').first);
    await tester.pumpAndSettle();
    expect(find.text('展图 4'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
