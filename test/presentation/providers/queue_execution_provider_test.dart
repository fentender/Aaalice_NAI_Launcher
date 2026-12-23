import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nai_launcher/core/storage/secure_storage_service.dart';
import 'package:nai_launcher/features/generation/data/models/image/image_params.dart'
    show ImageParams;
import 'package:nai_launcher/features/generation/providers/generation/local_generation_controller.dart';
import 'package:nai_launcher/features/generation/providers/image_generation_provider.dart';
import 'package:nai_launcher/features/queue/data/models/queue/replication_task.dart';
import 'package:nai_launcher/features/queue/data/models/queue/replication_task_status.dart';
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
  for (final operation in ['resume', 'unknown', 'forget']) {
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
      final task = ReplicationTask.create(prompt: 'pending');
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
        TestImageGenerationNotifier(),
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
      expect(computer.hasJob, isFalse);
      expect(saved.containsKey('theworld.pendingJob'), isFalse);
      final queue = container.read(replicationQueueNotifierProvider);
      expect(queue.tasks, isEmpty);
      expect(queue.failedTasks.map((task) => task.id), [
        if (operation != 'resume') task.id,
      ]);
    });
  }

  test('非电脑任务启动队列时返回 channelMismatch', () async {
    final task = ReplicationTask.create(prompt: 'legacy');
    final container = buildControlledQueueContainer(
      [task],
      TestImageGenerationNotifier(),
    );
    addTearDown(container.dispose);

    final result = await container
        .read(queueExecutionNotifierProvider.notifier)
        .startQueue();

    expect(result, QueueStartResult.channelMismatch);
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

  group('生成在准备阶段就结束的队列提交', () {
    for (final stale in ['取消', '成功']) {
      test('上一次以$stale结束后在准备阶段被取消，与运行中被取消一样停止队列', () {
        driveQueueRun(
          (async) {
            final run = QueueRun(
              async,
              prompts: ['first', 'second'],
              localStorage: queueRetries(3),
              autoStart: false,
            );
            unawaited(
              run.generation.generate(const ImageParams(prompt: 'manual')),
            );
            run.flush();
            if (stale == '取消') {
              run.generation.emitCancelled(0);
            } else {
              run.generation.complete(0);
            }
            run.generation.settle(0);
            run.flush();
            run.generation.endNextPreparation = () {
              run.generation.cancel();
              return null;
            };
            run.execution.startQueue();
            run.flush();
            return run;
          },
          (run) {
            expect(run.state.status, QueueExecutionStatus.idle);
            expect(
              run.container
                  .read(replicationQueueNotifierProvider)
                  .tasks
                  .first
                  .status,
              ReplicationTaskStatus.pending,
            );
            run.elapse(const Duration(seconds: 2));
            expect(run.started, ['manual']);
          },
        );
      });
    }
  });

  group('执行引擎的当前任务锁定', () {
    T? settled<T>(QueueRun run, Future<T> future) {
      T? value;
      future.then((result) => value = result);
      run.flush();
      return value;
    }

    QueueRun submittedButPreparing(FakeAsync async) {
      final run = QueueRun(
        async,
        prompts: ['first', 'second', 'third'],
        autoStart: false,
      );
      run.generation.preparationGate = Completer<void>();
      run.execution.startQueue();
      run.flush();
      return run;
    }

    test('停止后当前任务解锁', () {
      driveQueueRun(submittedButPreparing, (run) {
        run.execution.stopExecution();
        run.flush();
        expect(settled(run, run.queue.remove(run.tasks[0].id)), isTrue);
        run.generation.preparationGate!.complete();
        run.flush();
      });
    });
  });
}
