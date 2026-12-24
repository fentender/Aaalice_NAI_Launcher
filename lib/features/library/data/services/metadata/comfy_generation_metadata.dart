import 'dart:convert';
import 'dart:typed_data';

import '../../../../../infrastructure/gateway/local_image_api.dart';
import '../../models/gallery/nai_image_metadata.dart';
import 'image_metadata_container_codec.dart';
import 'local_generation_metadata.dart';

/// 网关回执、直连结果和原生执行图都投影到图库使用的同一组字段。
abstract final class ComfyGenerationMetadata {
  static const directKey = 'TheWorld-ComfyUI';

  static ({String? positive, String? negative}) boundPrompts(
    LocalGenerationReceipt receipt,
  ) {
    final bindings = receipt.canvas?.bindings;
    String? text(String role) {
      final value = receipt.inputs[bindings?[role]];
      return value is String ? value : null;
    }

    return (positive: text('prompt'), negative: text('negative_prompt'));
  }

  static NaiImageMetadata fromReceipt(LocalGenerationReceipt receipt) {
    final inputs = receipt.inputs;
    final canvas = receipt.canvas;
    final displayName =
        receipt.operationName ??
        receipt.workflowName ??
        canvas?.name ??
        receipt.modelId;
    if (canvas?.operation == 'upscale' || receipt.operation == 'upscale') {
      // 放大参数保存在独立回执中，不把超分的种子和倍率当成源图采样参数。
      return _project({
        if (displayName != null) 'workflow': displayName,
        ...?receipt.source,
      });
    }
    final prompts = boundPrompts(receipt);
    return _project({
      ...inputs,
      if (canvas != null) ...{
        'prompt': prompts.positive,
        'positive_prompt': null,
        'negative_prompt': prompts.negative,
      },
      if (receipt.seed != null) 'seed': receipt.seed,
      if (receipt.modelId ?? canvas?.model case final model?) 'model': model,
      if (displayName != null) 'workflow': displayName,
      'operation': receipt.operation ?? canvas?.operation,
    });
  }

  static NaiImageMetadata _project(Map fields) {
    String? text(Object? value) =>
        value is String && value.trim().isNotEmpty ? value : null;
    int? integer(Object? value) => int.tryParse('$value');
    double? number(Object? value) {
      final parsed = double.tryParse('$value');
      return parsed != null && parsed.isFinite ? parsed : null;
    }

    return NaiImageMetadata(
      software: 'ComfyUI',
      source: text(fields['workflow']),
      model: text(fields['model'])?.split(RegExp(r'[/\\]')).last,
      prompt: text(fields['prompt']) ?? text(fields['positive_prompt']) ?? '',
      negativePrompt: text(fields['negative_prompt']) ?? '',
      seed: switch (integer(fields['seed'] ?? fields['noise_seed'])) {
        final int seed when seed >= 0 => seed,
        _ => null,
      },
      steps: integer(fields['steps']),
      scale: number(fields['cfg'] ?? fields['cfg_scale']),
      sampler: text(fields['sampler'] ?? fields['sampler_name']),
      noiseSchedule: text(fields['scheduler']),
      width: integer(fields['width']),
      height: integer(fields['height']),
      isImg2Img:
          fields['operation'] == 'img2img' || fields['operation'] == 'inpaint',
      strength: number(fields['strength'] ?? fields['denoise']),
    );
  }

