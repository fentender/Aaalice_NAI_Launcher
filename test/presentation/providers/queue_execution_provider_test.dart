import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nai_launcher/infrastructure/storage/secure_storage_service.dart';
import 'package:nai_launcher/infrastructure/gateway/local_image_api.dart';
import 'package:nai_launcher/features/generation/providers/generation/local_generation_controller.dart';
import 'package:nai_launcher/features/generation/providers/generation/local_workflow_draft.dart';
import 'package:nai_launcher/features/generation/providers/generation/computer_agent_jobs.dart';
import 'package:nai_launcher/features/generation/providers/image_generation_provider.dart';
import 'package:nai_launcher/features/queue/data/models/queue/replication_task.dart';
import 'package:nai_launcher/features/queue/providers/queue_execution_provider.dart';
import 'package:nai_launcher/features/queue/providers/replication_queue_provider.dart';
import 'package:nai_launcher/features/queue/storage/queue_state_storage.dart';
import 'package:nai_launcher/features/queue/storage/replication_queue_blob_store_provider.dart';
import 'package:nai_launcher/features/queue/storage/replication_queue_storage.dart';
import 'package:nai_launcher/features/settings/providers/notification_settings_provider.dart';

import '../../helpers/memory_queue_blob_store.dart';
import '../../helpers/queue_execution_harness.dart';

class _ComputerStorage extends Mock implements SecureStorageService {}

class _DeliveryRecorder extends ImageGenerationNotifier {
  final batches = <String>[];

  @override
  ImageGenerationState build() => const ImageGenerationState();

  @override
  Future<List<GeneratedImage>> registerBatch(
    List<(Uint8List, LocalGenerationReceipt?)> entries, {
    String? batchId,
    Uint8List? source,
  }) async {
    batches.add(batchId!);
    return [
      GeneratedImage(
        id: batchId,
        bytes: entries.single.$1,
        width: 1,
        height: 1,
      ),
    ];
  }
}

_ComputerStorage _memorySecureStorage([Map<String, String>? initial]) {
  final values = initial ?? <String, String>{};
  final storage = _ComputerStorage();
  when(
    () => storage.read(any()),
  ).thenAnswer((call) async => values[call.positionalArguments.single]);
  when(() => storage.write(any(), any())).thenAnswer((call) async {
    final [key, value] = call.positionalArguments;
    values[key as String] = value as String;
  });
  when(() => storage.delete(any())).thenAnswer((call) async {
    values.remove(call.positionalArguments.single);
  });
  return storage;
}

const _workflow = {
  'id': 'published:txt2img',
  'model_id': 'published',
  'operation': 'txt2img',
  'name': 'published',
  'description': '',
  'composition': {
    'revision': 'v1',
    'model_id': 'published',
    'operation': 'txt2img',
    'family': 'sdxl',
    'references': {'max_count': 0, 'roles': <Object>[]},
    'loras': {'max_count': 0, 'items': <Object>[]},
  },
  'inputs': [
    {
      'id': 'hidden',
      'name': 'Hidden',
      'type': 'integer',
      'display': 'hidden',
      'agent': true,
      'default': 10,
    },
  ],
  'outputs': <Object>[],
};

const _assistantOnlyWorkflow = {
  'id': 'assistant-only:txt2img',
  'model_id': 'assistant-only',
  'operation': 'txt2img',
  'name': 'Assistant only',
  'description': '',
  'composition': {
    'revision': 'v1',
    'model_id': 'assistant-only',
    'operation': 'txt2img',
    'family': 'sdxl',
    'references': {'max_count': 0, 'roles': <Object>[]},
    'loras': {'max_count': 0, 'items': <Object>[]},
  },
  'inputs': [
    {
      'id': 'hidden',
      'name': 'Hidden',
      'type': 'integer',
      'display': 'hidden',
      'agent': true,
      'required': true,
    },
  ],
  'outputs': <Object>[],
};

