import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../agent/agent/resources/agent_chat_resource_reference.dart';
import '../../../agent/agent/resources/agent_chat_resource_reference_codec.dart';
import '../../providers/image_generation_provider.dart';
import '../../providers/generation/local_generation_controller.dart';
import '../../../queue/providers/queue_execution_provider.dart';
import '../../../queue/providers/replication_queue_provider.dart';
import '../../../queue/agent_chat/services/queue_toolbox_serialization.dart';

class GenerationStatusService {
  GenerationStatusService(
    this._ref, {
    required AgentChatResourceReference Function(String imageId)
    generatedImageReference,
  }) : _generatedImageReference = generatedImageReference;
  final Ref _ref;
  final AgentChatResourceReference Function(String imageId)
  _generatedImageReference;
  Map<String, dynamic> statusJson() {
    final gen = _ref.read(imageGenerationNotifierProvider);
    final computer = _ref.read(localGenerationProvider);
    final progress = computer.progress;
    final queue = _ref.read(replicationQueueNotifierProvider);
    final execution = _ref.read(queueExecutionNotifierProvider);
    final storage = queueStorageJson(queue);
    return {
      'generation': {
        'status': computer.phase.name,
        'connected': computer.connected,
        'has_pending_job': computer.hasJob,
        if (computer.error != null) 'error': computer.error,
        if (computer.busy && progress != null)
          'progress': {
            'stage': progress.stage,
            if (progress.step != null) 'step': progress.step,
            if (progress.total != null) 'total': progress.total,
          },
        'assistant_tasks': [
          for (final entry in computer.watching.entries)
            {
              'task_id': entry.key,
              'stage': entry.value.stage,
              if (entry.value.step != null) 'step': entry.value.step,
              if (entry.value.total != null) 'total': entry.value.total,
            },
        ],
        'recent_images': [
          for (final image in gen.history.take(5))
            if (image.filePath != null)
              AgentChatResourceReferenceCodec.encodeJsonMap(
                _generatedImageReference(image.id),
              ),
        ],
      },
      'queue': {
        'storage': storage,
        if (storage['pending'] == 'ready') 'pending': queue.count,
        'completed': queue.completedCount,
        if (storage['failed'] == 'ready') 'failed': queue.failedCount,
        if (storage['execution'] == 'ready') ...{
          'execution': execution.status.name,
          'session_progress': (execution.progress * 100).round(),
        },
      },
    };
  }
}
