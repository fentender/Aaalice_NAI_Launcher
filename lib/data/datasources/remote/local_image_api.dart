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
      );
    }
    throw const FormatException('Invalid /models entry');
  }

  final String id;
  final String name;
  final String description;
  final List<Map<String, dynamic>> inputs;
  final List<Map<String, dynamic>> outputs;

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
  bool? get relayed {
    final adapter = _dio.httpClientAdapter;
    return adapter is ImagePeer ? adapter.relayed : null;
  }

  void close() => _dio.close(force: true);

  Future<List<LocalImageModel>> models() async {
    final response = await _dio.get<Object>('/models');
    if (response.data case {'models': final List models}) {
      return models.map(LocalImageModel.fromJson).toList();
    }
    throw const FormatException('Invalid /models response');
  }

  Future<String> submit({
    required String model,
    required String mode,
    required Map<String, dynamic> inputs,
    List<String>? outputs,
  }) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/generate',
      data: {
        'model': model,
        'mode': mode,
        if (inputs.isNotEmpty) 'inputs': inputs,
        if (outputs != null) 'outputs': outputs,
      },
    );
    return response.data!['id'] as String;
  }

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
