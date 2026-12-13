import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/storage/secure_storage_service.dart';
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
      final connection = jsonDecode(saved) as Map<String, dynamic>;
      _job = await _storage.read(_jobKey);
      await _connect(
        connection['address'] as String,
        connection['code'] as String,
      );
      _setPhase(LocalPhase.idle);
    });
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
    _api?.close();
    _address = address;
    _code = code;
    _models = const [];
    final api = _api = LocalImageApi(address, code);
    _models = List.unmodifiable(await api.models());
  }

  Future<void> generate(LocalImageModel model, ImageParams params) async {
    if (busy || hasJob) return;
    await _run(LocalPhase.submitting, () async {
      _job = await _api!.submit(
        model: model,
        prompt: params.prompt,
        negative: params.negativePrompt,
        seed: params.seed,
        width: params.width,
        height: params.height,
        strength: params.strength,
        source: params.sourceImage,
        mask: params.maskImage,
      );
      await _storage.write(_jobKey, _job!);
      await _receive(params);
    });
  }

  Future<void> resume() async {
    if (busy) return;
    await _run(
      LocalPhase.pending,
      () => _receive(_ref.read(generationParamsNotifierProvider)),
    );
  }

  Future<void> _receive(ImageParams params) async {
    final id = _job!;
    while (_ref.mounted) {
      final result = await _api!.status(id);
      switch (result.status) {
        case 'pending':
        case 'in_progress':
          _setPhase(
            result.status == 'pending'
                ? LocalPhase.pending
                : LocalPhase.running,
          );
          await Future<void>.delayed(const Duration(seconds: 1));
        case 'completed':
          _setPhase(LocalPhase.saving);
          final bytes = await _api!.image(id);
          final generation = _ref.read(
            imageGenerationNotifierProvider.notifier,
          );
          await generation.ensureGenerationHistoryRestored();
          await generation.registerExternalImageEntry(
            bytes,
            params: params,
            embedNaiMetadata: false,
            saveToLocal: _ref.read(imageSaveSettingsNotifierProvider).autoSave,
            replaceCurrentDisplay: true,
          );
          await _finish(LocalPhase.done);
          return;
        case 'cancelled':
          await _finish(LocalPhase.idle);
          return;
        case 'failed':
          await _finish(LocalPhase.failed, result.error);
          return;
        default:
          throw FormatException(result.status);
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
