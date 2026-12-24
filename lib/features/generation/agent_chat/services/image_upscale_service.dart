import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../agent/agent/agent_types.dart';
import '../../../agent/agent/harness/harness_types.dart';
import '../../utils/nai_resolution_adapter.dart';
import '../../providers/generation/local_generation_controller.dart';
import 'local_generation_toolbox.dart';
import '../../providers/image_generation_provider.dart';
import '../../../agent/agent_chat/services/agent_image_source_loader.dart';
import '../../../agent/agent_chat/services/defined_agent_tool.dart';
import '../../../agent/agent_chat/services/generation_image_read_contract.dart';
import '../../../agent/agent_chat/services/generation_save_path_exporter.dart';
import '../../../agent/agent_chat/services/generation_save_path_validator.dart';
import 'agent_delivery_retry.dart';

final class UpscaleDeliveryAttempt extends AgentDeliveryAttempt {
  UpscaleDeliveryAttempt({
    required super.sessionId,
    required super.pairingTarget,
    required super.callId,
    required super.resources,
    required this.source,
    required this.taskId,
    required this.workflow,
    required this.savePath,
  });

  final Uint8List source;
  final String taskId;
  final String workflow;
  String? savePath;
}

/// 等待电脑放大并登记一张明确交付的衍生图。
final class ImageUpscaleService {
  ImageUpscaleService(
    this._ref, {
    required AgentImageSourceLoader sourceLoader,
    required GenerationSavePathValidator savePathValidator,
    required GenerationSavePathExporter exporter,
    required GenerationImageReadContract readContract,
    required AgentDeliveryRetryStore<UpscaleDeliveryAttempt> deliveries,
    required String Function() activeSessionId,
    required void Function(String) onPairingRejected,
  }) : _sourceLoader = sourceLoader,
       _savePathValidator = savePathValidator,
       _exporter = exporter,
       _readContract = readContract,
       _deliveries = deliveries,
       _activeSessionId = activeSessionId,
       _onPairingRejected = onPairingRejected;

  static const _busyTimeout = Duration(seconds: 300);

  final Ref _ref;
  final AgentImageSourceLoader _sourceLoader;
  final GenerationSavePathValidator _savePathValidator;
  final GenerationSavePathExporter _exporter;
  final GenerationImageReadContract _readContract;
  final AgentDeliveryRetryStore<UpscaleDeliveryAttempt> _deliveries;
  final String Function() _activeSessionId;
  final void Function(String) _onPairingRejected;

  Future<AgentToolResult> upscale(
    Map<String, dynamic> args,
    AbortSignal? signal,
    AgentToolUpdateCallback? onUpdate, {
    required String callId,
  }) async {
    final sessionId = _activeSessionId();
    if (args['retry_delivery_id'] case final String id) {
      if (args.keys.any(
        (key) => key != 'retry_delivery_id' && key != 'save_path',
      )) {
        return agentToolError(
          'invalid_delivery_retry',
          'A delivery retry cannot change the source or workflow inputs.',
        );
      }
      final target = _ref.read(localGenerationProvider).pairingTarget;
      final attempt = _deliveries.find(sessionId, target, id);
      if (attempt == null) {
        return agentToolError(
          'delivery_retry_unavailable',
          'This conversation and paired computer have no matching failed upscale delivery.',
        );
      }
      final path = await _resolveSavePath(args['save_path']);
      if (path.errorOrNull case final rejection?) return rejection;
      if (attempt.savePath != null && path.valueOrNull == null) {
        return agentToolError(
          'save_path_required',
          'This retry requires the original or a new authorized save_path.',
        );
      }
      attempt.savePath = path.valueOrNull;
      return _deliver(attempt, signal, onUpdate, retry: true);
    }
    final backend = args['backend'];
    if (backend != null && backend != 'computer' && backend != 'comfyui') {
      return agentToolError('invalid_backend', 'Use the computer backend.');
    }
    final scale = args['scale'];
    if (scale != null && (scale is! num || !scale.isFinite || scale <= 0)) {
      return agentToolError('invalid_scale', 'Expected a positive scale.');
    }
    final source = await _sourceLoader.load(args);
    if (source.error case final error?) return error;
    final sourceBytes = source.bytes!;
    final savePathResult = await _resolveSavePath(args['save_path']);
    if (savePathResult.errorOrNull case final rejection?) return rejection;
    final savePath = savePathResult.valueOrNull;

    final target = _ref.read(localGenerationProvider).pairingTarget;
    return LocalGenerationToolbox.request(
      () => _computer(
        args,
        sourceBytes,
        savePath,
        signal,
        onUpdate,
        sessionId: sessionId,
        callId: callId,
      ),
      onPairingRejected: target == null
          ? null
          : () => _onPairingRejected(target),
    );
  }

