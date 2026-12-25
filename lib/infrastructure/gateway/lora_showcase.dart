import 'dart:convert';
import 'dart:typed_data';

import 'local_composition.dart';

/// 电脑维护的展示资料。展示版本用于写入检查，权重版本用于核对样例。
final class LoraProfile {
  LoraProfile({
    required this.resourceId,
    required this.resourceVersion,
    required this.version,
    required this.displayName,
    this.description,
    List<String> categories = const [],
    List<String> tags = const [],
    this.coverId,
    List<LoraSample> samples = const [],
  }) : categories = List.unmodifiable(categories),
       tags = List.unmodifiable(tags),
       samples = List.unmodifiable(samples);

  LoraProfile.fromJson(Map data)
    : this(
        resourceId: data['resource_id'] as String,
        resourceVersion: data['resource_version'] as String,
        version: data['version'] as String,
        displayName: data['display_name'] as String,
        description: data['description'] as String?,
        categories: (data['categories'] as List).cast<String>(),
        tags: (data['tags'] as List).cast<String>(),
        coverId: data['cover_id'] as String?,
        samples: (data['samples'] as List)
            .cast<Map>()
            .map(LoraSample.fromJson)
            .toList(),
      );

  final String resourceId, resourceVersion, version, displayName;
  final String? description, coverId;
  final List<String> categories, tags;
  final List<LoraSample> samples;

  Map<String, Object?> _metadata() => {
    'resource_id': resourceId,
    'resource_version': resourceVersion,
    'version': version,
    'display_name': displayName,
    'description': description,
    'categories': categories,
    'tags': tags,
    'cover_id': coverId,
  };

  Map<String, Object?> toJson() => {
    ..._metadata(),
    'samples': samples.map((sample) => sample.toJson()).toList(),
  };

  Map<String, Object?> toUpdateJson(List<LoraSampleEdit> samples) => {
    ..._metadata(),
    'samples': samples.map((sample) => sample.toJson()).toList(),
  };
}

final class LoraSample {
  LoraSample.fromJson(Map data)
    : id = data['id'] as String,
      image = data['image'] as String,
      thumbnail = data['thumbnail'] as String,
      resourceVersion = data['resource_version'] as String,
      x = (data['x'] as num).toDouble(),
      y = (data['y'] as num).toDouble(),
      attribution = data['attribution'] == null
          ? null
          : LoraSampleAttribution.fromJson(data['attribution'] as Map);

  final String id, image, thumbnail, resourceVersion;
  final double x, y;
  final LoraSampleAttribution? attribution;

  Map<String, Object> toJson() => {
    'id': id,
    'image': image,
    'thumbnail': thumbnail,
    'resource_version': resourceVersion,
    'x': x,
    'y': y,
    if (attribution case final origin?) 'attribution': origin.toJson(),
  };
}

/// 已核实的实际生成组合，仅用于展示出处。
final class LoraSampleAttribution {
  LoraSampleAttribution.fromJson(Map data)
    : modelId = data['model_id'] as String,
      operation = data['operation'] as String,
      baseResources = List.unmodifiable(
        (data['base_resources'] as List).cast<Map>().map(
          (item) => (
            id: item['resource_id'] as String,
            version: item['resource_version'] as String,
          ),
        ),
      ),
      loras = List.unmodifiable(
        (data['loras'] as List).cast<Map>().map(LocalLora.fromJson),
      );

  final String modelId, operation;
  final List<({String id, String version})> baseResources;
  final List<LocalLora> loras;

  Map<String, Object> toJson() => {
    'model_id': modelId,
    'operation': operation,
    'base_resources': [
      for (final resource in baseResources)
        {'resource_id': resource.id, 'resource_version': resource.version},
    ],
    'loras': loras.map((lora) => lora.toJson()).toList(),
  };
}

/// 已有样例只需 ID 与焦点，新样例传入一张图片和可选的成图证明。
final class LoraSampleEdit {
  const LoraSampleEdit({
    required this.id,
    this.x = 0,
    this.y = 0,
    this.bytes,
    this.imageProofs = const [],
  });

  final String id;
  final double x, y;
  final Uint8List? bytes;
  final List<String> imageProofs;

  Map<String, Object> toJson() => {
    'id': id,
    'x': x,
    'y': y,
    if (bytes case final data?) ...{
      'data': base64Encode(data),
      if (imageProofs.isNotEmpty) 'image_proofs': imageProofs,
    },
  };
}