void main() {
  test('返回同一配对后按原编号跟踪任务和交付，其他配对不能使用候选', () async {
    final root = await Directory.systemTemp.createTemp('computer-pairings-');
    Hive.init(root.path);
    addTearDown(() async {
      if (Hive.isBoxOpen(ComputerAgentJobs.boxName)) {
        await Hive.box<String>(ComputerAgentJobs.boxName).close();
      }
      await root.delete(recursive: true);
    });
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final posted = <String>[];
    final otherPaths = <String>[];
    var downloads = 0;
    server.listen((request) async {
      final response = request.response;
      final isA =
          request.headers.value(HttpHeaders.authorizationHeader) ==
          'Bearer first';
      if (!isA && request.uri.path != '/models') {
        otherPaths.add(request.uri.path);
      }
      response.headers.contentType = ContentType.json;
      if (request.uri.path == '/models') {
        response.write(
          jsonEncode({
            'models': [_workflow],
          }),
        );
      } else if (request.method == 'POST') {
        final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
        posted.add(body['request_id'] as String);
        switch (posted.length) {
          case 1:
            response.write(jsonEncode({'id': 'accepted'}));
          case 2:
            response.statusCode = HttpStatus.serviceUnavailable;
          default:
            response.write(jsonEncode({'id': 'completed'}));
        }
      } else if (request.uri.path == '/tasks/completed') {
        response.write(
          jsonEncode({
            'status': 'completed',
            'outputs': {
              'result': [
                {'type': 'image', 'resource': 'image-a'},
                {'type': 'video', 'resource': 'video-a'},
              ],
            },
          }),
        );
      } else if (request.uri.path.startsWith('/tasks/')) {
        response.write(jsonEncode({'status': 'in_progress'}));
      } else if (request.uri.path == '/images/image-a') {
        downloads++;
        if (downloads == 1) {
          response.statusCode = HttpStatus.serviceUnavailable;
        } else {
          response.headers.contentType = ContentType.binary;
          response.add([1, 2, 3]);
        }
      } else if (request.uri.path == '/images/video-a') {
        response.headers.contentType = ContentType.binary;
        response.add([4, 5, 6]);
      } else {
        response.statusCode = HttpStatus.notFound;
      }
      await response.close();
    });
    final address = 'http://127.0.0.1:${server.port}';
    final storage = _memorySecureStorage({
      'theworld.connection': jsonEncode({
        'address': address,
        'code': 'first',
        'target': 'stored-a',
      }),
    });
    final registrar = _DeliveryRecorder();
    final container = buildControlledQueueContainer(
      [],
      extraOverrides: [
        secureStorageServiceProvider.overrideWithValue(storage),
        imageGenerationNotifierProvider.overrideWith(() => registrar),
      ],
    );
    addTearDown(container.dispose);
    final pc = container.read(localGenerationProvider);
    await pc.connect(address, 'first');
    final first = await pc.agentCatalog();
    expect(first.target, 'stored-a');
    Future<String> submit(
      ({String target, Object connection, List<LocalImageModel> models})
      catalog, [
      Map<String, dynamic> inputs = const {},
    ]) => pc.agentSubmit(
      catalog.models.single,
      inputs,
      expectedTarget: catalog.target,
      expectedConnection: catalog.connection,
      sessionId: 'conversation',
    );
    expect(await submit(first), 'accepted');
    await expectLater(
      submit(first),
      throwsA(isA<UnconfirmedImageSubmission>()),
    );
    final unknown = posted[1];
    expect(await submit(first), 'completed');
    expect((await pc.agentStatus('completed'))['status'], 'completed');
    const selection = ['image-a'];
    const delivery = 'call';
    await pc.rememberAgentDelivery(
      sessionId: 'conversation',
      expectedTarget: first.target,
      deliveryId: delivery,
      resources: selection,
    );
    await expectLater(
      pc.deliverAgentImages(
        selection,
        deliveryId: delivery,
        expectedTarget: first.target,
      ),
      throwsA(isA<DioException>()),
    );

    await pc.connect(address, 'second');
    final other = await pc.agentCatalog();
    expect(other.target, isNot(first.target));
    await expectLater(pc.agentStatus('accepted'), throwsFormatException);
    await expectLater(pc.agentResource('image-a'), throwsFormatException);
    await expectLater(
      submit(other, {
        'media': {'resource': 'video-a'},
      }),
      throwsFormatException,
    );
    await expectLater(
      pc.deliverAgentImages(
        selection,
        deliveryId: delivery,
        expectedTarget: other.target,
      ),
      throwsFormatException,
    );
    expect(
      await pc.findAgentDelivery(
        sessionId: 'conversation',
        expectedTarget: other.target,
        deliveryId: delivery,
      ),
      isNull,
    );
    expect(otherPaths, isEmpty);

    await Hive.box<String>(ComputerAgentJobs.boxName).close();
    await pc.connect(address, 'first');
    final returned = await pc.agentCatalog();
    expect(returned.target, first.target);
    expect(returned.connection, isNot(same(first.connection)));
    expect(
      () => submit(first),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          '已更换电脑连接',
        ),
      ),
    );
    expect((await pc.agentStatus('accepted'))['status'], 'in_progress');
    expect((await pc.agentStatus(unknown))['status'], 'in_progress');
    expect(await pc.agentResource('video-a'), [4, 5, 6]);
    final retry = await pc.findAgentDelivery(
      sessionId: 'conversation',
      expectedTarget: returned.target,
      deliveryId: delivery,
    );
    expect(retry?.resources, selection);
    expect(
      await pc.deliverAgentImages(
        retry!.resources,
        deliveryId: delivery,
        expectedTarget: returned.target,
      ),
      hasLength(1),
    );
    await pc.finishAgentDelivery(
      sessionId: 'conversation',
      expectedTarget: returned.target,
      deliveryId: delivery,
    );
    expect(posted, hasLength(3));
    expect(downloads, 2);
    expect(registrar.batches, hasLength(1));
    await pc.invalidateAgentTarget(other.target);
    expect((await pc.agentStatus('accepted'))['status'], 'in_progress');
    await pc.invalidateAgentTarget(returned.target);
    await expectLater(pc.agentStatus('accepted'), throwsFormatException);
  });

  test('切回原地址也不会发送旧连接的请求，新请求并发只发送一次', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final requests = <String>[];
    final posted = Completer<void>();
    final accept = Completer<void>();
    server.listen((request) async {
      request.response.headers.contentType = ContentType.json;
      final Object result;
      if (request.method == 'POST') {
        final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
        requests.add(body['request_id'] as String);
        posted.complete();
        await accept.future;
        result = {'id': 'job'};
      } else if (request.uri.path == '/models') {
        result = {
          'models': [_workflow, _assistantOnlyWorkflow],
        };
      } else {
        result = {'status': 'completed', 'outputs': {}, 'output_names': {}};
      }
      request.response.write(jsonEncode(result));
      await request.response.close();
    });
    final storage = _memorySecureStorage();
    final container = buildControlledQueueContainer(
      [],
      extraOverrides: [secureStorageServiceProvider.overrideWithValue(storage)],
    );
    addTearDown(container.dispose);
    final pc = container.read(localGenerationProvider);
    final address = 'http://127.0.0.1:${server.port}';
    await pc.connect(address, 'first');
    expect(pc.models.map((model) => model.id), ['published:txt2img']);
    final assistantBinding = pc.captureWorkflow(
      pc.publishedWorkflow('assistant-only:txt2img')!,
    );
    final assistantRequest = pc.prepareGeneration(
      LocalWorkflowRequest(
        workflow: 'assistant-only',
        version: assistantBinding.model.operationVersion,
        strictMask: false,
        inputs: {'hidden': 12},
        outputs: [],
      ),
      workflow: assistantBinding,
      source: GenerationSource.canvas,
    );
    expect(assistantRequest.request.inputs['hidden'], 12);
    expect(
      () =>
          pc.validateManualRequest(assistantRequest.request, assistantBinding),
      throwsFormatException,
    );
    PreparedComputerGeneration prepare() => pc.prepareGeneration(
      LocalWorkflowRequest(
        workflow: 'published',
        version: pc.models.single.operationVersion,
        strictMask: false,
        inputs: {},
        outputs: [],
      ),
      workflow: pc.captureWorkflow(pc.models.single),
      source: GenerationSource.canvas,
    );
    final stale = prepare();
    await pc.connect(address, 'other');
    await pc.connect(address, 'first');
    expect(await pc.submitPrepared(stale), isA<GenerationRejected>());
    expect(requests, isEmpty);

    final legacy = pc.captureQueuedWorkflow(
      pc.target,
      'published',
      version: pc.models.single.operationVersion,
    );
    expect(
      () => pc.validateManualRequest(
        LocalWorkflowRequest(
          workflow: 'published',
          version: legacy.model.operationVersion,
          strictMask: false,
          inputs: {'hidden': 11},
          outputs: [],
        ),
        legacy,
      ),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('hidden'),
        ),
      ),
    );
    expect(
      () =>
          pc.captureQueuedWorkflow(pc.target, 'published', revision: 'retired'),
      throwsFormatException,
    );
    final fresh = prepare();
    final first = pc.submitPrepared(fresh);
    await posted.future;
    expect(await pc.submitPrepared(fresh), isA<GenerationBusy>());
    accept.complete();
    expect(await first, isA<GenerationRunCompleted>());
    expect(await pc.submitPrepared(fresh), isA<GenerationRejected>());
    expect(requests, [fresh.id]);
  });

  test('重启恢复交付、隔离视频并回收已释放会话与失败任务', () async {
    final root = await Directory.systemTemp.createTemp('computer-jobs-');
    Hive.init(root.path);
    addTearDown(() async {
      if (Hive.isBoxOpen(ComputerAgentJobs.boxName)) {
        await Hive.box<String>(ComputerAgentJobs.boxName).close();
      }
      await root.delete(recursive: true);
    });
    final storage = _memorySecureStorage({
      'theworld.agentJobDirectory': jsonEncode({
        'target': 'pc',
        'jobs': ['req-legacy'],
      }),
      'theworld.agentJob.req-legacy': jsonEncode({
        'job': 'legacy-job',
        'confirmed': true,
      }),
      'theworld.agentJobReceipt.pc.legacy-job': 'req-legacy',
    });
    final jobs = ComputerAgentJobs(storage);
    expect((await jobs.find('pc', 'legacy-job'))?.requestId, 'req-legacy');
    expect(await storage.read('theworld.agentJobDirectory'), isNull);
    await jobs.forget('pc', 'req-legacy');
    final session = List.filled(300, 's').join();
    final delivery = jsonEncode([session, List.filled(300, 'c').join()]);
    await jobs.reserve('pc', 'req-image', null, sessionId: session);
    await jobs.accept('pc', 'req-image', 'image-job');
    await jobs.observe('pc', 'req-image', {
      'status': 'completed',
      'outputs': {
        'group': [
          {'type': 'image', 'resource': 'image'},
          {'type': 'video', 'resource': 'video'},
        ],
      },
    });
    expect((await jobs.candidateReceipts('pc', ['image', 'video'])).keys, [
      'image',
    ]);
    await expectLater(
      jobs.rememberDelivery(session, 'pc', 'video', ['video'], {}),
      throwsFormatException,
    );
    await jobs.rememberDelivery(
      session,
      'pc',
      delivery,
      ['image'],
      {'taskId': 'image-job'},
    );
    await jobs.reserve('pc', 'req-unknown', null, sessionId: session);
    for (var index = 0; index < 40; index++) {
      final alias = 'failed-$index';
      await jobs.reserve('pc', alias, null, sessionId: session);
      await jobs.observe('pc', alias, {
        'status': index.isEven ? 'failed' : 'cancelled',
      });
      expect(await jobs.find('pc', alias), isNull);
    }
    await Hive.box<String>(ComputerAgentJobs.boxName).close();
    await expectLater(
      ComputerAgentJobs(_memorySecureStorage()).find('pc', 'image-job'),
      throwsFormatException,
    );
    final restarted = ComputerAgentJobs(storage);
    final retry = await restarted.findDelivery(session, 'pc', delivery);
    expect(retry?.resources, ['image']);
    expect(retry?.metadata['taskId'], 'image-job');
    expect(await restarted.find('pc', 'req-unknown'), isNotNull);
    expect(await restarted.find('other', 'image-job'), isNull);
    await restarted.finishDelivery(session, 'pc', delivery);
    expect(await restarted.findDelivery(session, 'pc', delivery), isNull);
    await expectLater(
      restarted.rememberDelivery(session, 'pc', delivery, ['image'], {}),
      throwsFormatException,
    );
    await restarted.forgetSession(session);
    expect(await restarted.findDelivery(session, 'pc', delivery), isNull);
    expect(await restarted.find('pc', 'image-job'), isNull);
    expect(await restarted.find('pc', 'req-unknown'), isNotNull);
    await restarted.observe('pc', 'req-unknown', {'status': 'completed'});
    expect(await restarted.find('pc', 'req-unknown'), isNull);

    for (final finishLast in [false, true]) {
      await restarted.reserve('pc', 'shared-job', null, sessionId: 'owner');
      await restarted.observe('pc', 'shared-job', {
        'status': 'completed',
        'outputs': {
          'group': [
            {'type': 'image', 'resource': 'shared-image'},
          ],
        },
      });
      await restarted.rememberDelivery('first', 'pc', 'first-delivery', [
        'shared-image',
      ], {});
      await restarted.rememberDelivery('last', 'pc', 'last-delivery', [
        'shared-image',
      ], {});
      await restarted.forgetSession('owner');
      await restarted.forgetSession('first');
      expect(await restarted.find('pc', 'shared-job'), isNotNull);
      expect((await restarted.candidateReceipts('pc', ['shared-image'])).keys, [
        'shared-image',
      ]);
      if (finishLast) {
        await restarted.finishDelivery('last', 'pc', 'last-delivery');
      } else {
        await restarted.forgetSession('last');
      }
      expect(await restarted.find('pc', 'shared-job'), isNull);
      expect(
        await restarted.candidateReceipts('pc', ['shared-image']),
        isEmpty,
      );
      await restarted.forgetSession('last');
    }

    await restarted.reserve('pc', 'req-running', null, sessionId: 'owner');
    await restarted.accept('pc', 'req-running', 'running');
    await restarted.observe('pc', 'req-running', {'status': 'in_progress'});
    await restarted.forgetSession('owner');
    expect(await restarted.find('pc', 'running'), isNotNull);
    await restarted.observe('pc', 'req-running', {'status': 'cancelled'});
    expect(await restarted.find('pc', 'running'), isNull);
    expect(Hive.box<String>(ComputerAgentJobs.boxName).keys, isEmpty);
  });

  for (final operation in [
    'resume',
    'unknown',
    'forget',
    'different computer',
  ]) {
    test('电脑队列恢复按原身份结算，不重发生成请求：$operation', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final paths = <String>[];
      server.listen((request) async {
        paths.add(request.uri.path);
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode(
            request.uri.path == '/models'
                ? {'models': []}
                : {'status': 'completed', 'outputs': {}, 'output_names': {}},
          ),
        );
        await request.response.close();
      });
      final task = computerQueueTask(prompt: 'pending');
      final storage = _ComputerStorage();
      final saved = {
        'theworld.connection': jsonEncode({
          'address': 'http://127.0.0.1:${server.port}',
          'code': 'test',
          'target': 'pc',
        }),
        'theworld.pendingJob': jsonEncode({
          'queue': task.id,
          if (operation != 'unknown') 'job': 'original',
          'target': operation == 'different computer' ? 'original-peer' : 'pc',
        }),
      };
      when(
        () => storage.read(any()),
      ).thenAnswer((call) async => saved[call.positionalArguments.single]);
      when(() => storage.delete(any())).thenAnswer((call) async {
        saved.remove(call.positionalArguments.single);
      });
      final container = buildControlledQueueContainer(
        [task],
        extraOverrides: [
          secureStorageServiceProvider.overrideWithValue(storage),
        ],
      );
      addTearDown(container.dispose);
      final computer = container.read(localGenerationProvider);
      await computer.restore();
      expect(computer.queueTask, task.id);
      await container
          .read(queueExecutionNotifierProvider.notifier)
          .resumeComputer(forget: operation == 'forget');
      expect(paths, ['/models', if (operation == 'resume') '/tasks/original']);
      if (operation == 'different computer') {
        expect(computer.hasJob, isTrue);
        expect(computer.error, '已更换电脑连接');
        expect(saved.containsKey('theworld.pendingJob'), isTrue);
        return;
      }
      expect(computer.hasJob, isFalse);
      expect(saved.containsKey('theworld.pendingJob'), isFalse);
      final queue = container.read(replicationQueueNotifierProvider);
      expect(queue.tasks, isEmpty);
      expect(queue.failedTasks.map((task) => task.id), [
        if (operation != 'resume') task.id,
      ]);
    });
  }

  test('非电脑任务启动队列时返回 missingWorkflow', () async {
    final task = ReplicationTask.create(prompt: 'legacy');
    final container = buildControlledQueueContainer([task]);
    addTearDown(container.dispose);

    final result = await container
        .read(queueExecutionNotifierProvider.notifier)
        .startQueue();

    expect(result, QueueStartResult.missingWorkflow);
    expect(
      container.read(queueExecutionNotifierProvider).status,
      QueueExecutionStatus.idle,
    );
  });

  ProviderContainer buildContainer(ReplicationTask task) {
    return ProviderContainer(
      overrides: [
        replicationQueueStorageProvider.overrideWithValue(
          MemoryReplicationQueueStorage(),
        ),
        queueStateStorageProvider.overrideWithValue(MemoryQueueStateStorage()),
        replicationQueueBlobStoreProvider.overrideWithValue(
          memoryQueueBlobStore(),
        ),
        notificationSettingsNotifierProvider.overrideWith(
          DisabledNotificationSettingsNotifier.new,
        ),
        replicationQueueNotifierProvider.overrideWith(
          () => TestReplicationQueueNotifier([task]),
        ),
        queueExecutionNotifierProvider.overrideWith(
          TestQueueExecutionNotifier.new,
        ),
        generationParamsNotifierProvider.overrideWith(
          QueueTestGenerationParamsNotifier.new,
        ),
      ],
    );
  }

  test('历史任务即使保存了负向提示词也不回写画板', () {
    final task = ReplicationTask.create(
      prompt: 'queued prompt',
      negativePrompt: 'lowres, bad hands',
      applyNegativePrompt: true,
    );
    final container = buildContainer(task);
    addTearDown(container.dispose);

    final draft = container.read(generationParamsNotifierProvider.notifier);
    draft.updatePrompt('current draft');
    draft.updateNegativePrompt('current negative');
    container.read(queueExecutionNotifierProvider.notifier).prepareNextTask();
    expect(
      container.read(generationParamsNotifierProvider).prompt,
      'current draft',
    );
    expect(
      container.read(generationParamsNotifierProvider).negativePrompt,
      'current negative',
    );
  });

  test('停止后当前任务解锁', () async {
    final task = computerQueueTask(prompt: 'first');
    final container = buildContainer(task);
    addTearDown(container.dispose);
    final execution = container.read(queueExecutionNotifierProvider.notifier);
    final queue = container.read(replicationQueueNotifierProvider.notifier);
    execution.prepareNextTask();
    expect(await queue.remove(task.id), isFalse);

    await execution.stopExecution();
    expect(await queue.remove(task.id), isTrue);
  });
}