  Future<AgentToolResult> _computer(
    Map<String, dynamic> args,
    Uint8List source,
    String? savePath,
    AbortSignal? signal,
    AgentToolUpdateCallback? onUpdate, {
    required String sessionId,
    required String callId,
  }) async {
    final pc = _ref.read(localGenerationProvider);
    final models = await pc.agentModels();
    final pairingTarget = pc.target;
    final available = models.where((m) => m.canvas?.operation == 'upscale');
    final selected = args['workflow'] ?? pc.canvas.canvasDraft('upscale')?.model.id;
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
    final status = result['status'] as String;
    if (status != 'completed') {
      final error = result['error'];
      return agentToolError(
        switch (status) {
          'failed' => 'task_failed',
          'cancelled' => 'task_cancelled',
          _ => 'task_still_running',
        },
        error is String
            ? error
            : 'Check this task with get_local_generation_task before retrying.',
        details: {'task_id': id, 'status': status},
      );
    }
    final ids = [
      for (final values in (result['outputs'] as Map).values)
        for (final item in values as List)
          if (item case {'type': 'image', 'resource': final String resource})
            resource,
    ];
    if (ids.length != 1) {
      return agentToolError(
        'unexpected_output_count',
        'The upscale workflow did not return exactly one image.',
        details: {'task_id': id, 'resources': ids},
      );
    }
    return _deliver(
      UpscaleDeliveryAttempt(
        sessionId: sessionId,
        pairingTarget: pairingTarget,
        callId: callId,
        resources: ids,
        taskId: id,
        workflow: model.id,
        source: source,
        savePath: savePath,
      ),
      signal,
      onUpdate,
    );
  }

  Future<AgentToolResult> _deliver(
    UpscaleDeliveryAttempt attempt,
    AbortSignal? signal,
    AgentToolUpdateCallback? onUpdate, {
    bool retry = false,
  }) async {
    final pc = _ref.read(localGenerationProvider);
    bool current() =>
        _activeSessionId() == attempt.sessionId &&
        pc.pairingTarget == attempt.pairingTarget;

    final result = await LocalGenerationToolbox.request(() async {
      throwIfAborted(signal);
      if (!current()) {
        return agentToolError(
          'delivery_retry_unavailable',
          'The conversation or paired computer changed.',
        );
      }
      if (retry) await pc.agentStatus(attempt.taskId);
      throwIfAborted(signal);
      final image = (await pc.deliverAgentImages(
        attempt.resources,
        deliveryId: attempt.deliveryId,
        expectedTarget: attempt.pairingTarget,
        source: attempt.source,
      )).single;
      throwIfAborted(signal);
      if (!current()) {
        return agentToolError(
          'delivery_target_changed',
          'The image was registered before the conversation or paired computer changed.',
          details: {'task_id': attempt.taskId, 'image_id': image.id},
        );
      }
      onUpdate?.call(agentToolTextResult('Saving image...'));
      final export = await _export(image, attempt.savePath);
      final canRetry = export?.errorCode != null && current();
      if (canRetry) {
        _deliveries.retain(attempt);
      } else {
        _deliveries.forget(attempt);
      }
      final sourceSize = NaiResolutionAdapter.readImageSize(attempt.source);
      return _readContract.buildResult(
        [image],
        exports: {if (export != null) image.id: export},
        extra: {
          'backend': 'computer',
          'upscaler': attempt.workflow,
          'task_id': attempt.taskId,
          'resource': attempt.resources.single,
          if (sourceSize != null)
            'source_size': '${sourceSize.$1}x${sourceSize.$2}',
          if (canRetry) ...attempt.retryDetails,
        },
      );
    }, onPairingRejected: () => _onPairingRejected(attempt.pairingTarget));
    return current() ? _deliveries.recordFailure(attempt, result) : result;
  }

  Future<HarnessResult<String?, AgentToolResult>> _resolveSavePath(
    Object? requested,
  ) async {
    // 放大结果没有生成种子，提交前拒绝无法展开的占位符。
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
    if (savePath == null) return Future.value();
    return _exporter.export(
      source: GenerationSavePathSource.caller,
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
}
