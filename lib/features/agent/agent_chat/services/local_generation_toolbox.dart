import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_ce/hive.dart' show HiveError;

import '../../agent/agent_types.dart';
import '../../agent/harness/tools/image.dart';
import '../../../../core/utils/display_thumbnail_utils.dart';
import '../../../generation/data/datasources/remote/local_image_api.dart';
import '../../../generation/providers/generation/local_generation_controller.dart';
import '../../../generation/providers/generation/image_workflow_controller.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../../generation/providers/generation/local_workflow_draft.dart';
import '../../../artwork/canvas_prompt_state.dart';
import '../../../prompt/providers/studio_presets.dart';
import '../../../model_catalog/model_selection.dart';
import 'agent_resource_resolver.dart';
import 'defined_agent_tool.dart';
import 'generation_image_read_contract.dart';
import 'generation_image_resource.dart';
import 'toolbox_json.dart';

/// 电脑保管中间媒体。只有明确交付的图片才成为应用生成记录。
final class LocalGenerationToolbox {
  LocalGenerationToolbox(
    this._ref, {
    required AgentResourceResolver resolver,
    required Uint8List? Function(int) readAttachedImage,
    required GenerationImageReadContract readContract,
  }) : _resolver = resolver,
       _readAttachedImage = readAttachedImage,
       _readContract = readContract;

  final Ref _ref;
  final AgentResourceResolver _resolver;
  final Uint8List? Function(int) _readAttachedImage;
  final GenerationImageReadContract _readContract;

  static final _imageParameters = toolboxObject(
    properties: {
      'resources': {
        'type': 'array',
        'items': {'type': 'string'},
        'minItems': 1,
        'description': 'Ordered image resource IDs from task outputs.',
      },
    },
    required: const ['resources'],
  );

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
      executeFn: (_, _) => request(_list),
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
          request(() => _submit(args, signal)),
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
          request(() => _status(args, signal, onUpdate)),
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
      executeFn: (_, args) => request(() async {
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
      parameters: _imageParameters,
      executeWithControl: (_, args, signal, _) =>
          request(() => _inspect(_resources(args), signal)),
    ),
    DefinedAgentTool(
      name: 'deliver_local_generation_images',
      label: 'Deliver Computer Images',
      description:
          'Display only the selected final images in chat and on the canvas. '
          'Adds them to history, follows auto-save and returns application '
          'resource_ref objects. Do not deliver intermediate candidates.',
      parameters: _imageParameters,
      executionModeOverride: ToolExecutionMode.sequential,
      executeFn: (_, args) => request(() async {
        final images = await _computer.deliverAgentImages(_resources(args));
        return _readContract.buildResult(images);
      }),
    ),
  ];

