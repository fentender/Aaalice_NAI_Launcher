import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_ce/hive.dart' show HiveError;

import '../../../agent/agent/agent_types.dart';
import '../../../agent/agent/harness/tools/image.dart';
import '../../../../core/utils/display_thumbnail_utils.dart';
import '../../../../infrastructure/gateway/local_image_api.dart';
import '../../providers/generation/local_generation_controller.dart';
import '../../../creation/application/canvas_model_operations.dart';
import '../../../agent/agent_chat/services/agent_resource_resolver.dart';
import '../../../agent/agent_chat/services/defined_agent_tool.dart';
import '../../../agent/agent_chat/services/generation_image_read_contract.dart';
import '../../../agent/agent_chat/services/generation_image_resource.dart';
import '../../../agent/agent_chat/services/toolbox_json.dart';
import 'agent_delivery_retry.dart';

/// 电脑保管中间媒体。只有明确交付的图片才成为应用生成记录。
final class LocalGenerationToolbox {
  LocalGenerationToolbox(
    this._ref, {
    required AgentResourceResolver resolver,
    required Uint8List? Function(int) readAttachedImage,
    required GenerationImageReadContract readContract,
    required String Function() activeSessionId,
    required AgentDeliveryRetryStore<AgentDeliveryAttempt> deliveries,
    required void Function(String) onPairingRejected,
    bool useSharedCanvas = true,
  }) : _resolver = resolver,
       _readAttachedImage = readAttachedImage,
       _readContract = readContract,
       _activeSessionId = activeSessionId,
       _deliveries = deliveries,
       _onPairingRejected = onPairingRejected,
       _useSharedCanvas = useSharedCanvas;

  final Ref _ref;
  final AgentResourceResolver _resolver;
  final Uint8List? Function(int) _readAttachedImage;
  final GenerationImageReadContract _readContract;
  final String Function() _activeSessionId;
  final AgentDeliveryRetryStore<AgentDeliveryAttempt> _deliveries;
  final void Function(String) _onPairingRejected;
  final bool _useSharedCanvas;

  static const _orderedResources = {
    'type': 'array',
    'items': {'type': 'string'},
    'minItems': 1,
    'description': 'Ordered image resource IDs from task outputs.',
  };

  LocalGenerationController get _computer => _ref.read(localGenerationProvider);

