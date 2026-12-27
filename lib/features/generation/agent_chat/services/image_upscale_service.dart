import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../infrastructure/gateway/local_image_api.dart';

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
  }) : sourceSize = _size(source);

  UpscaleDeliveryAttempt.restore({
    required super.sessionId,
    required super.pairingTarget,
    required super.deliveryId,
    required super.resources,
    required this.source,
    required this.sourceSize,
    required this.taskId,
    required this.workflow,
    required this.savePath,
  }) : super.restore();

  final Uint8List? source;
  final String? sourceSize;
  final String taskId;
  final String workflow;
  final String? savePath;

  static String? _size(Uint8List? source) {
    if (source == null) return null;
    final size = NaiResolutionAdapter.readImageSize(source);
    return size == null ? null : '${size.$1}x${size.$2}';
  }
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
    required Future<void> Function(String) onPairingRejected,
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
  final Future<void> Function(String) _onPairingRejected;

  Future<AgentToolPlan> _planRetry(String id, Map<String, dynamic> args) async {
    if (args.keys.any(
      (key) => key != 'retry_delivery_id' && key != 'save_path',
    )) {
      return AgentToolPlan.rejected(
        'invalid_delivery_retry',
        'A delivery retry cannot change the source image or upscale parameters.',
      );
    }
    final computer = _ref.read(localGenerationProvider);
    final session = _activeSessionId();
    final target = computer.pairingTarget;
    final stored = target == null
        ? null
        : await computer.findAgentDelivery(
            sessionId: session,
            expectedTarget: target,
            deliveryId: id,
          );
    if (stored == null || stored.metadata['kind'] != 'upscale') {
      return AgentToolPlan.rejected(
        'delivery_retry_unavailable',
        'This conversation and paired computer have no matching failed upscale delivery.',
      );
    }
    final savedPath = stored.metadata['save_path'] as String?;
    final path = await _resolveSavePath(args['save_path'] ?? savedPath);
    if (path.errorOrNull case final rejection?) {
      return AgentToolPlan.rejectedResult(rejection);
    }
    final approvedPath = path.valueOrNull;
    if (savedPath != null && approvedPath == null) {
      return AgentToolPlan.rejected(
        'save_path_required',
        'Use the original save path or provide a new export destination.',
      );
    }
    final previous = _deliveries.find(session, target, id);
    final attempt = UpscaleDeliveryAttempt.restore(
      sessionId: session,
      pairingTarget: target!,
      deliveryId: id,
      resources: stored.resources,
      taskId: stored.metadata['task_id'] as String,
      workflow: (stored.metadata['model_id'] ?? stored.metadata['workflow'])
          as String,
      sourceSize: stored.metadata['source_size'] as String?,
      source: previous?.source,
      savePath: approvedPath,
    );
    return AgentToolPlan(
      current: () =>
          _ref.mounted &&
          _activeSessionId() == session &&
          computer.pairingTarget == target,
      fileTargets: [if (approvedPath != null) approvedPath],
      execute: (signal, onUpdate) =>
          _deliver(attempt, signal, onUpdate, retry: true),
    );
  }

  Future<AgentToolPlan> plan(
    String callId,
    Map<String, dynamic> args,
    AbortSignal? signal,
  ) async {
    if (args['retry_delivery_id'] case final String id) {
      return _planRetry(id, args);
    }
    final sessionId = _activeSessionId();
    final computer = _ref.read(localGenerationProvider);
    final initialTarget = computer.pairingTarget;
    final initialConnection = computer.agentConnectionIdentity;
    final modelId =
        args['model_id'] as String? ??
        computer.canvas.canvasDraft('upscale')?.model.canvas?.model;
    final revision = args['revision'] as String?;
    final backend = args['backend'];
    if (backend != null && backend != 'computer' && backend != 'comfyui') {
      return AgentToolPlan.rejected(
        'invalid_backend',
        'Use the computer backend.',
      );
    }
    final scale = args['scale'];
    if (scale != null && (scale is! num || !scale.isFinite || scale <= 0)) {
      return AgentToolPlan.rejected(
        'invalid_scale',
        'Expected a positive scale.',
      );
    }
    if (_sourceLoader.rejectSelection(args) case final rejection?) {
      return AgentToolPlan.rejectedResult(rejection);
    }
    final rawInputs = args['inputs'];
    if (rawInputs != null && rawInputs is! Map<String, dynamic>) {
      return AgentToolPlan.rejected(
        'invalid_generation_request',
        'Expected an object with upscale parameters writable by the assistant.',
      );
    }
    final inputs = Map<String, dynamic>.unmodifiable(
      (rawInputs as Map<String, dynamic>?) ?? const {},
    );
    final frozenArgs = Map<String, dynamic>.unmodifiable({
      ...args,
      if (rawInputs != null) 'inputs': inputs,
      if (args['resource_ref'] case final Map<String, dynamic> reference)
        'resource_ref': Map<String, dynamic>.unmodifiable(reference),
    });
    final savePathResult = await _resolveSavePath(args['save_path']);
    if (savePathResult.errorOrNull case final rejection?) {
      return AgentToolPlan.rejectedResult(rejection);
    }
    final savePath = savePathResult.valueOrNull;
    late final AgentToolPlan planned;
    final prepared = await LocalGenerationToolbox.request(
      () async {
        throwIfAborted(signal);
        final catalog = await computer.agentCatalog();
        bool current() =>
            _ref.mounted &&
            _activeSessionId() == sessionId &&
            computer.isAgentConnectionCurrent(
              catalog.target,
              catalog.connection,
            );
        if (!current() ||
            (initialTarget != null && initialTarget != catalog.target) ||
            (initialConnection != null &&
                !identical(initialConnection, catalog.connection))) {
          return agentToolError(
            'target_changed',
            'The computer or session changed during preparation.',
          );
        }
        final matches = catalog.models
            .where((item) {
              final op = item.operationVersion?.operation ?? item.canvas?.operation;
              final id = item.operationVersion?.model ?? item.canvas?.model;
              return op == 'upscale' &&
                  (modelId == null || id == modelId) &&
                  (revision == null ||
                      item.operationVersion?.revision == revision);
            })
            .toList();
        final model = matches.singleOrNull;
        if (model == null) {
          return agentToolError(
            'invalid_upscale_request',
            matches.length > 1
                ? 'Multiple upscale models are available. Specify model_id from list_local_generation_capabilities.'
                : 'No matching published upscale model. List computer capabilities first.',
          );
        }
        if (model.selectionError case final error?) {
          return agentToolError('invalid_upscale_request', error);
        }
        final imageKey =
            model.canvas?.bindings['image'] ??
            model.inputs
                .where((field) => field['type'] == 'image')
                .map((field) => field['id'] as String)
                .singleOrNull;
        if (imageKey == null) {
          return agentToolError(
            'invalid_upscale_request',
            'The selected upscale capability has no unique image input.',
          );
        }
        final fields = model.agentInputs;
        if (inputs.containsKey(imageKey) || inputs.containsKey('scale')) {
          throw const FormatException('Use the source and scale arguments.');
        }
        if (!fields.containsKey(imageKey) ||
            inputs.keys.any((key) => !fields.containsKey(key))) {
          throw const FormatException('Input is not writable.');
        }
        if (scale is num &&
            !fields.containsKey('scale') &&
            model.fixedScale != scale) {
          throw const FormatException('Unsupported scale for this upscaler.');
        }
        planned = AgentToolPlan(
          current: current,
          requiresApproval: false,
          approvalArgs: {
            ...frozenArgs,
            'model_id': model.operationVersion?.model ?? model.canvas!.model,
            'operation': 'upscale',
            if (model.operationVersion case final version?)
              'operation_revision': version.revision,
            'computer': catalog.target,
            'save_path': savePath,
          },
          fileTargets: [if (savePath != null) savePath],
          execute: (signal, onUpdate) =>
              LocalGenerationToolbox.request(() async {
                final source = await _sourceLoader.load(
                  frozenArgs,
                  signal: signal,
                );
                if (source.error case final error?) return error;
                if (!current()) {
                  return agentToolError(
                    'target_changed',
                    'The computer or session changed while reading the source.',
                  );
                }
                return _computer(
                  model,
                  {
                    ...inputs,
                    imageKey: source.bytes!,
                    if (scale is num && fields.containsKey('scale'))
                      'scale': scale,
                  },
                  source.bytes!,
                  savePath,
                  signal,
                  onUpdate,
                  computer: computer,
                  pairingTarget: catalog.target,
                  connection: catalog.connection,
                  current: current,
                  sessionId: sessionId,
                  callId: callId,
                );
              }, onPairingRejected: () => _onPairingRejected(catalog.target)),
        );
        return agentToolJsonResult({'ok': true});
      },
      onPairingRejected: initialTarget == null
          ? null
          : () => _onPairingRejected(initialTarget),
    );
    return prepared.isError ? AgentToolPlan.rejectedResult(prepared) : planned;
  }

  Future<AgentToolResult> _computer(
    LocalImageModel model,
    Map<String, dynamic> inputs,
    Uint8List source,
    String? savePath,
    AbortSignal? signal,
    AgentToolUpdateCallback? onUpdate, {
    required LocalGenerationController computer,
    required String pairingTarget,
    required Object connection,
    required bool Function() current,
    required String sessionId,
    required String callId,
  }) async {
    throwIfAborted(signal);
    final id = await computer.agentSubmit(
      model,
      inputs,
      expectedTarget: pairingTarget,
      expectedConnection: connection,
      sessionId: sessionId,
      stillCurrent: () => current() && signal?.aborted != true,
    );
    final result = await computer
        .waitAgent(
          id,
          _busyTimeout,
          expectedTarget: pairingTarget,
          check: () {
            throwIfAborted(signal);
            if (!current()) {
              throw const FormatException(
                'The paired computer or session changed.',
              );
            }
          },
          update: (p) => onUpdate?.call(
            agentToolTextResult(
              'Task $id · ${p.stage} · ${p.elapsed.elapsed.inSeconds}s ${p.total == null ? "" : "${p.step}/${p.total}"}',
            ),
          ),
        )
        .whenComplete(() async {
          if (signal?.aborted == true && current()) {
            await computer.agentCancel(id, expectedTarget: pairingTarget);
          }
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
        'The upscale operation did not return exactly one image.',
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
        workflow: model.canvas!.model,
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
    var remembered = retry;

    final result = await LocalGenerationToolbox.request(() async {
      throwIfAborted(signal);
      if (!current()) {
        return agentToolError(
          'delivery_retry_unavailable',
          'The conversation or paired computer changed.',
        );
      }
      if (!retry) {
        await pc.rememberAgentDelivery(
          sessionId: attempt.sessionId,
          expectedTarget: attempt.pairingTarget,
          deliveryId: attempt.deliveryId,
          resources: attempt.resources,
          metadata: {
            'kind': 'upscale',
            'task_id': attempt.taskId,
            'model_id': attempt.workflow,
            if (attempt.savePath != null) 'save_path': attempt.savePath,
            if (attempt.sourceSize != null) 'source_size': attempt.sourceSize,
          },
        );
        remembered = true;
      }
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
      if (export?.savedPath != null && _ref.mounted) {
        await _ref
            .read(imageGenerationNotifierProvider.notifier)
            .manageTemporaryImages(exported: {image.id});
      }
      final canRetry = export?.errorCode != null && current();
      if (canRetry) {
        _deliveries.retain(attempt);
      } else if (export?.errorCode == null) {
        await pc.finishAgentDelivery(
          sessionId: attempt.sessionId,
          expectedTarget: attempt.pairingTarget,
          deliveryId: attempt.deliveryId,
        );
        _deliveries.forget(attempt);
      }
      return _readContract.buildResult(
        [image],
        exports: {if (export != null) image.id: export},
        extra: {
          'backend': 'computer',
          'upscaler': attempt.workflow,
          'task_id': attempt.taskId,
          'resource': attempt.resources.single,
          if (attempt.sourceSize != null) 'source_size': attempt.sourceSize,
          if (canRetry) ...attempt.retryDetails,
        },
      );
    }, onPairingRejected: () => _onPairingRejected(attempt.pairingTarget));
    if (remembered && current() && result.isError) {
      if (result.details['code'] != 'computer_pairing_invalid') {
        _deliveries.retain(attempt);
      }
      return deliveryFailureResult(
        attempt,
        result,
        extra: {'task_id': attempt.taskId},
      );
    }
    return result;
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
