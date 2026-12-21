import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'image_peer.dart';

/// 公开参数只带业务字段，节点绑定由发布工作流的电脑维护。
class LocalImageModel {
  const LocalImageModel._(
    this.id,
    this.name,
    this.description,
    this.inputs,
    this.outputs,
    this.canvas,
  );

  factory LocalImageModel.fromJson(Object? json) {
    if (json case {
      'id': final String id,
      'name': final String name,
      'description': final String description,
      'inputs': final List inputs,
      'outputs': final List outputs,
    }) {
      return LocalImageModel._(
        id,
        name,
        description,
        _fields(inputs),
        _fields(outputs),
        json['canvas'] == null
            ? null
            : LocalCanvasOperation.fromJson(json['canvas'] as Map),
      );
    }
    throw const FormatException('Invalid /models entry');
  }

  final String id;
  final String name;
  final String description;
  final List<Map<String, dynamic>> inputs;
  final List<Map<String, dynamic>> outputs;
  final LocalCanvasOperation? canvas;

  static List<Map<String, dynamic>> _fields(List fields) => List.unmodifiable(
    fields.map((field) {
      if (field case {'id': String(), 'name': String(), 'type': String()}) {
        return Map<String, dynamic>.unmodifiable(field);
      }
      throw const FormatException('Invalid workflow field');
    }),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'description': description,
    'inputs': inputs,
    'outputs': outputs,
  };
}

class LocalCanvasOperation {
  LocalCanvasOperation.fromJson(Map json)
    : model = json['model'] as String,
      name = json['name'] as String,
      operation = json['operation'] as String,
      bindings = Map<String, String>.unmodifiable(json['bindings'] as Map);

  final String model;
  final String name;
  final String operation;
  final Map<String, String> bindings;

  Map<String, dynamic> toJson() => {
    'model': model,
    'name': name,
    'operation': operation,
    'bindings': bindings,
  };
}

/// 仅写入手机的父图记录，不作为工作流输入发送。
class LocalImageOrigin {
  const LocalImageOrigin(this.id, this.positive, this.negative, this.partial);
  final String id, positive, negative;
  final bool partial;
  factory LocalImageOrigin.fromJson(Map data) => LocalImageOrigin(
    data['id'] as String,
    data['positive'] as String,
    data['negative'] as String,
    data['partial'] as bool,
  );
  Map<String, dynamic> toJson() => {
    'id': id,
    'positive': positive,
    'negative': negative,
    'partial': partial,
  };
}

/// 电脑返回的已执行参数。历史只保存可公开的参数和输出名称。
class LocalGenerationReceipt {
  LocalGenerationReceipt.fromJson(Map<String, dynamic> json)
    : origin = json['studioOrigin'] == null
          ? null
          : LocalImageOrigin.fromJson(json['studioOrigin'] as Map),
      workflow = json['workflow'] as String,
      workflowName =
          json['workflow_name'] as String? ?? json['workflow'] as String,
      canvas = json['canvas'] == null
          ? null
          : LocalCanvasOperation.fromJson(json['canvas'] as Map),
      seed = json['seed'] as int?,
      inputs = Map<String, dynamic>.unmodifiable(json['inputs'] as Map),
      outputs = List<String>.unmodifiable((json['output_names'] as Map).keys);

  final String workflow;
  final String workflowName;
  final LocalImageOrigin? origin;
  final LocalCanvasOperation? canvas;
  final int? seed;
  final Map<String, dynamic> inputs;
  final List<String> outputs;

  Map<String, dynamic> toJson() => {
    'workflow': workflow,
    'workflow_name': workflowName,
    if (origin != null) 'studioOrigin': origin!.toJson(),
    if (canvas case final operation?) 'canvas': operation.toJson(),
    'seed': seed,
    'inputs': inputs,
    'output_names': {for (final output in outputs) output: output},
  };
}

/// 使用独立连接，避免携带 NovelAI 的认证信息。
class LocalImageApi {
  LocalImageApi(String address, String code) {
    final paired = address.startsWith('theworld://');
    _dio = Dio(
      BaseOptions(
        baseUrl: paired ? '' : address,
        headers: {if (!paired) 'Authorization': 'Bearer $code'},
        followRedirects: false,
        connectTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 45),
        sendTimeout: const Duration(seconds: 45),
      ),
    );
    if (paired) {
      final pair = ImagePair.parse('$address/$code');
      if (pair == null) throw const FormatException('Invalid pairing');
      _dio.httpClientAdapter = ImagePeer(pair);
    }
  }

  late final Dio _dio;
  Map<String, Map<String, dynamic>> showcase = const {};
  bool? get relayed {
    final adapter = _dio.httpClientAdapter;
    return adapter is ImagePeer ? adapter.relayed : null;
  }

  void close() => _dio.close(force: true);

  Future<List<LocalImageModel>> models() async {
    final response = await _dio.get<Object>('/models');
    if (response.data case {'models': final List models}) {
      final cards = (response.data as Map)['showcase'] as List? ?? const [];
      showcase = {
        for (final card in cards.cast<Map<String, dynamic>>())
          card['id'] as String: card,
      };
      return models.map(LocalImageModel.fromJson).toList();
    }
    throw const FormatException('Invalid /models response');
  }

  Future<String> submit({
    required String model,
    required String mode,
    bool strictMask = false,
    required Map<String, dynamic> inputs,
    List<String>? outputs,
  }) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/generate',
      data: {
        'model': model,
        'mode': mode,
        if (strictMask) 'strict_mask': true,
        if (inputs.isNotEmpty)
          'inputs': inputs.map(
            (id, value) => MapEntry(id, _encodeInput(value)),
          ),
        if (outputs != null) 'outputs': outputs,
      },
    );
    return response.data!['id'] as String;
  }

  static Object? _encodeInput(Object? value) => switch (value) {
    final Uint8List bytes => {'base64': base64Encode(bytes)},
    final List values => values.map(_encodeInput).toList(),
    _ => value,
  };

  // 智能体可传入的任务和资源标识只能占用一个路径段。
  static String _id(String value) {
    if (!RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(value)) {
      throw const FormatException('Invalid task or resource ID');
    }
    return value;
  }

  Future<Map<String, dynamic>> status(String id) async {
    final response = await _dio.get<Map<String, dynamic>>('/tasks/${_id(id)}');
    return response.data!;
  }

  Future<Uint8List> resource(String id) async {
    final response = await _dio.get<List<int>>(
      '/images/${_id(id)}',
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(response.data!);
  }

  Future<void> cancel(String id) => _dio.delete<void>('/tasks/${_id(id)}');
}