  List<AgentTool> tools() => [
    DefinedAgentTool(
      name: 'list_local_generation_workflows',
      label: 'List Computer Workflows',
      description:
          'Discover workflows published by the connected computer. Returns '
          'workflow IDs, usage, writable inputs with defaults and constraints, '
          'and named outputs. display controls the manual form only.',
      parameters: toolboxObject(),
      executeFn: (_, _) => _request(_list),
    ),
    DefinedAgentTool(
      name: 'run_local_generation_workflow',
      label: 'Run Computer Workflow',
      description:
          'Submit one published computer workflow. Use exact field IDs from '
          'list_local_generation_workflows. Omit optional fields to use their '
          'defaults. Returns task_id when accepted. On submission_unconfirmed '
          'use get_local_generation_task with the returned task_id. '
          'Do not submit the same request again.',
      parameters: toolboxObject(
        properties: {
          'model': {'type': 'string', 'description': 'Workflow ID.'},
          'inputs': {
            'type': 'object',
            'description':
                'Map field IDs to scalar values or media. For media use '
                '{"resource":"computer ID"} from an earlier task. For images '
                'or masks you can also use {"attachment_index":1} from the '
                'latest user message or {"resource_ref":{...}} from the app. '
                'A field with count takes an ordered array of that length.',
          },
          'outputs': {
            'type': 'array',
            'items': {'type': 'string'},
            'description': 'Output IDs. Omit to use the default selection.',
          },
        },
        required: const ['model'],
      ),
      executionModeOverride: ToolExecutionMode.sequential,
      executeWithControl: (_, args, signal, _) =>
          _request(() => _submit(args, signal)),
    ),
    DefinedAgentTool(
      name: 'get_local_generation_task',
      label: 'Get Computer Task',
      description:
          'Check a computer task. On completion, outputs maps each output ID '
          'to ordered scalar values or media with resource IDs. Set wait_seconds '
          'to poll while pending or in_progress, otherwise check once.',
      parameters: toolboxObject(
        properties: {
          'task_id': {'type': 'string'},
          'wait_seconds': {'type': 'integer', 'minimum': 0, 'maximum': 60},
        },
        required: const ['task_id'],
      ),
      executeWithControl: (_, args, signal, onUpdate) =>
          _request(() => _status(args, signal, onUpdate)),
    ),
    DefinedAgentTool(
      name: 'cancel_local_generation_task',
      label: 'Cancel Computer Task',
      description:
          'Request cancellation of one computer task. Check the final status '
          'with get_local_generation_task before reporting cancellation.',
      parameters: toolboxObject(
        properties: {
          'task_id': {'type': 'string'},
        },
        required: const ['task_id'],
      ),
      executionModeOverride: ToolExecutionMode.sequential,
      executeFn: (_, args) => _request(() async {
        final id = args['task_id'] as String;
        await _computer.agentCancel(id);
        return agentToolJsonResult({
          'ok': true,
          'task_id': id,
          'cancellation_requested': true,
        });
      }),
    ),
    DefinedAgentTool(
      name: 'inspect_local_generation_images',
      label: 'Inspect Computer Images',
      description:
          'Privately inspect candidate image thumbnails in the supplied '
          'resource order. Does not display or save them.',
      parameters: toolboxObject(
        properties: {'resources': _orderedResources},
        required: const ['resources'],
      ),
      executeWithControl: (_, args, signal, _) =>
          _request(() => _inspect(_resources(args), signal)),
    ),
    DefinedAgentTool(
      name: 'deliver_local_generation_images',
      label: 'Deliver Computer Images',
      description:
          'Display only the selected final images in chat and on the canvas. '
          'Adds them to history, follows auto-save and returns application '
          'resource_ref objects. Do not deliver intermediate candidates. '
          'If delivery fails with retry_delivery_id, retry with that ID alone '
          'to deliver the original ordered selection without generating again.',
      parameters: toolboxObject(
        properties: {
          'resources': _orderedResources,
          'retry_delivery_id': {'type': 'string'},
        },
      ),
      executionModeOverride: ToolExecutionMode.sequential,
      executeFn: _deliver,
    ),
  ];

  Future<AgentToolResult> _deliver(
    String callId,
    Map<String, dynamic> args,
  ) async {
    final sessionId = _activeSessionId();
    final computer = _computer;
    final target = computer.pairingTarget;
    final retryId = args['retry_delivery_id'] as String?;
    if (args.containsKey('resources') == (retryId != null)) {
      return agentToolError(
        'invalid_delivery',
        'Provide either the selected resources or retry_delivery_id alone.',
      );
    }
    if (target == null) {
      return agentToolError(
        'computer_unavailable',
        'Connect the paired computer first.',
      );
    }
    final attempt = retryId == null
        ? AgentDeliveryAttempt(
            sessionId: sessionId,
            pairingTarget: target,
            callId: callId,
            resources: _resources(args),
          )
        : _deliveries.find(sessionId, target, retryId);
    if (attempt == null) {
      return agentToolError(
        'delivery_retry_unavailable',
        'This conversation has no matching failed image delivery.',
      );
    }
    final result = await _request(() async {
      final images = await computer.deliverAgentImages(
        attempt.resources,
        deliveryId: attempt.deliveryId,
        expectedTarget: attempt.pairingTarget,
      );
      return _readContract.buildResult(images);
    });
    if (result.isError) {
      return computer.pairingTarget == target && _activeSessionId() == sessionId
          ? _deliveries.recordFailure(attempt, result)
          : result;
    }
    _deliveries.forget(attempt);
    return result;
  }

