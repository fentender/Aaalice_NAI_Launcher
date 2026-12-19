import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../../core/services/file_export_service.dart';
import '../../../core/storage/secure_storage_service.dart';
import '../../../core/utils/decoded_image_size.dart';
import '../../../data/datasources/remote/image_peer.dart';
import '../../../data/datasources/remote/local_image_api.dart';
import '../../../data/models/image/image_params.dart';
import '../image_generation_provider.dart';
import '../image_save_settings_provider.dart';

// 面板关闭后仍由同一控制器收取图片，避免重新打开时再次提交。
final localGenerationProvider = Provider<LocalGenerationController>((ref) {
  final controller = LocalGenerationController(ref);
  ref.onDispose(controller.dispose);
  return controller;
});

enum LocalPhase {
  idle,
  connecting,
  submitting,
  pending,
  running,
  saving,
  done,
  offline,
  failed,
}

typedef LocalVideoOutput = ({String resource, String filename});

class LocalGenerationController extends ChangeNotifier {
  LocalGenerationController(this._ref);

  static const _connectionKey = 'theworld.connection';
  static const _jobKey = 'theworld.pendingJob';
  final Ref _ref;
  LocalImageApi? _api;
  String? _job;
  LocalPhase _phase = LocalPhase.idle;
  String? _error;
  List<LocalImageModel> _models = const [];
  Map<String, List<Object>> _results = const {};
  String _address = '';
  String _code = '';

  SecureStorageService get _storage => _ref.read(secureStorageServiceProvider);
  String get address => _address;
  bool get paired => _address.startsWith('theworld://');
  bool? get relayed => _api?.relayed;
  String get code => _code;
  LocalPhase get phase => _phase;
  String? get error => _error;
  List<LocalImageModel> get models => _models;
  bool get connected => _api != null;
  Map<String, List<Object>> get results => _results;
  bool get hasJob => _job != null;
  bool get busy => switch (_phase) {
    LocalPhase.idle ||
    LocalPhase.done ||
    LocalPhase.offline ||
    LocalPhase.failed => false,
    _ => true,
  };

  @override
  void dispose() {
    _api?.close();
    super.dispose();
  }

  Future<void> restore() async {
    if (busy || _api != null) return;
    await _run(LocalPhase.connecting, () async {
      final saved = await _storage.read(_connectionKey);
      if (saved == null) {
        _setPhase(LocalPhase.idle);
        return;
      }
      _job = await _storage.read(_jobKey);
      await _connectSaved(saved);
      _setPhase(LocalPhase.idle);
    });
  }

  Future<void> _connectSaved(String saved) {
    final connection = jsonDecode(saved) as Map<String, dynamic>;
    // 已验证的配对即使暂时离线，也要能直接重连或恢复待收取任务。
    _address = connection['address'] as String;
    _code = connection['code'] as String;
    return _connect(_address, _code);
  }

  Future<void> connect(String address, String code) async {
    if (busy || hasJob) return;
    await _run(LocalPhase.connecting, () async {
      await _connect(address, code);
      await _storage.write(
        _connectionKey,
        jsonEncode({'address': address, 'code': code}),
      );
      _setPhase(LocalPhase.idle);
    });
  }

  Future<void> _connect(String address, String code) async {
    final api = LocalImageApi(address, code);
    try {
      final models = await _manualModels(api);
      _api?.close();
      _api = api;
      _address = address;
      _code = code;
      _models = models;
      _results = const {};
    } finally {
      if (_api != api) api.close();
    }
  }

  Future<List<LocalImageModel>> _manualModels(LocalImageApi api) async =>
      List.unmodifiable(
        (await api.models()).where(
          (model) => !model.inputs.any(
            (field) =>
                field['required'] == true && field['display'] == 'hidden',
          ),
        ),
      );

  Future<void> refresh() async {
    if (busy || hasJob) return;
    await _run(LocalPhase.connecting, () async {
      _models = await _manualModels(_api!);
      _setPhase(LocalPhase.idle);
    });
  }