  // 只回传网关的业务错误或状态码，避免把请求头、配对信息交给模型。
  static Future<AgentToolResult> request(
    Future<AgentToolResult> Function() run,
  ) async {
    try {
      return await run();
    } on _SharedCanvasPreparationException catch (error) {
      return agentToolError(error.code, error.message, details: error.details);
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
    final models = await _computer.agentModels();
    var model = models.where((item) => item.id == args['model']).firstOrNull;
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
    final shared = await _prepareSharedCanvas(model, inputs);
    if (shared != null) {
      model = shared.model;
      inputs
        ..clear()
        ..addAll(shared.request.forAgent(model).inputs);
    }
    throwIfAborted(signal);
    final id = await _computer.agentSubmit(
      model,
      inputs,
      outputs: (args['outputs'] as List?)?.cast<String>(),
    );
    return agentToolJsonResult({'ok': true, 'task_id': id});
  }

  /// 文生图工作流由普通助手提交时，先写入共享画布，再复用画布快照提交。
  /// 带源图、蒙版或中间媒体的请求继续走独立工作流，避免污染全局画布。
  Future<({LocalImageModel model, LocalWorkflowRequest request})?>
  _prepareSharedCanvas(
    LocalImageModel requested,
    Map<String, dynamic> inputs,
  ) async {
    final canvas = requested.canvas;
    if (canvas == null || canvas.operation != 'txt2img') return null;
    if (inputs.values.any((value) => value is Uint8List || value is Map)) {
      return null;
    }
    final promptKey = canvas.bindings['prompt'];
    final negativeKey = canvas.bindings['negative_prompt'];
    final positive = promptKey == null ? null : inputs[promptKey];
    final negative = negativeKey == null ? null : inputs[negativeKey];
    if (positive != null && positive is! String ||
        negative != null && negative is! String) {
      throw const _SharedCanvasPreparationException(
        'invalid_input',
        'Canvas prompt inputs must be strings.',
      );
    }
    final workflow = _ref.read(imageWorkflowControllerProvider);
    final params = _ref.read(generationParamsNotifierProvider);
    final computer = _computer;
    if (computer.canvasOperation(workflow, params) != 'txt2img') return null;
    final initialWorkflow = workflow;
    final initialParams = params;
    final initialSelection = computer.selection;
    final initialDraft = computer.canvasDraft('txt2img');
    final initialCanvasParameters = computer.canvasParameters(
      initialWorkflow,
      initialParams,
    );
    final targetWorkflow = requested;
    // 这次操作允许自己更新提示词，因此不能把初始 ImageParams 当成整个
    // 操作期间的固定版本。每次受控写入后推进预期快照，外部并发写入仍会
    // 因为不匹配当前预期快照而被拒绝。
    var expectedParams = initialParams;
    var expectedWorkflow = initialWorkflow;
    var expectedSelection = initialSelection;
    bool targetCurrent() =>
        _ref.mounted &&
        _ref.read(imageWorkflowControllerProvider) == expectedWorkflow &&
        _ref.read(generationParamsNotifierProvider) == expectedParams &&
        computer.selection == expectedSelection;
    bool switchedTargetCurrent() =>
        _ref.mounted &&
        _ref.read(imageWorkflowControllerProvider) == expectedWorkflow &&
        _ref.read(generationParamsNotifierProvider) == expectedParams &&
        computer.selection == expectedSelection;
    Future<void> rollbackModel() async {
      if (!switchedTargetCurrent() ||
          initialSelection == null ||
          initialDraft == null ||
          initialCanvasParameters == null) {
        return;
      }
      computer.selectWorkflow('txt2img', initialDraft.model.id);
      final restored = computer.canvasDraft('txt2img');
      if (restored != null) {
        computer.applyParameters(restored, initialCanvasParameters);
      }
      await computer.selectCanvas(initialSelection);
    }

    final prompts = _ref.read(canvasPromptProvider.notifier);
    final preflight = prompts.checkPromptsEdit(
      positive: positive,
      negative: negative,
    );
    if (preflight.violation != null) {
      throw _SharedCanvasPreparationException(
        'locked_terms_violation',
        preflight.violation!.describe(),
        {
          'locked_terms': [
            ...preflight.violation!.removedTerms,
            ...preflight.violation!.lockedGroups,
          ],
        },
      );
    }
    final targetModelKey = studioModel(
      targetWorkflow.canvas?.model,
      workflow: targetWorkflow.id,
    );
    final targetPromptPreflight = prompts
        .currentSnapshot()
        .draft
        .checkPromptsEdit(
          positive: positive,
          negative: negative,
          fixedTerms: (index) => CanvasPromptNotifier.canvasFixedTerms(
            _ref,
            index,
            modelKey: targetModelKey,
          ),
          protectIncomplete: true,
        );
    if (targetPromptPreflight.violation != null) {
      throw _SharedCanvasPreparationException(
        'locked_terms_violation',
        targetPromptPreflight.violation!.describe(),
        {
          'locked_terms': [
            ...targetPromptPreflight.violation!.removedTerms,
            ...targetPromptPreflight.violation!.lockedGroups,
          ],
        },
      );
    }
    final bindings = canvas.bindings.values.toSet();
    final patch = <String, Object>{
      for (final entry in inputs.entries)
        if (!bindings.contains(entry.key) && entry.value is Object)
          entry.key: entry.value as Object,
    };
    // 档位单独参与画幅联动和锁定校验，不作为普通精调字段写入。
    String? tier;
    if (requested.creationModes.isNotEmpty &&
        inputs.containsKey('creation_mode')) {
      final value = patch.remove('creation_mode');
      if (value is! String || !requested.creationModes.containsKey(value)) {
        throw const FormatException('Invalid creation_mode.');
      }
      tier = value;
    }
    final switched = await selectCanvasModelForAgent(
      pc: computer,
      workflow: initialWorkflow,
      input: initialParams,
      mounted: () => _ref.mounted,
      currentWorkflow: () => _ref.read(imageWorkflowControllerProvider),
      currentParameters: () => _ref.read(generationParamsNotifierProvider),
      request: ModelSwitchRequest(
        modelId: canvas.model,
        tier: tier,
        patch: patch,
      ),
      current: targetCurrent,
      preferredWorkflowId: targetWorkflow.id,
    );
    if (!switched.ok) {
      throw _SharedCanvasPreparationException(
        switched.code ?? 'model_switch_failed',
        switched.message ?? 'The shared canvas model could not be updated.',
        switched.details,
      );
    }
    if (!_ref.mounted) {
      throw const _SharedCanvasPreparationException(
        'target_changed',
        'The shared canvas was disposed before submission.',
      );
    }
    expectedParams = _ref.read(generationParamsNotifierProvider);
    expectedWorkflow = _ref.read(imageWorkflowControllerProvider);
    expectedSelection = targetWorkflow.canvas?.model;
    if (!switchedTargetCurrent()) {
      throw const _SharedCanvasPreparationException(
        'target_changed',
        'The shared canvas changed before prompt editing.',
      );
    }
    final check = prompts.checkPromptsEdit(
      positive: positive,
      negative: negative,
    );
    if (check.violation != null) {
      await rollbackModel();
      throw _SharedCanvasPreparationException(
        'locked_terms_violation',
        check.violation!.describe(),
        {
          'locked_terms': [
            ...check.violation!.removedTerms,
            ...check.violation!.lockedGroups,
          ],
        },
      );
    }
    if (positive != null || negative != null) {
      final applied = prompts.applyAgentEdit(
        positive: positive,
        negative: negative,
      );
      if (!applied.ok) {
        await rollbackModel();
        throw _SharedCanvasPreparationException(
          'locked_terms_violation',
          applied.violation!.describe(),
          {
            'locked_terms': [
              ...applied.violation!.removedTerms,
              ...applied.violation!.lockedGroups,
            ],
          },
        );
      }
      expectedParams = _ref.read(generationParamsNotifierProvider);
    }
    if (!switchedTargetCurrent()) {
      throw const _SharedCanvasPreparationException(
        'target_changed',
        'The shared canvas changed before submission.',
      );
    }
    final currentWorkflow = _ref.read(imageWorkflowControllerProvider);
    final currentParams = _ref.read(generationParamsNotifierProvider);
    final request = computer.prepareCanvas(currentWorkflow, currentParams);
    final actualModel = computer.models
        .where((item) => item.id == request.workflow)
        .firstOrNull;
    if (actualModel == null ||
        actualModel.id != targetWorkflow.id ||
        actualModel.canvas?.model != canvas.model) {
      throw const _SharedCanvasPreparationException(
        'target_changed',
        'The shared canvas model changed before submission.',
      );
    }
    return (model: actualModel, request: request);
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

final class _SharedCanvasPreparationException implements Exception {
  const _SharedCanvasPreparationException(
    this.code,
    this.message, [
    this.details = const {},
  ]);

  final String code;
  final String message;
  final Map<String, Object?> details;
}
