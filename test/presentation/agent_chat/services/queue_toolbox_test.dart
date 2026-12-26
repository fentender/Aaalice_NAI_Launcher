import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/features/agent/agent/agent_types.dart';
import 'package:nai_launcher/features/queue/storage/replication_queue_blob_store.dart';
import 'package:nai_launcher/features/queue/storage/replication_queue_blob_store_provider.dart';
import 'package:nai_launcher/features/generation/data/models/image/image_params.dart';
import 'package:nai_launcher/features/queue/data/models/queue/replication_task.dart';
import 'package:nai_launcher/features/queue/data/models/queue/replication_task_status.dart';
import 'package:nai_launcher/features/queue/data/models/queue/replication_task_generation_snapshot.dart';
import 'package:nai_launcher/features/queue/agent_chat/services/queue_toolbox.dart';
import 'package:nai_launcher/features/creation/application/image_workflow_controller.dart';
import 'package:nai_launcher/features/generation/providers/image_generation_provider.dart';
import 'package:nai_launcher/features/queue/providers/queue_execution_provider.dart';
import 'package:nai_launcher/features/queue/providers/replication_queue_provider.dart';

import '../../../helpers/memory_queue_blob_store.dart';

final _refProvider = Provider<Ref>((ref) => ref);
final _blobFiles = MemoryStorageFileSystem();
final _blobStore = memoryQueueBlobStore(_blobFiles);

