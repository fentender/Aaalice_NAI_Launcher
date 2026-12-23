import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/agent_types.dart';
import '../../agent/harness/harness_types.dart';
import '../../../../core/utils/app_logger.dart';
import '../../../generation/utils/nai_resolution_adapter.dart';
import '../../../gallery/data/services/metadata/unified_metadata_parser.dart';
import '../../../generation/providers/generation/local_generation_controller.dart';
import 'local_generation_toolbox.dart';
import '../../../generation/providers/image_generation_provider.dart';
import 'agent_image_source_loader.dart';
import 'defined_agent_tool.dart';
import 'generation_image_read_contract.dart';
import 'generation_preparation_runtime.dart';
import 'generation_save_path_exporter.dart';
import 'generation_save_path_validator.dart';

enum UpscaleBackend { novelai, computer }

typedef ImageUpscaleQuote = ({String key, int cost});

/// 智能体与 MCP 的放大：后端与倍率只按本次参数覆盖，不写回生成页设置；
/// 结果按衍生图登记进生成历史，携带原图自身的元数据。
final class ImageUpscaleService {
  ImageUpscaleService(
    this._ref, {
    required this.allowComputer,
    required AgentImageSourceLoader sourceLoader,
    required GenerationSavePathValidator savePathValidator,
    required GenerationSavePathExporter exporter,
    required GenerationImageReadContract readContract,
    required bool referencesGalleryOriginal,
  }) : _sourceLoader = sourceLoader,
       _savePathValidator = savePathValidator,
       _exporter = exporter,
       _readContract = readContract,
       _referencesGalleryOriginal = referencesGalleryOriginal;

  static const _logTag = 'AgentUpscale';
  static const _busyTimeout = Duration(seconds: 300);

  final bool allowComputer;

  final Ref _ref;
  final AgentImageSourceLoader _sourceLoader;
  final GenerationSavePathValidator _savePathValidator;
  final GenerationSavePathExporter _exporter;
  final GenerationImageReadContract _readContract;
  final bool _referencesGalleryOriginal;

  /// NovelAI 云端放大已移除，当前仅保留本地电脑放大，无需报价。
  Future<ImageUpscaleQuote?> quote(Map<String, dynamic> args) async => null;

  /// [quote] 是审批时报出的价格；当前仅支持本地电脑放大。
  Future<AgentToolResult> upscale(
    String toolCallId,
    Map<String, dynamic> args,
    ImageUpscaleQuote? quote, [
    AbortSignal? signal,
    AgentToolUpdateCallback? onUpdate,
  ]) async {
    final settingsResult = _resolveSettings(args);
    if (settingsResult.errorOrNull case final rejection?) return rejection;
    final settings = settingsResult.valueOrNull!;
    if (settings != UpscaleBackend.computer) {
      return agentToolError(
        'backend_unavailable',
        'NovelAI cloud upscale has been removed; use backend computer.',
      );
    }
    final source = await _sourceLoader.load(args);
    if (source.error case final error?) return error;
    final sourceBytes = source.bytes!;
    final savePathResult = await _resolveSavePath(args['save_path']);
    if (savePathResult.errorOrNull case final rejection?) return rejection;
    final savePath = savePathResult.valueOrNull;

    return LocalGenerationToolbox.request(
      () => _computer(args, sourceBytes, savePath, signal, onUpdate),
    );
  }

  Future<AgentToolResult> _computer(
    Map<String, dynamic> args,
    Uint8List source,
    String? savePath,
    AbortSignal? signal,
    AgentToolUpdateCallback? onUpdate,
  ) async {
    final pc = _ref.read(localGenerationProvider);
    final models = await pc.agentModels();
    final available = models.where((m) => m.canvas?.operation == 'upscale');
    final selected = args['workflow'] ?? pc.canvasDraft('upscale')?.model.id;
    final model = selected == null
        ? available.firstOrNull
        : available.where((m) => m.id == selected).firstOrNull;
    if (model == null) {
      throw const FormatException(
        'No matching published upscale workflow. List computer workflows first.',
      );
    }
    final imageKey = model.canvas!.bindings['image']!;
    final fields = model.agentInputs;
    final raw = args['inputs'] ?? const <String, dynamic>{};
    if (raw is! Map<String, dynamic> ||
        raw.containsKey(imageKey) ||
        raw.containsKey('scale')) {
      throw const FormatException('Use the source and scale arguments.');
    }
    final inputs = <String, dynamic>{...raw, imageKey: source};
    if (args['scale'] case final num scale) {
      if (fields.containsKey('scale')) {
        inputs['scale'] = scale;
      } else if (model.fixedScale != scale) {
        throw const FormatException('Unsupported scale for this workflow.');
      }
    }
    if (inputs.keys.any((key) => !fields.containsKey(key))) {
      throw const FormatException('Input is not writable.');
    }
    throwIfAborted(signal);
    final id = await pc.agentSubmit(model, inputs);
    final result = await pc
        .waitAgent(
          id,
          _busyTimeout,
          check: () => throwIfAborted(signal),
          update: (p) => onUpdate?.call(
            agentToolTextResult(
              'Task $id · ${p.stage} · ${p.elapsed.elapsed.inSeconds}s ${p.total == null ? "" : "${p.step}/${p.total}"}',
            ),
          ),
        )
        .whenComplete(() async {
          if (signal?.aborted == true) await pc.agentCancel(id);
        });
    if (result['status'] != 'completed') {
      return agentToolJsonResult({
        'ok': false,
        'task_id': id,
        'status': result['status'],
        'error':
            result['error'] ??
            'Check get_local_generation_task before retrying.',
      });
    }
    final ids = [
      for (final values in (result['outputs'] as Map).values)
        for (final item in values as List)
          if (item case {'type': 'image', 'resource': final String resource})
            resource,
    ];
    if (ids.length != 1) {
      return agentToolJsonResult({
        'ok': false,
        'task_id': id,
        'resources': ids,
        'error': 'Select one result with deliver_local_generation_images.',
      });
    }
    throwIfAborted(signal);
    final image = (await pc.deliverAgentImages(ids, source: source)).single;
    return _result(image, source, savePath, onUpdate, {
      'backend': 'computer',
      'upscaler': model.id,
      'task_id': id,
      'resource': ids.single,
    });
  }

