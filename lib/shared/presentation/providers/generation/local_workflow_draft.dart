import 'dart:typed_data';

import '../../../data/datasources/remote/local_image_api.dart';
import '../../../data/models/queue/replication_task_snapshot_blobs.dart';
import '../../../core/storage/replication_queue_blob_store.dart';

typedef LocalWorkflowRequest = ({
  bool strictMask,
  String workflow,
  Map<String, dynamic> inputs,
  List<String> outputs,
});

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
    return value is List ? value.map(encode).toList() : value;
  }

  return {
    'schemaVersion': 2,
    'params': params,
    'computer': {
      'target': target,
      'workflow': request.workflow,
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
  final computer = snapshot['computer'] as Map;
  final refs = [
    for (final item in snapshot[SnapshotBlobSlots.computerMedia] as List)
      QueueBlobRef.parse((item as Map)[SnapshotBlobSlots.computerBytes]),
  ];
  final media = await store.read(refs);
  Object? decode(Object? value) => switch (value) {
    final List values => values.map(decode).toList(),
    {'media': final int index} => media[index],
    _ => value,
  };
  return (
    workflow: computer['workflow'] as String,
    strictMask: computer['strictMask'] == true,
    inputs: Map<String, dynamic>.from(
      computer['inputs'] as Map,
    ).map((key, value) => MapEntry(key, decode(value))),
    outputs: List<String>.from(computer['outputs'] as List),
  );
}

/// 保留在画布上编辑的工作流字段，收起参数面板不会丢失草稿。
class LocalWorkflowDraft {
  LocalWorkflowDraft(this.model)
    : fields = List.unmodifiable(
        model.inputs
            .where((field) => field['display'] != 'hidden')
            .map(LocalWorkflowField.new),
      ),
      _outputs = {
        for (final output in model.outputs)
          if (output['default'] == true) output['id'] as String,
      };

  final LocalImageModel model;
  final List<LocalWorkflowField> fields;
  final Set<String> _outputs;
  bool strictMask = false;

  Iterable<LocalWorkflowField> get editableFields {
    final bound = model.canvas?.bindings.values;
    return fields.where((field) => bound == null || !bound.contains(field.id));
  }

  bool includesOutput(String id) => _outputs.contains(id);

  void selectOutput(String id, bool selected) {
    if (selected) {
      _outputs.add(id);
    } else {
      _outputs.remove(id);
    }
  }

  void restore(LocalGenerationReceipt receipt) {
    for (final field in editableFields) {
      final value = receipt.inputs[field.id];
      for (var index = 0; index < field.count; index++) {
        field.setValue(
          index,
          value is List && index < value.length
              ? value[index]
              : field.count == 1
              ? value
              : null,
        );
      }
    }
    _outputs
      ..clear()
      ..addAll(
        receipt.outputs.where(
          (id) => model.outputs.any((output) => output['id'] == id),
        ),
      );
  }

  void setMedia(
    LocalWorkflowField field,
    int index,
    Uint8List? bytes, [
    String? name,
  ]) {
    field.setValue(index, bytes);
    field._files[index] = name;
    for (final mask in fields) {
      if (mask.type == 'mask' && mask.definition['same_size_as'] == field.id) {
        mask.setValue(index, null);
        mask._files.remove(index);
      }
    }
  }

  LocalWorkflowRequest snapshot(Map<String, Object?> canvasValues) {
    if (_outputs.isEmpty) throw const FormatException('缺少工作流输出');
    final inputs = <String, dynamic>{};
    final rolesByField = {
      for (final entry
          in (model.canvas?.bindings ?? const <String, String>{}).entries)
        entry.value: entry.key,
    };
    for (final field in fields) {
      final role = rolesByField[field.id];
      final value = field._submission(
        role == null ? null : [canvasValues[role]],
      );
      if (value != null) inputs[field.id] = value;
    }
    return (
      workflow: model.id,
      strictMask: strictMask,
      inputs: Map.unmodifiable(inputs),
      outputs: List.unmodifiable(_outputs),
    );
  }
}

class LocalWorkflowField {
  LocalWorkflowField(this.definition)
    : _values = List.filled(definition['count'] as int? ?? 1, null);

  final Map<String, dynamic> definition;
  final List<Object?> _values;
  final _files = <int, String?>{};

  String get id => definition['id'] as String;
  String get name => definition['name'] as String;
  String get type => definition['type'] as String;
  int get count => _values.length;
  bool get required => definition['required'] as bool;
  bool get advanced => definition['display'] == 'advanced';

  Object? valueAt(int index) => _values[index];
  String? filenameAt(int index) => _files[index];
  void setValue(int index, Object? value) => _values[index] = value;

  Object? defaultAt(int index) {
    final initial = definition['default'];
    return initial is List ? initial[index] : initial;
  }

  Object? _submission(List<Object?>? boundValues) {
    final values = boundValues ?? _values;
    if (!required &&
        values.every((value) => value == null) &&
        (definition['default'] == null ||
            type == 'image' ||
            type == 'mask' ||
            type == 'video')) {
      return null;
    }
    final items = <Object>[];
    for (var i = 0; i < values.length; i++) {
      final value = values[i] ?? defaultAt(i);
      final item = switch (type) {
        'boolean' => value ?? false,
        'integer' => int.tryParse(value.toString()),
        'number' => double.tryParse(value.toString()),
        'image' || 'mask' || 'video' => value is Uint8List ? value : null,
        _ => value,
      };
      if (item == null ||
          (item is String && required && item.trim().isEmpty) ||
          (item is num && !item.isFinite)) {
        throw FormatException(name);
      }
      items.add(item);
    }
    return count == 1 ? items.single : items;
  }
}
