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
import '../../../creation/agent_chat/services/canvas_agent_tool_plan.dart';
import '../../../agent/agent_chat/services/agent_resource_resolver.dart';
import '../../../agent/agent_chat/services/defined_agent_tool.dart';
import '../../../agent/agent_chat/services/generation_image_read_contract.dart';
import '../../../agent/agent_chat/services/generation_image_resource.dart';
import '../../../agent/agent_chat/services/toolbox_json.dart';
import 'agent_delivery_retry.dart';
import '../../providers/generation/local_workflow_draft.dart';
import '../../../../infrastructure/gateway/local_composition.dart';

/// 电脑保管中间媒体。只有明确交付的图片才成为应用生成记录。
final class LocalGenerationToolbox {
  LocalGenerationToolbox(
    this._ref, {
    required AgentResourceResolver resolver,
    required Uint8List? Function(int) readAttachedImage,
    required GenerationImageReadContract readContract,
    required String Function() activeSessionId,
    required Future<void> Function(String) onPairingRejected,
    bool useSharedCanvas = true,
  }) : _resolver = resolver,
       _readAttachedImage = readAttachedImage,
       _readContract = readContract,
       _activeSessionId = activeSessionId,
       _onPairingRejected = onPairingRejected,
       _useSharedCanvas = useSharedCanvas;