  static Map<String, dynamic>? _object(String? raw) {
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  static NaiImageMetadata? parse(Map<String, String> data) {
    final raw = data[LocalGenerationMetadata.keyword];
    if (raw != null) {
      try {
        return fromReceipt(LocalGenerationMetadata.decode(raw));
      } on FormatException {
        // 损坏的回执不妨碍读取独立的原生图谱。
      }
    }
    final direct = _object(data[directKey]);
    if (direct != null) {
      final metadata = _project(direct);
      if (metadata.hasData) return metadata;
    }
    final graph =
        _object(data['prompt']) ?? _workflowGraph(_object(data['workflow']));
    if (graph == null) return null;
    final fields = _samplerFields(graph);
    if (fields == null) return null;
    final metadata = _project(fields);
    return metadata.hasData ? metadata : null;
  }

  // 只有前端工作流时，按标准节点的插槽和连线转换。连线覆盖控件中残留的值。
  static Map<String, dynamic>? _workflowGraph(Map<String, dynamic>? workflow) {
    final nodes = workflow?['nodes'];
    final links = workflow?['links'];
    if (nodes is! List || links is! List) return workflow;
    final sources = {
      for (final link in links.whereType<List>())
        if (link.length >= 5) link[0]: [link[1], link[2]],
    };
    final graph = <String, dynamic>{};
    for (final node in nodes.whereType<Map>()) {
      if (node['mode'] != null && node['mode'] != 0) continue;
      final values = node['widgets_values'];
      final type = node['type'];
      final inputs = <String, dynamic>{};
      if (values is List && values.isNotEmpty) {
        switch (type) {
          case 'CLIPTextEncode':
            inputs['text'] = values.first;
          case 'CheckpointLoaderSimple':
            inputs['ckpt_name'] = values.first;
          case 'UNETLoader':
            inputs['unet_name'] = values.first;
          case 'KSampler' when values.length == 7 && values[1] is String:
            // 前端第二项为生成后的种子控制方式，并非采样参数。
            inputs.addAll({
              'seed': values[0],
              'steps': values[2],
              'cfg': values[3],
              'sampler_name': values[4],
              'scheduler': values[5],
              'denoise': values[6],
            });
        }
      }
      if (node['inputs'] case final List sockets) {
        for (final socket in sockets.whereType<Map>()) {
          if (socket['name'] case final String name
              when socket['link'] != null) {
            inputs[name] = sources[socket['link']];
          }
        }
      }
      graph['${node['id']}'] = {'class_type': type, 'inputs': inputs};
    }
    return graph;
  }

  /// 直连只摘录本次执行的生成字段，不写入完整图谱、上传文件名或连接配置。
  static Uint8List embedDirect(
    Uint8List bytes,
    Map<String, dynamic> graph,
    String name, {
    Map<String, dynamic> parameters = const {},
  }) {
    if (!ImageMetadataContainerCodec.isPngHeader(bytes)) return bytes;
    final fields = _samplerFields(graph);
    // 非标准采样节点只能采用模板明确公开的同名参数，不能遍历任意文本节点。
    final metadata = _project(fields ?? parameters);
    if (!metadata.hasData) return bytes;
    return _embedProjection(bytes, metadata.copyWith(source: name));
  }

  /// 纯放大没有本次采样参数，只沿用原图可确认的生成信息。
  static Uint8List? carryUpscaleSource(Uint8List source, Uint8List output) {
    if (!ImageMetadataContainerCodec.isPngHeader(source) ||
        !ImageMetadataContainerCodec.isPngHeader(output)) {
      return null;
    }
    final text = ImageMetadataContainerCodec.extractPngTextData(source);
    final raw = text[LocalGenerationMetadata.keyword];
    if (raw != null) {
      try {
        return LocalGenerationMetadata.embed(
          output,
          LocalGenerationMetadata.decode(raw),
        );
      } on FormatException {
        // 损坏的回执仍可由独立的原生图谱补充。
      }
    }
    final metadata = parse(text);
    if (metadata == null) return null;
    return _embedProjection(output, metadata);
  }

  static Uint8List _embedProjection(
    Uint8List output,
    NaiImageMetadata metadata,
  ) {
    return ImageMetadataContainerCodec.embedTextChunkOnly(
      output,
      directKey,
      jsonEncode({
        'workflow': metadata.source,
        'model': metadata.model,
        'prompt': metadata.prompt,
        'negative_prompt': metadata.negativePrompt,
        'seed': metadata.seed,
        'steps': metadata.steps,
        'cfg': metadata.scale,
        'sampler': metadata.sampler,
        'scheduler': metadata.noiseSchedule,
        'strength': metadata.strength,
      }),
    );
  }

  static Map<String, Object?>? _samplerFields(Map<String, dynamic> graph) {
    // 标准保存节点只追溯其图像依赖，排除未执行的旁支。
    final outputs = graph.values.whereType<Map>().where(
      (node) =>
          node['class_type'] == 'SaveImage' ||
          node['class_type'] == 'SaveImageWebsocket',
    );
    final reachable = <Map>{};
    final pending = outputs.toList();
    while (pending.isNotEmpty) {
      final node = pending.removeLast();
      if (!reachable.add(node)) continue;
      if (node['inputs'] case final Map sockets) {
        for (final link in sockets.values.whereType<List>()) {
          if (link.length != 2 || link.last is! int) continue;
          final source = graph['${link.first}'];
          if (source is Map) pending.add(source);
        }
      }
    }
    final nodes = reachable.isEmpty ? graph.values.whereType<Map>() : reachable;
    final samplers = nodes
        .where(
          (node) =>
              node['class_type'] == 'KSampler' ||
              node['class_type'] == 'KSamplerAdvanced',
        )
        .toList();
    // 多条采样分支没有当前文件的输出标识，不能把不同分支的词和参数拼在一起。
    if (samplers.length != 1) return null;
    final inputs = samplers.single['inputs'];
    if (inputs is! Map) return null;

    Map? linked(Object? link) {
      if (link is! List || link.length != 2 || link[1] != 0) return null;
      final node = graph['${link.first}'];
      return node is Map ? node : null;
    }

    String? prompt(String role) {
      final node = linked(inputs[role]);
      if (node == null || node['class_type'] != 'CLIPTextEncode') return null;
      final values = node['inputs'];
      return values is Map && values['text'] is String
          ? values['text'] as String
          : null;
    }

    var loader = linked(inputs['model']);
    final visited = <Map>{};
    while (loader != null &&
        (loader['class_type'] == 'LoraLoader' ||
            loader['class_type'] == 'LoraLoaderModelOnly') &&
        visited.add(loader)) {
      final values = loader['inputs'];
      loader = values is Map ? linked(values['model']) : null;
    }
    final modelInputs = loader?['inputs'];
    final model = modelInputs is Map
        ? switch (loader?['class_type']) {
            'CheckpointLoaderSimple' ||
            'CheckpointLoader' => modelInputs['ckpt_name'],
            'UNETLoader' => modelInputs['unet_name'],
            _ => null,
          }
        : null;
    final latent = linked(inputs['latent_image']);
    final size = latent?['inputs'];
    return {
      'prompt': prompt('positive'),
      'negative_prompt': prompt('negative'),
      if (model is String) 'model': model.split(RegExp(r'[/\\]')).last,
      if (latent?['class_type'] == 'EmptyLatentImage' && size is Map)
        for (final key in ['width', 'height'])
          if (size[key] is num) key: size[key],
      for (final key in ['steps', 'seed', 'noise_seed', 'cfg', 'denoise'])
        if (inputs[key] is num) key: inputs[key],
      for (final key in ['sampler_name', 'scheduler'])
        if (inputs[key] is String) key: inputs[key],
    };
  }
}