  Future<AgentToolResult> _request(Future<AgentToolResult> Function() run) {
    final target = _computer.pairingTarget;
    return request(
      run,
      onPairingRejected: target == null
          ? null
          : () => _onPairingRejected(target),
    );
  }

  // 只回传网关的业务错误或状态码，避免把请求头、配对信息交给模型。
  static Future<AgentToolResult> request(
    Future<AgentToolResult> Function() run, {
    void Function()? onPairingRejected,
  }) async {
    try {
      return await run();
    } on UnconfirmedImageSubmission catch (pending) {
      return agentToolError(
        'submission_unconfirmed',
        'The computer may have accepted the request. Check the original '
            'task with get_local_generation_task. Do not resubmit.',
        details: {'task_id': pending.requestId},
      );
    } on FormatException catch (error) {
      return agentToolError('invalid_workflow_request', error.message);
    } on GenerationImageResourceException catch (error) {
      return agentToolError(error.code, error.message);
    } on FileSystemException {
      return agentToolError(
        'image_save_failed',
        'Could not save the delivered images.',
      );
    } on HiveError {
      return agentToolError(
        'image_save_failed',
        'Could not save the delivered images.',
      );
    } on DioException catch (error) {
      final response = error.response;
      if (response?.statusCode == 401) {
        onPairingRejected?.call();
        return agentToolError(
          'computer_pairing_invalid',
          'The computer rejected the current pairing. Check the connection settings.',
        );
      }
      final detail = response?.data;
      final message = switch (response?.statusCode) {
        400 || 409 || 424 || 502 when detail is String => detail,
        404 => 'Task or resource no longer available on the computer.',
        null => 'Unable to reach the computer.',
        final status => 'Computer request failed (HTTP $status).',
      };
      return agentToolError('computer_request_failed', message);
    } on PlatformException {
      return agentToolError(
        'computer_unavailable',
        'Check Local Generation connection settings.',
      );
    }
  }

  // 工作流目录与提交

  Future<AgentToolResult> _list() async {
    final models = await _computer.agentModels();
    return agentToolJsonResult({
      'ok': true,
      'models': [
        for (final model in models)
          {...model.toJson(), 'inputs': model.agentInputs.values.toList()},
      ],
    });
  }

  Future<AgentToolResult> _submit(
    Map<String, dynamic> args,
    AbortSignal? signal,
  ) async {
    final operations = _ref.read(canvasModelOperationsProvider);
    final canvas = _useSharedCanvas ? operations.beginEdit() : null;
    final models = await _computer.agentModels();
    final model = models.where((item) => item.id == args['model']).firstOrNull;
    if (model == null) {
      return agentToolError(
        'workflow_unavailable',
        'Workflow ${args['model']} is unavailable to the agent. Refresh the list.',
      );
    }
    final supplied = args['inputs'] as Map<String, dynamic>? ?? const {};
    final fields = model.agentInputs;
    for (final key in supplied.keys) {
      if (!fields.containsKey(key)) {
        return agentToolError('invalid_input', 'Input $key is not writable.');
      }
    }
    for (final entry in fields.entries) {
      if (entry.value['required'] == true && !supplied.containsKey(entry.key)) {
        return agentToolError('missing_input', 'Missing input ${entry.key}.');
      }
    }

    final inputs = <String, dynamic>{};
    for (final entry in supplied.entries) {
      final field = fields[entry.key]!;
      final value = entry.value;
      if (field['count'] case final int count) {
        if (value is! List || value.length != count) {
          return agentToolError(
            'invalid_input',
            '${entry.key} needs $count values.',
          );
        }
        inputs[entry.key] = [
          for (var index = 0; index < count; index++)
            await _input(field, value[index], '${entry.key}[$index]'),
        ];
      } else {
        inputs[entry.key] = await _input(field, value, entry.key);
      }
    }
    throwIfAborted(signal);
    final shared = canvas != null
        ? await operations.prepareSharedCanvasGeneration(
            workflow: model,
            inputs: inputs,
            baseline: canvas,
            current: () => _ref.mounted && signal?.aborted != true,
          )
        : null;
    if (shared != null && !shared.outcome.ok) {
      final outcome = shared.outcome;
      return agentToolError(
        outcome.code!,
        outcome.message!,
        details: outcome.details,
      );
    }
    throwIfAborted(signal);
    final id = await _computer.agentSubmit(
      shared == null ? model : shared.model!,
      shared == null ? inputs : shared.request!.inputs,
      outputs: (args['outputs'] as List?)?.cast<String>(),
    );
    return agentToolJsonResult({'ok': true, 'task_id': id});
  }

