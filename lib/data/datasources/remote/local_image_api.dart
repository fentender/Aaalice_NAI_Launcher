import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'image_peer.dart';

enum LocalImageMode { txt2img, img2img, inpaint, upscale }

class LocalImageModel {
  const LocalImageModel(this.id, this.name, this.mode);

  factory LocalImageModel.fromJson(Object? json) {
    if (json case {
      'id': final String id,
      'name': final String name,
      'type': final String type,
    }) {
      for (final mode in LocalImageMode.values) {
        if (mode.name == type) return LocalImageModel(id, name, mode);
      }
    }
    throw const FormatException('Invalid /models entry');
  }

  final String id;
  final String name;
  final LocalImageMode mode;

  bool get needsSource => mode != LocalImageMode.txt2img;
  bool get needsMask => mode == LocalImageMode.inpaint;
  bool get usesPrompt => mode != LocalImageMode.upscale;
  bool get usesStrength => needsSource && usesPrompt;
}

/// 电脑端提供固定图片操作。使用独立连接，避免携带 NovelAI 的认证信息。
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
    required LocalImageModel model,
    required String prompt,
    required String negative,
    required int seed,
    required int width,
    required int height,
    required double strength,
    required Uint8List? source,
    required Uint8List? mask,
  }) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/generate',
      data: {
        'model': model.id,
        if (model.usesPrompt) ...{
          'prompt': prompt,
          'negative_prompt': negative,
          'seed': seed,
        },
        if (model.mode == LocalImageMode.txt2img) ...{
          'width': width,
          'height': height,
        },
        if (model.usesStrength) 'strength': strength,
        if (model.needsSource)
          'images': [
            base64Encode(source!),
            if (model.needsMask) base64Encode(mask!),
          ],
      },
    );
    return response.data!['id'] as String;
  }

  Future<({String status, String? error})> status(String id) async {
    final response = await _dio.get<Map<String, dynamic>>('/tasks/$id');
    return (
      status: response.data!['status'] as String,
      error: response.data!['error'] as String?,
    );
  }

  Future<Uint8List> image(String id) async {
    final response = await _dio.get<List<int>>(
      '/images/$id',
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(response.data!);
  }

  Future<void> cancel(String id) => _dio.delete<void>('/tasks/$id');
}
