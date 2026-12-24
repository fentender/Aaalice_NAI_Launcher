import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:nai_launcher/features/queue/storage/queue_state_storage.dart';
import 'package:nai_launcher/features/queue/storage/replication_queue_storage.dart';
import 'package:nai_launcher/features/generation/data/models/image/image_params.dart';
import 'package:nai_launcher/features/queue/data/models/queue/replication_task.dart';
import 'package:nai_launcher/features/generation/providers/image_generation_provider.dart';
import 'package:nai_launcher/features/settings/providers/notification_settings_provider.dart';
import 'package:nai_launcher/features/queue/providers/queue_execution_provider.dart';
import 'package:nai_launcher/features/queue/providers/replication_queue_provider.dart';

ProviderContainer buildControlledQueueContainer(
  List<ReplicationTask> tasks, {
  List<Override> extraOverrides = const [],
}) => ProviderContainer(
  overrides: [
    ...memoryQueueStorageOverrides(),
    notificationSettingsNotifierProvider.overrideWith(
      DisabledNotificationSettingsNotifier.new,
    ),
    replicationQueueNotifierProvider.overrideWith(
      () => TestReplicationQueueNotifier(tasks),
    ),
    queueExecutionNotifierProvider.overrideWith(TestQueueExecutionNotifier.new),
    generationParamsNotifierProvider.overrideWith(
      QueueTestGenerationParamsNotifier.new,
    ),
    ...extraOverrides,
  ],
);

List<Override> memoryQueueStorageOverrides() => [
  replicationQueueStorageProvider.overrideWithValue(
    MemoryReplicationQueueStorage(),
  ),
  queueStateStorageProvider.overrideWithValue(MemoryQueueStateStorage()),
];

class DisabledNotificationSettingsNotifier
    extends NotificationSettingsNotifier {
  @override
  NotificationSettings build() =>
      const NotificationSettings(soundEnabled: false);
}

class TestReplicationQueueNotifier extends ReplicationQueueNotifier {
  TestReplicationQueueNotifier(this.tasks);

  final List<ReplicationTask> tasks;

  @override
  ReplicationQueueState build() {
    super.build();
    return ReplicationQueueState(tasks: tasks);
  }

  void replaceTaskForTest(ReplicationTask task) {
    state = state.copyWith(
      tasks: [
        for (final queued in state.tasks) queued.id == task.id ? task : queued,
      ],
    );
  }
}

class TestQueueExecutionNotifier extends QueueExecutionNotifier {
  @override
  QueueExecutionState build() {
    super.build();
    return const QueueExecutionState();
  }
}

class QueueTestGenerationParamsNotifier extends GenerationParamsNotifier {
  @override
  ImageParams build() => const ImageParams();

  @override
  void updatePrompt(String prompt) {
    state = state.copyWith(prompt: prompt);
  }

  @override
  void updateNegativePrompt(String negativePrompt) {
    state = state.copyWith(negativePrompt: negativePrompt);
  }

  @override
  Future<void> saveGenerationState() async {}
}

// 与真实生成层同序：同步置忙 → 登录检查 → 冷却开始计时 → 准备（可挂起）→ 进入 generating，
// 并像真实实现一样返回这次调用自己的结局
class MemoryReplicationQueueStorage extends ReplicationQueueStorage {
  @override
  List<ReplicationTask> load() => const [];

  @override
  Future<void> save(List<ReplicationTask> tasks) async {}

  @override
  Future<void> clear() async {}
}

class MemoryQueueStateStorage extends QueueStateStorage {
  @override
  QueueExecutionStateData loadExecutionState() =>
      const QueueExecutionStateData();

  @override
  Future<void> saveExecutionState(QueueExecutionStateData state) async {}

  @override
  List<ReplicationTask> loadFailedTasks() => const [];

  @override
  Future<void> saveFailedTasks(List<ReplicationTask> tasks) async {}
}