  Future<Object?> _input(
    Map<String, dynamic> field,
    Object? value,
    String key,
  ) async {
    final type = field['type'];
    if (field['required'] == true &&
        (value == null ||
            (type == 'text' && value is String && value.trim().isEmpty))) {
      throw FormatException('Missing input $key.');
    }
    if (type != 'image' && type != 'mask' && type != 'video') return value;
    if (value is! Map || value.length != 1) {
      throw FormatException('$key needs exactly one media source.');
    }
    if (value['resource'] case final String id when id.isNotEmpty) {
      return {'resource': id};
    }
    if (type == 'video') {
      throw FormatException('$key needs a computer video resource.');
    }

    final Uint8List? bytes;
    if (value['attachment_index'] case final int index) {
      bytes = _readAttachedImage(index);
    } else if (value.containsKey('resource_ref')) {
      final ref = _resolver.decode(value['resource_ref']);
      await _resolver.validateImageResource(ref);
      bytes = (await _resolver.resolve(ref))?.bytes;
    } else {
      throw FormatException(
        '$key needs attachment_index, resource_ref or resource.',
      );
    }
    if (bytes == null || bytes.isEmpty) {
      throw FormatException('No image available for $key.');
    }
    return bytes;
  }

  // 任务查询与结果选择

  Future<AgentToolResult> _status(
    Map<String, dynamic> args,
    AbortSignal? signal,
    AgentToolUpdateCallback? onUpdate,
  ) async {
    final id = args['task_id'] as String;
    final wait = (args['wait_seconds'] as num?)?.toInt() ?? 0;
    final task = await _computer.waitAgent(
      id,
      Duration(seconds: wait),
      check: () => throwIfAborted(signal),
      update: (p) => onUpdate?.call(
        agentToolJsonResult({
          'task_id': id,
          'stage': p.stage,
          'seconds': p.elapsed.elapsed.inSeconds,
          if (p.step != null) ...{'step': p.step, 'total': p.total},
        }),
      ),
    );
    return agentToolJsonResult({'ok': true, 'task_id': id, ...task});
  }

  List<String> _resources(Map<String, dynamic> args) {
    final ids = (args['resources'] as List).cast<String>();
    if (ids.isEmpty) throw const FormatException('Select at least one image.');
    return ids;
  }

  Future<AgentToolResult> _inspect(
    List<String> ids,
    AbortSignal? signal,
  ) async {
    final details = {'ok': true, 'user_visible': false, 'resources': ids};
    final content = <ToolResultContent>[
      ToolResultTextContent(jsonEncode(details)),
    ];
    for (final id in ids) {
      throwIfAborted(signal);
      final bytes = await _computer.agentResource(id);
      final preview = await DisplayThumbnailUtils.normalize(bytes);
      final mime = preview == null
          ? null
          : detectSupportedImageMimeType(preview);
      if (preview == null || mime == null) {
        return agentToolError('invalid_image', 'Cannot preview resource $id.');
      }
      content.add(
        ToolResultImageContent(
          ImageContent(
            source: ImageSource.base64(
              mimeType: mime,
              base64Data: base64Encode(preview),
            ),
          ),
        ),
      );
    }
    return AgentToolResult(content: content, details: details);
  }
}