/// 与入队后状态里的形态一致：图片已落盘，快照只存引用。
Future<Map<String, dynamic>> _stored(
  ImageParams params, {
  int? batchSize,
  QueuedFocusedInpaint? focused,
}) async {
  final interned = await ReplicationTaskGenerationSnapshot.intern([
    await ReplicationTaskGenerationSnapshot.encode(
      params,
      batchSize: batchSize,
      focused: focused,
    ),
  ], _blobStore);
  interned.release();
  return interned.snapshots.single!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Map<String, dynamic> largeSnapshot;

  setUpAll(() async {
    largeSnapshot = await _stored(
      ImageParams(
        prompt: 'large',
        action: ImageGenerationAction.img2img,
        sourceImage: Uint8List(128 * 1024),
      ),
    );
  });

  ReplicationTask largeTask(String prompt) =>
      ReplicationTask.create(prompt: prompt, generationSnapshot: largeSnapshot);

  (ProviderContainer, _SeededQueue, QueueToolbox) build(
    List<ReplicationTask> tasks, {
    int pageImagesPerRequest = 1,
    bool skipApprovals = false,
    ImageWorkflowState pageWorkflow = const ImageWorkflowState(),
  }) {
    final queue = _SeededQueue(tasks);
    final container = ProviderContainer(
      overrides: [
        replicationQueueNotifierProvider.overrideWith(() => queue),
        replicationQueueBlobStoreProvider.overrideWithValue(_blobStore),
        queueExecutionNotifierProvider.overrideWith(_IdleQueueExecution.new),
        imagesPerRequestProvider.overrideWith(
          () => _FixedImagesPerRequest(pageImagesPerRequest),
        ),
        imageWorkflowControllerProvider.overrideWith(
          () => _FixedWorkflow(pageWorkflow),
        ),
      ],
    );
    addTearDown(container.dispose);
    return (
      container,
      queue,
      QueueToolbox(
        container.read(_refProvider),
        QueueControlRuntime(),
        activeSessionId: () => 'queue-test',
        skipApprovals: skipApprovals,
      ),
    );
  }

  Future<Map<String, dynamic>> execute(
    QueueToolbox toolbox,
    String name, [
    Map<String, dynamic> params = const {},
  ]) async {
    final result = await toolbox
        .tools()
        .firstWhere((tool) => tool.name == name)
        .execute(name, params);
    return jsonDecode(
          result.content.whereType<ToolResultTextContent>().single.text,
        )
        as Map<String, dynamic>;
  }

  test(
    'inspection summarizes large snapshots and reports corrupt ones',
    () async {
      final corrupt = Map<String, dynamic>.of(largeSnapshot)
        ..['sourceImage'] = base64Encode(Uint8List(8));
      final (_, _, toolbox) = build([
        largeTask('valid'),
        ReplicationTask.create(prompt: 'corrupt', generationSnapshot: corrupt),
        computerQueueTask(prompt: '电脑工作流'),
      ]);

      final inspected = await execute(toolbox, 'inspect_generation_queue');

      final pending = (inspected['pending'] as List).cast<Map>();
      expect(
        pending[0]['generation_snapshot'],
        allOf(
          containsPair('index_valid', true),
          containsPair('images_verified', false),
          containsPair('action', 'img2img'),
          containsPair('has_source_image', true),
        ),
      );
      expect(pending[1]['generation_snapshot'], {
        'schema_version': 2,
        'index_valid': false,
        'images_verified': false,
        'error': 'FormatException: Invalid queued image reference',
      });
      final computer = pending[2]['generation_snapshot'] as Map;
      expect(computer['model_id'], 'fixture-model');
      expect(computer['operation'], 'txt2img');
      expect(computer['media_count'], 0);
      for (final key in ['model', 'steps', 'target', 'inputs']) {
        expect(computer, isNot(contains(key)));
      }
    },
  );

  test('完全访问准备已有队列时无需用户确认，其他模式仍要求确认', () async {
    for (final skip in [true, false]) {
      final (_, _, toolbox) = build([largeTask('valid')], skipApprovals: skip);
      final prepared = await execute(
        toolbox,
        'prepare_generation_queue_execution',
        {'action': 'resume'},
      );
      expect(prepared['confirmation_required'], !skip);
      final args = {'queue_preparation_id': prepared['queue_preparation_id']};
      final result = await execute(toolbox, 'resume_generation_queue', args);
      // 免确认后仍检查执行器是否暂停，准备记录只可使用一次。
      expect(result['code'], skip ? 'not_paused' : 'confirmation_required');
      if (skip) {
        final retry = await execute(toolbox, 'resume_generation_queue', args);
        expect(retry['code'], 'preparation_not_found');
      }
    }
  });

  test('completed tasks are summarized after their images are gone', () async {
    final files = MemoryStorageFileSystem();
    final store = memoryQueueBlobStore(files);
    final interned = await ReplicationTaskGenerationSnapshot.intern([
      await ReplicationTaskGenerationSnapshot.encode(
        ImageParams(
          prompt: 'done',
          action: ImageGenerationAction.img2img,
          sourceImage: Uint8List(64),
        ),
      ),
    ], store);
    interned.release();
    files.files.clear();
    final done = ReplicationTask.create(
      prompt: 'done',
      generationSnapshot: interned.snapshots.single,
    );
    final queue = _SeededQueue(const [], completed: [done]);
    final container = ProviderContainer(
      overrides: [
        replicationQueueNotifierProvider.overrideWith(() => queue),
        replicationQueueBlobStoreProvider.overrideWithValue(store),
        queueExecutionNotifierProvider.overrideWith(_IdleQueueExecution.new),
      ],
    );
    addTearDown(container.dispose);
    final toolbox = QueueToolbox(
      container.read(_refProvider),
      QueueControlRuntime(),
      activeSessionId: () => 'queue-test',
    );

    final inspected = await execute(toolbox, 'inspect_generation_queue_task', {
      'task_id': done.id,
    });

    expect(
      (inspected['task'] as Map)['generation_snapshot'],
      allOf(
        containsPair('index_valid', true),
        containsPair('has_source_image', true),
      ),
    );
  });

  group('queue preparation does not open image files', () {
    const source = 64;

    Future<(MemoryStorageFileSystem, ReplicationTask)> storedTask(
      String prompt,
    ) async {
      final files = MemoryStorageFileSystem();
      final interned = await ReplicationTaskGenerationSnapshot.intern([
        await ReplicationTaskGenerationSnapshot.encode(
          ImageParams(
            prompt: prompt,
            action: ImageGenerationAction.img2img,
            sourceImage: Uint8List(source),
          ),
        ),
      ], memoryQueueBlobStore(files));
      interned.release();
      return (
        files,
        ReplicationTask.create(
          prompt: prompt,
          generationSnapshot: interned.snapshots.single,
        ),
      );
    }

    (_SeededQueue, QueueToolbox) toolboxFor(
      ReplicationTask task,
      ReplicationQueueBlobStore store,
    ) {
      final queue = _SeededQueue([task]);
      final container = ProviderContainer(
        overrides: [
          replicationQueueNotifierProvider.overrideWith(() => queue),
          replicationQueueBlobStoreProvider.overrideWithValue(store),
          queueExecutionNotifierProvider.overrideWith(_IdleQueueExecution.new),
        ],
      );
      addTearDown(container.dispose);
      return (
        queue,
        QueueToolbox(
          container.read(_refProvider),
          QueueControlRuntime(),
          activeSessionId: () => 'queue-test',
        ),
      );
    }

    test(
      'same-length corrupt images are left untouched by queue preparation',
      () async {
        final (files, task) = await storedTask('corrupt');
        files.files.updateAll(
          (_, bytes) => Uint8List(bytes.length)..fillRange(0, bytes.length, 7),
        );
        final (_, toolbox) = toolboxFor(task, memoryQueueBlobStore(files));

        final prepared = await execute(
          toolbox,
          'prepare_generation_queue_execution',
          {'action': 'start'},
        );

        expect(prepared['ok'], isTrue, reason: '$prepared');
        expect(files.files.values.single, everyElement(7));
      },
    );
  });

  test(
    'confirmation compares active task content, not task instances',
    () async {
      for (final status in [
        ReplicationTaskStatus.running,
        ReplicationTaskStatus.failed,
      ]) {
        final task = largeTask('queued').copyWith(status: status);
        final tasks = [
          task,
          if (status == ReplicationTaskStatus.failed) largeTask('second'),
        ];
        final (_, queue, toolbox) = build(tasks);

        Future<Map<String, dynamic>> prepare() async {
          final prepared = await execute(
            toolbox,
            'prepare_generation_queue_execution',
            {'action': 'resume'},
          );
          expect(prepared['ok'], isTrue, reason: '$status: $prepared');
          expect(prepared['task_count'], tasks.length);
          return prepared;
        }

        Future<String?> resume(Map<String, dynamic> prepared) async =>
            (await execute(toolbox, 'resume_generation_queue', {
                  'queue_preparation_id': prepared['queue_preparation_id'],
                  'confirmed': true,
                }))['code']
                as String?;

        // 指纹核对通过后才调用恢复，空闲的执行器会返回 not_paused。
        expect(await resume(await prepare()), 'not_paused');
        final beforeReload = await prepare();
        queue.replaceTaskForTest(
          ReplicationTask.fromJson(
            jsonDecode(jsonEncode(task.toJson())) as Map<String, dynamic>,
          ),
        );
        expect(await resume(beforeReload), 'not_paused');
        expect(await resume(beforeReload), 'preparation_not_found');

        final beforeEdit = await prepare();
        queue.replaceTaskForTest(
          task.copyWith(
            generationSnapshot: ReplicationTaskGenerationSnapshot.withTaskText(
              largeSnapshot,
              prompt: 'changed',
              negativePrompt: '',
            ),
          ),
        );
        expect(await resume(beforeEdit), 'queue_changed');
      }
    },
  );
}

class _SeededQueue extends ReplicationQueueNotifier {
  _SeededQueue(this.tasks, {this.completed = const []});

  final List<ReplicationTask> tasks;
  final List<ReplicationTask> completed;

  @override
  ReplicationQueueState build() =>
      ReplicationQueueState(tasks: tasks, completedTasks: completed);

  void removeTaskForTest(String taskId) {
    state = state.copyWith(
      tasks: [
        for (final queued in state.tasks)
          if (queued.id != taskId) queued,
      ],
    );
  }

  void replaceTaskForTest(ReplicationTask task) {
    state = state.copyWith(
      tasks: [
        for (final queued in state.tasks) queued.id == task.id ? task : queued,
      ],
    );
  }
}

class _IdleQueueExecution extends QueueExecutionNotifier {
  @override
  QueueExecutionState build() => const QueueExecutionState();
}

class _FixedImagesPerRequest extends ImagesPerRequest {
  _FixedImagesPerRequest(this.value);

  final int value;

  @override
  int build() => value;
}

class _FixedWorkflow extends ImageWorkflowController {
  _FixedWorkflow(this.fixed);

  final ImageWorkflowState fixed;

  @override
  ImageWorkflowState build() => fixed;
}