  Future<AgentToolResult> _result(
    GeneratedImage image,
    Uint8List source,
    String? savePath,
    AgentToolUpdateCallback? onUpdate,
    Map<String, dynamic> details,
  ) async {
    onUpdate?.call(agentToolTextResult('Saving image...'));
    final export = await _export(image, savePath);
    final sourceSize = NaiResolutionAdapter.readImageSize(source);
    return _readContract.buildResult(
      [image],
      exports: {if (export != null) image.id: export},
      extra: {
        ...details,
        if (sourceSize != null)
          'source_size': '${sourceSize.$1}x${sourceSize.$2}',
      },
    );
  }

  HarnessResult<UpscaleBackend, AgentToolResult> _resolveSettings(
    Map<String, dynamic> args,
  ) {
    final backend = args['backend'];
    if (allowComputer &&
        (backend == 'computer' ||
            backend == 'comfyui' ||
            (backend == null &&
                _ref.read(localGenerationProvider).usesComputer))) {
      final scale = args['scale'];
      if (scale != null && (scale is! num || !scale.isFinite || scale <= 0)) {
        return err(
          agentToolError('invalid_scale', 'Expected a positive scale.'),
        );
      }
      return ok(UpscaleBackend.computer);
    }
    if (backend != 'novelai' && (backend != null || !allowComputer)) {
      return err(
        agentToolError('invalid_backend', 'Specify an available backend.'),
      );
    }
    if (args.containsKey('workflow') || args.containsKey('inputs')) {
      return err(
        agentToolError(
          'invalid_backend',
          'Computer inputs require backend computer.',
        ),
      );
    }
    if (args.containsKey('scale')) {
      return err(
        agentToolError('scale_unsupported', 'NovelAI has fixed scale.'),
      );
    }
    return ok(UpscaleBackend.novelai);
  }

  Future<HarnessResult<String?, AgentToolResult>> _resolveSavePath(
    Object? requested,
  ) async {
    // 衍生图不带生成种子，{seed} 必然展开失败，付费前就拒绝。
    if (requested is String && requested.contains('{seed}')) {
      return err(
        agentToolError(
          'invalid_save_path',
          'Upscaled images have no seed; use {id} instead of {seed}.',
        ),
      );
    }
    return _savePathValidator.validate(requested, total: 1);
  }

  Future<GeneratedImageExportOutcome?> _export(
    GeneratedImage image,
    String? savePath,
  ) {
    final source = savePath != null
        ? GenerationSavePathSource.caller
        : _referencesGalleryOriginal
        ? GenerationSavePathSource.galleryOriginal
        : null;
    if (source == null) return Future.value();
    return _exporter.export(
      source: source,
      id: image.id,
      index: 1,
      total: 1,
      seed: null,
      bytes: image.bytes,
      label: '${image.id}.png',
      template: savePath,
      originalPath: image.filePath,
    );
  }

  /// 与 DLSS 等衍生图一致：只搬原图的文本与 EXIF 块，结果已付费，搬不了也保留。
  static Uint8List carrySourceMetadata(Uint8List source, Uint8List output) {
    try {
      return UnifiedMetadataParser.copySupportedMetadata(
        source: source,
        targetPng: output,
      );
    } on FormatException catch (error) {
      AppLogger.w(
        'Upscale result kept without source metadata: $error',
        _logTag,
      );
      return output;
    }
  }
}
