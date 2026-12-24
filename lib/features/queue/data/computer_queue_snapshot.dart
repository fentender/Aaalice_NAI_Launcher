import 'dart:typed_data';
import 'models/queue/replication_task_snapshot_blobs.dart';
import '../storage/replication_queue_blob_store.dart';
import '../../generation/data/models/image/image_params.dart';
import '../../generation/providers/generation/local_generation_controller.dart';
import '../../generation/providers/generation/image_workflow_models.dart';
import '../../generation/providers/generation/local_workflow_draft.dart';
import '../../generation/data/datasources/remote/local_composition.dart';

Map? queuedComputerSnapshot(Map<String, dynamic>? snapshot) {
  if (snapshot == null) return null;
  final computer = snapshot['computer'];
  if (computer is! Map ||
      computer['target'] is! String ||
      computer['workflow'] is! String ||
      computer['inputs'] is! Map ||
      computer['outputs'] is! List ||
      snapshot[SnapshotBlobSlots.computerMedia] is! List) {
    return null;
  }
  return computer;
}

extension ComputerQueueSnapshot on LocalGenerationController {
  Map<String, dynamic> prepareQueuedCanvas(
    ImageWorkflowState workflow,
    ImageParams params,
  ) {
    if (!connected) throw const FormatException('电脑未连接');
    final request = prepareCanvas(workflow, params);
    final draft = canvasDraft(canvasOperation(workflow, params))!;
    return encodeComputerQueueSnapshot(
      request,
      target,
      ImageParams(
        prompt: params.prompt,
        negativePrompt: params.negativePrompt,
      ).toJson(),
      draft.model.canvas?.bindings,
    );
  }
}

Map<String, dynamic> encodeComputerQueueSnapshot(
  LocalWorkflowRequest request,
  String target,
  Map<String, dynamic> params,
  Map<String, String>? canvasBindings,
) {
  final media = <Map<String, Object?>>[];
  Object? encode(Object? value) {
    if (value is Uint8List) {
      final index = media.length;
      media.add({SnapshotBlobSlots.computerBytes: PendingSnapshotBlob(value)});
      return {'media': index};
    }
    return switch (value) {
      final List values => values.map(encode).toList(),
      final Map values => values.map(
        (key, item) => MapEntry(key, encode(item)),
      ),
      _ => value,
    };
  }

  return {
    'schemaVersion': 2,
    'params': params,
    'computer': {
      'target': target,
      'workflow': request.workflow,
      if (request.version case final version?)
        'version': {
          'model': version.model,
          'operation': version.operation,
          'revision': version.revision,
        },
      if (!request.conditions.isEmpty)
        'conditions': encode(request.conditions.toJson()),
      if (request.strictMask) 'strictMask': true,
      'inputs': request.inputs.map((id, value) => MapEntry(id, encode(value))),
      'outputs': request.outputs,
      'promptField': canvasBindings?['prompt'],
      'negativeField': canvasBindings?['negative_prompt'],
    },
    SnapshotBlobSlots.computerMedia: media,
  };
}

Future<LocalWorkflowRequest> decodeComputerQueueSnapshot(
  Map<String, dynamic> snapshot,
  ReplicationQueueBlobStore store,
) async {
  final computer = queuedComputerSnapshot(snapshot);
  if (computer == null) {
    throw const FormatException('队列任务缺少电脑工作流快照');
  }
  final refs = [
    for (final item in snapshot[SnapshotBlobSlots.computerMedia] as List)
      QueueBlobRef.parse((item as Map)[SnapshotBlobSlots.computerBytes]),
  ];
  final media = await store.read(refs);
  Object? decode(Object? value) => switch (value) {
    final List values => values.map(decode).toList(),
    {'media': final int index} when index >= 0 && index < media.length =>
      media[index],
    {'media': int()} => throw const FormatException('队列任务缺少电脑生成素材'),
    final Map values => values.map((key, item) => MapEntry(key, decode(item))),
    _ => value,
  };
  final version = computer['version'] as Map?;
  return LocalWorkflowRequest(
    workflow: computer['workflow'] as String,
    strictMask: computer['strictMask'] == true,
    inputs: Map<String, dynamic>.from(
      computer['inputs'] as Map,
    ).map((key, value) => MapEntry(key, decode(value))),
    outputs: List<String>.from(computer['outputs'] as List),
    version: version == null
        ? null
        : (
            model: version['model'] as String,
            operation: version['operation'] as String,
            revision: version['revision'] as String,
          ),
    conditions: LocalConditions.fromJson(
      decode(computer['conditions']) as Map? ?? const {},
    ),
  );
}