  final Ref _ref;
  final AgentResourceResolver _resolver;
  final Uint8List? Function(int) _readAttachedImage;
  final GenerationImageReadContract _readContract;
  final String Function() _activeSessionId;
  final Future<void> Function(String) _onPairingRejected;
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
      name: 'list_local_generation_capabilities',
      label: 'List Computer Capabilities',
      description:
          'Discover runnable computer generation capabilities. Filter by name, '
          'operation or model_id, then use model_id and operation to inspect '
          'writable inputs, available references and LoRAs, combination '
          'constraints, and named outputs.',
      parameters: toolboxObject(
        properties: {
          'query': {'type': 'string'},
          'operation': {'type': 'string'},
          'model_id': {'type': 'string'},
          'offset': {'type': 'integer', 'minimum': 0},
        },
      ),
      executeFn: (_, args) => _request(() => _list(args)),
    ),
    DefinedAgentTool(
      name: 'run_local_generation',
      label: 'Run Computer Generation',
      description:
          'Submit a generation request using model_id, operation and revision '
          'from list_local_generation_capabilities. Explicitly bind each reference '
          'image, LoRA and post-upscale option. Use exact field IDs from the '
          'capability catalog. Omit optional fields to use their defaults. '
          'Returns task_id when accepted. On submission_unconfirmed use '
          'get_local_generation_task with the returned task_id. '
          'Do not submit the same request again.',
      parameters: toolboxObject(
        properties: {
          'model_id': {'type': 'string', 'description': 'Business model ID.'},
          'operation': {'type': 'string'},
          'revision': {'type': 'string'},
          'strict_mask': {'type': 'boolean'},
          'references': {
            'type': 'array',
            'items': toolboxObject(
              properties: {
                'id': {'type': 'string'},
                'role': {'type': 'string'},
                'strength': {'type': 'number'},
                'image': {
                  'type': 'object',
                  'description':
                      'One attachment_index, resource_ref or computer resource.',
                },
              },
              required: const ['id', 'role', 'strength', 'image'],
            ),
          },
          'loras': {
            'type': 'array',
            'items': toolboxObject(
              properties: {
                'id': {'type': 'string'},
                'strength_model': {'type': 'number'},
                'strength_clip': {'type': 'number'},
              },
              required: const ['id', 'strength_model'],
            ),
          },
          'upscale_inputs': {
            'type': 'object',
            'description':
                'Editable parameters for the inputs.post_upscale selection.',
          },
          'target': {
            'type': 'string',
            'enum': ['canvas', 'independent'],
          },
          'explicit_locked': {
            'type': 'array',
            'items': {'type': 'string'},
            'description': 'Ask the app to approve these locked canvas fields.',
          },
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
        required: const ['model_id', 'operation', 'revision'],
      ),
      executionModeOverride: ToolExecutionMode.sequential,
      plan: (_, args, signal) async {
        late final AgentToolPlan planned;
        final result = await _request(() async {
          planned = await _planSubmit(args, signal);
          return planned.rejection ?? agentToolJsonResult({'ok': true});
        });
        return result.isError ? AgentToolPlan.rejectedResult(result) : planned;
      },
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
    AgentDeliveryAttempt? retryable;
    final result = await _request(() async {
      final AgentDeliveryAttempt attempt;
      if (retryId == null) {
        attempt = AgentDeliveryAttempt(
          sessionId: sessionId,
          pairingTarget: target,
          callId: callId,
          resources: _resources(args),
        );
        await computer.rememberAgentDelivery(
          sessionId: sessionId,
          expectedTarget: target,
          deliveryId: attempt.deliveryId,
          resources: attempt.resources,
          metadata: const {'kind': 'selected_images'},
        );
      } else {
        final stored = await computer.findAgentDelivery(
          sessionId: sessionId,
          expectedTarget: target,
          deliveryId: retryId,
        );
        if (stored == null || stored.metadata['kind'] != 'selected_images') {
          return agentToolError(
            'delivery_retry_unavailable',
            'This conversation has no matching failed image delivery.',
          );
        }
        attempt = AgentDeliveryAttempt.restore(
          sessionId: sessionId,
          pairingTarget: target,
          deliveryId: retryId,
          resources: stored.resources,
        );
      }
      retryable = attempt;
      final images = await computer.deliverAgentImages(
        attempt.resources,
        deliveryId: attempt.deliveryId,
        expectedTarget: attempt.pairingTarget,
      );
      final response = await _readContract.buildResult(images);
      await computer.finishAgentDelivery(
        sessionId: sessionId,
        expectedTarget: target,
        deliveryId: attempt.deliveryId,
      );
      return response;
    });
    if (retryable case final attempt?
        when computer.pairingTarget == target &&
            _activeSessionId() == sessionId) {
      return deliveryFailureResult(attempt, result);
    }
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
    Future<void> Function()? onPairingRejected,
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
      return agentToolError('invalid_generation_request', error.message);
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
        await onPairingRejected?.call();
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

  Future<AgentToolResult> _list(Map<String, dynamic> args) async {
    final models = await _computer.agentModels();
    final id = args['model_id'] as String?;
    final operation = args['operation'] as String?;
    final query = (args['query'] as String? ?? '').trim().toLowerCase();
    final offset = args['offset'] as int? ?? 0;
    final matches = models.where((model) {
      final version = model.operationVersion;
      final modelId = version?.model ?? model.canvas?.model;
      final op = version?.operation ?? model.canvas?.operation;
      return (id == null || id == modelId) &&
          (operation == null || operation == op) &&
          [
            modelId,
            model.canvas?.name ?? model.name,
            op,
            model.composition?.family,
          ].whereType<String>().any(
            (text) => text.toLowerCase().contains(query),
          );
    }).toList();
    const pageSize = 12;
    final details = id != null || models.length <= pageSize;
    return agentToolJsonResult({
      'ok': true,
      'total': matches.length,
      if (offset + pageSize < matches.length) 'next_offset': offset + pageSize,
      'models': [
        for (final model in matches.skip(offset).take(pageSize))
          if (model.operationVersion case final version?)
            {
              'model_id': version.model,
              'operation': version.operation,
              'revision': version.revision,
              'name': model.canvas?.name ?? model.name,
              if (model.composition case final capability?)
                'family': capability.family,
              if (model.selectionError case final error?)
                'selection_error': error,
              if (details) ...{
                'description': model.description,
                'inputs': model.agentInputs.values.toList(),
                'outputs': model.outputs,
                if (model.fixedScale != null) 'fixed_scale': model.fixedScale,
                if (model.creationModes.isNotEmpty)
                  'creation_modes': model.creationModes.map(
                    (k, v) => MapEntry(k, v.toJson()),
                  ),
                'composition': model.composition!.toJson(agent: true),
                'post_upscalers': [
                  for (final option in postUpscalers(model, models, agent: true))
                    {
                      'model_id':
                          option.canvas?.model ?? option.composition!.modelId,
                      'name': option.canvas?.name ?? option.name,
                      'inputs': postUpscaleFields(option, agent: true).toList(),
                    },
                ],
              },
            },
      ],
    });
  }

  Future<AgentToolPlan> _planSubmit(
    Map<String, dynamic> args,
    AbortSignal? signal,
  ) async {
    final operations = _ref.read(canvasModelOperationsProvider);
    final canvas = _useSharedCanvas ? operations.beginEdit() : null;
    final session = _activeSessionId();
    final catalog = await _computer.agentCatalog();
    final model = _model(catalog.models, args);
    if (model == null) {
      return AgentToolPlan.rejected(
        'capability_unavailable',
        'The specified capability or operation revision is unavailable. Refresh the list.',
      );
    }
    if (model.selectionError case final error?) {
      return AgentToolPlan.rejected('capability_unavailable', error);
    }
    final shared = canvas != null && model.canvas?.operation == 'txt2img';
    final supplied = args['inputs'] as Map<String, dynamic>? ?? const {};
    final fields = model.agentInputs;
    for (final key in supplied.keys) {
      if (!fields.containsKey(key)) {
        return AgentToolPlan.rejected(
          'invalid_input',
          'Input $key is not writable.',
        );
      }
    }
    for (final entry in fields.entries) {
      if (entry.value['required'] == true &&
          !supplied.containsKey(entry.key) &&
          !shared) {
        return AgentToolPlan.rejected(
          'missing_input',
          'Missing input ${entry.key}.',
        );
      }
    }

    final inputs = <String, dynamic>{};
    for (final entry in supplied.entries) {
      final field = fields[entry.key]!;
      final value = entry.value;
      if (field['count'] case final int count) {
        if (value is! List || value.length != count) {
          return AgentToolPlan.rejected(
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
    final conditions = await _conditions(
      model,
      args,
      inputs,
      previous: shared ? canvas.composition : const LocalConditions(),
    );
    final conflict =
        conditions.conflict(model.composition, agent: true) ??
        upscaleConflict(model, conditions, catalog.models, agent: true);
    if (conflict != null) throw FormatException(conflict);
    final strictMask = args['strict_mask'] == true;
    if (strictMask && model.canvas?.operation != 'inpaint') {
      throw const FormatException('strict_mask requires inpaint.');
    }
    throwIfAborted(signal);
    final outputs = (args['outputs'] as List?)?.cast<String>().toList(
      growable: false,
    );
    final requestedLocks = (args['explicit_locked'] as List? ?? const [])
        .cast<String>()
        .toSet();
    final requestedTarget = args['target'];
    if (requestedTarget != null &&
        requestedTarget != (shared ? 'canvas' : 'independent')) {
      return AgentToolPlan.rejected(
        'unsupported_target',
        'This generation operation cannot use the requested creation target.',
      );
    }
    if (!shared && requestedLocks.isNotEmpty) {
      return AgentToolPlan.rejected(
        'invalid_value',
        'Independent generation has no canvas parameter locks to override.',
      );
    }
    bool current() =>
        _ref.mounted &&
        _activeSessionId() == session &&
        _computer.isAgentConnectionCurrent(catalog.target, catalog.connection);
    if (!current()) {
      return AgentToolPlan.rejected(
        'target_changed',
        'The computer or session changed during preparation.',
      );
    }
    Future<AgentToolResult> submit(
      LocalImageModel actualModel,
      Map<String, dynamic> actualInputs,
      List<String>? actualOutputs,
      AbortSignal? signal,
    ) => _request(() async {
      throwIfAborted(signal);
      final id = await _computer.agentSubmit(
        actualModel,
        actualInputs,
        expectedTarget: catalog.target,
        expectedConnection: catalog.connection,
        sessionId: session,
        outputs: actualOutputs,
        conditions: conditions,
        strictMask: strictMask,
        stillCurrent: () => current() && signal?.aborted != true,
      );
      return agentToolJsonResult({'ok': true, 'task_id': id});
    });

    if (!shared) {
      return AgentToolPlan(
        current: current,
        execute: (signal, _) => submit(model, inputs, outputs, signal),
      );
    }
    return canvasAgentToolPlan(
      operations,
      operations.planSharedCanvasGeneration(
        baseline: canvas,
        workflow: model,
        inputs: inputs,
        outputs: outputs,
        composition: conditions,
        requestedLocked: requestedLocks,
      ),
      current: current,
      complete: (result, signal) => _request(() async {
        final ready = result as CanvasAgentGenerationReady;
        throwIfAborted(signal);
        final id = await _computer.agentSubmitPrepared(
          ready.prepared,
          sessionId: session,
          stillCurrent: () => current() && signal?.aborted != true,
        );
        return agentToolJsonResult({'ok': true, 'task_id': id});
      }),
    );
  }

  LocalImageModel? _model(List<LocalImageModel> models, Map args) {
    if (args.containsKey('model')) {
      throw const FormatException(
        'Use model_id, operation and the matching revision from the capability list.',
      );
    }
    final modelId = args['model_id'];
    final operation = args['operation'];
    final revision = args['revision'];
    if (modelId is! String || operation is! String || revision is! String) {
      throw const FormatException(
        'model_id, operation and revision are required.',
      );
    }
    return models
        .where(
          (item) =>
              item.operationVersion ==
              (model: modelId, operation: operation, revision: revision),
        )
        .singleOrNull;
  }

  Future<LocalConditions> _conditions(
    LocalImageModel model,
    Map<String, dynamic> args,
    Map<String, dynamic> inputs, {
    required LocalConditions previous,
  }) async {
    if (model.operationVersion == null) return previous;
    final refs = <LocalReference>[];
    for (final ref in (args['references'] as List? ?? const []).cast<Map>()) {
      if (ref.keys.any(
            (key) => !{'id', 'role', 'strength', 'image'}.contains(key),
          ) ||
          ref['id'] is! String ||
          ref['role'] is! String ||
          ref['strength'] is! num) {
        throw const FormatException(
          'Reference needs id, role, strength and image.',
        );
      }
      refs.add(
        LocalReference(
          ref['id'] as String,
          ref['role'] as String,
          ref['strength'] as num,
          await _input(
            const {'type': 'image', 'required': true},
            ref['image'],
            'references[${ref['id']}]',
          ),
        ),
      );
    }
    final loras = <LocalLora>[];
    for (final lora in (args['loras'] as List? ?? const []).cast<Map>()) {
      if (lora.keys.any(
            (key) => !{'id', 'strength_model', 'strength_clip'}.contains(key),
          ) ||
          lora['id'] is! String ||
          lora['strength_model'] is! num ||
          (lora.containsKey('strength_clip') &&
              lora['strength_clip'] is! num)) {
        throw const FormatException('Invalid LoRA identifier or strengths.');
      }
      loras.add(LocalLora.fromJson(lora));
    }
    final field = model.postUpscaleField;
    final selectsUpScaler = field != null && inputs.containsKey('post_upscale');
    final post = selectsUpScaler
        ? inputs.remove('post_upscale') as String?
        : previous.upscaler;
    return LocalConditions(
      references: args.containsKey('references') ? refs : previous.references,
      loras: args.containsKey('loras') ? loras : previous.loras,
      upscaler: post == field?['default'] ? null : post,
      upscaleInputs:
          args['upscale_inputs'] as Map<String, dynamic>? ??
          (selectsUpScaler && post != previous.upscaler
              ? const {}
              : previous.upscaleInputs),
    ).frozen();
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
    return agentToolJsonResult({'ok': true, 'task_id': id, ..._sanitizeTask(task)});
  }

  Map<String, dynamic> _sanitizeTask(Map<String, dynamic> task) => {
    for (final entry in task.entries)
      if (entry.key != 'workflow' && entry.key != 'workflow_name')
        entry.key: entry.value is Map<String, dynamic> && entry.key == 'upscale'
            ? {
                for (final sub in (entry.value as Map<String, dynamic>).entries)
                  if (sub.key != 'workflow' && sub.key != 'workflow_name')
                    sub.key: sub.value,
              }
            : entry.value,
  };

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