  // 手动任务由面板发起，控制器在面板关闭后继续跟踪。
  Future<void> generate(
    LocalImageModel model,
    Map<String, dynamic> inputs,
    List<String>? outputs,
  ) async {
    if (busy || hasJob) return;
    await _run(LocalPhase.submitting, () async {
      _results = const {};
      _job = await _api!.submit(
        model: model.id,
        mode: 'manual',
        inputs: inputs,
        outputs: outputs,
      );
      await _storage.write(_jobKey, _job!);
      final editor = _ref.read(generationParamsNotifierProvider.notifier);
      if (inputs['prompt'] case final String prompt) {
        editor.updatePrompt(prompt);
      }
      if (inputs['negative_prompt'] case final String negative) {
        editor.updateNegativePrompt(negative);
      }
      await _receive();
    });
  }

  Future<void> resume() async {
    if (busy) return;
    await _run(LocalPhase.pending, () async {
      if (_api == null) {
        final saved = await _storage.read(_connectionKey);
        await _connectSaved(saved!);
      }
      await _receive();
    });
  }

  Future<void> _receive() async {
    final id = _job!;
    while (_ref.mounted) {
      final result = await _api!.status(id);
      final status = result['status'] as String;
      switch (status) {
        case 'pending':
        case 'in_progress':
          _setPhase(
            status == 'pending' ? LocalPhase.pending : LocalPhase.running,
          );
          await Future<void>.delayed(const Duration(seconds: 1));
        case 'completed':
          _setPhase(LocalPhase.saving);
          await _collectResults(
            result['outputs'] as Map<String, dynamic>,
            result['output_names'] as Map<String, dynamic>,
          );
          await _finish(LocalPhase.done);
          return;
        case 'cancelled':
          await _finish(LocalPhase.idle);
          return;
        case 'failed':
          await _finish(LocalPhase.failed, result['error'] as String);
          return;
        default:
          throw FormatException(status);
      }
    }
  }

  Future<void> cancel() async {
    try {
      // 取消和完成可能相遇，以轮询到的任务终态为准。
      await _api!.cancel(_job!);
    } on DioException catch (e) {
      _setPhase(_phase, e.message);
    }
  }

  Future<void> forget() => _finish(LocalPhase.idle);

  Future<void> _finish(LocalPhase phase, [String? error]) async {
    await _storage.delete(_jobKey);
    _job = null;
    _setPhase(phase, error);
  }

  // 智能体自行选择中间结果，显式交付时才写入历史。
  Future<LocalImageApi> _agentConnection() async {
    if (_api == null) await restore();
    final api = _api;
    if (api == null) {
      throw const FormatException(
        'Connect to the computer in Local Generation first.',
      );
    }
    return api;
  }

  Future<List<LocalImageModel>> agentModels() async =>
      (await _agentConnection()).models();

  Future<String> agentSubmit(
    String model,
    Map<String, dynamic> inputs, {
    List<String>? outputs,
  }) async {
    final api = await _agentConnection();
    if (busy || hasJob) {
      throw const FormatException('Finish the pending local generation first.');
    }
    return api.submit(
      model: model,
      mode: 'agent',
      inputs: inputs,
      outputs: outputs,
    );
  }

  Future<Map<String, dynamic>> agentStatus(String id) async =>
      (await _agentConnection()).status(id);

  Future<void> agentCancel(String id) async =>
      (await _agentConnection()).cancel(id);

  Future<Uint8List> agentResource(String resource) async =>
      (await _agentConnection()).resource(resource);

  Future<List<GeneratedImage>> deliverAgentImages(
    List<String> resources,
  ) async => _registerImages(await _agentConnection(), resources);

