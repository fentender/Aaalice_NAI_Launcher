import 'dart:typed_data';
import 'models/queue/replication_task_snapshot_blobs.dart';
import '../storage/replication_queue_blob_store.dart';
import '../../generation/providers/generation/local_workflow_draft.dart';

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

Map<String, dynamic> encodeComputerQueueSnapshot(
  LocalWorkflowRequest request,
  String target,
  Map<String, dynamic> params,
  Map<String, String>? canvasBindings,
) {
  final media = <Map<String, Object?>>[];
  final mediaIndices = Map<Uint8List, int>.identity();
  Object? encode(Object? value) {
    if (value is Uint8List) {
      final index = mediaIndices.putIfAbsent(value, () {
        media.add({
          SnapshotBlobSlots.computerBytes: PendingSnapshotBlob(
            Uint8List.fromList(value).asUnmodifiableView(),
          ),
        });
        return media.length - 1;
      });
      return {'media': index};
    }
    return switch (value) {
      final List values => List<Object?>.unmodifiable(values.map(encode)),
      final Map<String, dynamic> object => Map<String, Object?>.unmodifiable(
        object.map((key, child) => MapEntry(key, encode(child))),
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
      if (request.strictMask) 'strictMask': true,
      'inputs': request.inputs.map((id, value) => MapEntry(id, encode(value))),
      'outputs': List<String>.unmodifiable(request.outputs),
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
      if (item case {SnapshotBlobSlots.computerBytes: final Object ref})
        QueueBlobRef.parse(ref)
      else
        throw const FormatException('无效的队列图片引用'),
  ];
  final media = await store.read(refs);
  Object? decode(Object? value) => switch (value) {
    final List values => values.map(decode).toList(),
    {'media': final int index} when index >= 0 && index < media.length =>
      media[index],
    {'media': _} => throw const FormatException('无效的队列图片编号'),
    _ => value,
  };
  final inputs = computer['inputs'] as Map;
  final outputs = computer['outputs'] as List;
  if (inputs.keys.any((key) => key is! String) ||
      outputs.any((output) => output is! String)) {
    throw const FormatException('无效的队列工作流字段');
  }
  return (
    workflow: computer['workflow'] as String,
    strictMask: computer['strictMask'] == true,
    inputs: Map<String, dynamic>.from(
      inputs,
    ).map((key, value) => MapEntry(key, decode(value))),
    outputs: List<String>.from(outputs),
  );
}
