import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nai_launcher/infrastructure/storage/secure_storage_service.dart';
import 'package:nai_launcher/features/generation/providers/generation/local_generation_controller.dart';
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

void main() {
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

  test('法典队列任务显式应用负向提示词', () {
    final task = ReplicationTask.create(
      prompt: 'queued prompt',
      negativePrompt: 'lowres, bad hands',
      applyNegativePrompt: true,
    );
    final container = buildContainer(task);
    addTearDown(container.dispose);

    container.read(queueExecutionNotifierProvider.notifier).prepareNextTask();

    expect(
      container.read(generationParamsNotifierProvider).negativePrompt,
      'lowres, bad hands',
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