  // 收取具名输出。纯图片单组交给画布，其余结果在面板内按输出 ID 分组。
  Future<void> _collectResults(
    Map<String, dynamic> outputs,
    Map<String, dynamic> names,
  ) async {
    // 输出名称取自本次任务，工作流重新发布或下架后仍能恢复同一组结果。
    final groups = outputs.map(
      (key, value) => MapEntry(
        '${names[key] as String} ($key)',
        (value as List).cast<Object>(),
      ),
    );
    final resources = <String>[];
    for (final item in groups.values.expand((items) => items)) {
      if (item case {'resource': final String id, 'type': 'image' || 'mask'}) {
        resources.add(id);
      }
    }
    final images = await _registerImages(_api!, resources);
    if (groups.length == 1 && images.length == groups.values.single.length) {
      return;
    }
    var index = 0;
    _results = Map.unmodifiable(
      groups.map(
        (key, items) => MapEntry(
          key,
          List<Object>.unmodifiable([
            for (final item in items)
              switch (item) {
                {'type': 'image' || 'mask'} => images[index++],
                {
                  'type': 'video',
                  'resource': final String resource,
                  'filename': final String filename,
                } =>
                  (resource: resource, filename: filename),
                _ => item,
              },
          ]),
        ),
      ),
    );
  }

  Future<List<GeneratedImage>> _registerImages(
    LocalImageApi api,
    List<String> resources,
  ) async {
    if (resources.isEmpty) return const [];
    // 全部下载成功后再登记，避免网络中断后恢复任务时重复写入前几张。
    final downloads = <(Uint8List, int, int)>[];
    for (final id in resources) {
      final bytes = await api.resource(id);
      final size = DecodedImageSize.readDeclaredSize(bytes);
      if (size == null) {
        throw const FormatException('Invalid image resource');
      }
      downloads.add((bytes, size.$1, size.$2));
    }
    final generation = _ref.read(imageGenerationNotifierProvider.notifier);
    await generation.ensureGenerationHistoryRestored();
    final save = _ref.read(imageSaveSettingsNotifierProvider).autoSave;
    final images = <GeneratedImage>[];
    // addToDisplay 在队首插入，反序登记才能保持电脑返回的顺序。
    for (final (bytes, width, height) in downloads.reversed) {
      final image = await generation.registerExternalImageEntry(
        bytes,
        // 原图登记从编码头读取实际尺寸，不带入画布草稿的生成参数。
        params: ImageParams(width: width, height: height),
        embedNaiMetadata: false,
        saveToLocal: save,
        replaceCurrentDisplay: images.isEmpty,
        addToDisplay: images.isNotEmpty,
      );
      if (image == null) {
        throw const FormatException('Image is no longer available');
      }
      images.add(image);
    }
    return images.reversed.toList();
  }

  Future<void> saveVideo(LocalVideoOutput video, String dialogTitle) =>
      _run(LocalPhase.saving, () async {
        final bytes = await _api!.resource(video.resource);
        final ext = p.extension(video.filename).substring(1);
        await FileExportService.saveBytes(
          bytes: bytes,
          fileName: video.filename,
          dialogTitle: dialogTitle,
          mimeType: 'video/$ext',
          allowedExtensions: [ext],
        );
        _setPhase(LocalPhase.idle);
      });

  Future<void> _run(LocalPhase phase, Future<void> Function() action) async {
    _setPhase(phase);
    try {
      await action();
    } on DioException catch (e) {
      if (e.error is ComputerOffline) {
        _setPhase(LocalPhase.offline);
        return;
      }
      final detail = e.response?.data;
      _setPhase(LocalPhase.failed, detail is String ? detail : e.message);
    } on PlatformException catch (e) {
      _setPhase(LocalPhase.failed, e.message);
    } on FileSystemException catch (e) {
      _setPhase(LocalPhase.failed, e.message);
    } on FormatException catch (e) {
      _setPhase(LocalPhase.failed, e.message);
    }
  }

  void _setPhase(LocalPhase phase, [String? error]) {
    _phase = phase;
    _error = error;
    notifyListeners();
  }
}
