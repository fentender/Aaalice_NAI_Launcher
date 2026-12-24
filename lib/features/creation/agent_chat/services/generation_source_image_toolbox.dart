import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../agent/agent/agent_types.dart';
import '../../../generation/data/models/image/image_params.dart';
import '../../../generation/providers/generation/generation_params_notifier.dart';
import '../../../generation/providers/generation/local_generation_controller.dart';
import '../../application/image_workflow_controller.dart';
import '../../../agent/agent_chat/services/agent_image_source_loader.dart';
import '../../../agent/agent_chat/services/agent_resource_resolver.dart';
import '../../../agent/agent_chat/services/defined_agent_tool.dart';
import '../../../agent/agent_chat/services/generation_workspace_path_resolver.dart';
import '../../../agent/agent_chat/services/toolbox_json.dart';

/// 生成页图生图源图工具集。
///
/// 走和拖拽、文件选择相同的 [ImageWorkflowController] 路径。
class GenerationSourceImageToolbox {
  GenerationSourceImageToolbox(
    this._ref, {
    required AgentResourceResolver resolver,
    required GenerationWorkspacePathResolver pathResolver,
  }) : _sourceLoader = AgentImageSourceLoader(
         resolver: resolver,
         pathResolver: pathResolver,
       );

  final Ref _ref;
  final AgentImageSourceLoader _sourceLoader;

  List<AgentTool> tools() => [_get(), _set(), _clear()];

  ImageWorkflowController get _workflow =>
      _ref.read(imageWorkflowControllerProvider.notifier);

  ImageWorkflowState get _workflowState =>
      _ref.read(imageWorkflowControllerProvider);

  ImageParams get _params => _ref.read(generationParamsNotifierProvider);

  DefinedAgentTool _get() => DefinedAgentTool(
    name: 'get_generation_source_image',
    label: 'Get Generation Source Image',
    description:
        'Read the canvas source image size, mask presence and computer '
        'workflow operation. File paths are never returned.',
    parameters: toolboxObject(),
    executeFn: (_, __) async => agentToolJsonResult(_stateJson()),
  );

  DefinedAgentTool _set() => DefinedAgentTool(
    name: 'set_generation_source_image',
    label: 'Set Generation Source Image',
    description:
        'Load one image into the canvas source slot and expand the panel. '
        'Replacing a source clears its mask. Provide exactly one resource_ref '
        'or image_path. This does not start generation.',
    parameters: toolboxObject(
      properties: {
        'resource_ref': {'type': 'object'},
        'image_path': {
          'type': 'string',
          'description': 'Local image file path to load as the source image.',
        },
      },
      required: const <String>[],
    ),
    // 写生成页 UI 状态，不能与同批工具并发。
    executionModeOverride: ToolExecutionMode.sequential,
    executeWithControl: (_, params, signal, _) =>
        _setSourceImage(params, signal),
  );

  DefinedAgentTool _clear() => DefinedAgentTool(
    name: 'clear_generation_source_image',
    label: 'Clear Generation Source Image',
    description:
        'Remove the Image2Image source image and its mask from the generation '
        'page and return it to plain text-to-image. Safe to call when no '
        'source is loaded.',
    parameters: toolboxObject(),
    executionModeOverride: ToolExecutionMode.sequential,
    executeFn: (_, __) async {
      final had = _params.sourceImage != null;
      _workflow.clearSourceImage();
      return agentToolJsonResult({'cleared': had, ..._stateJson()});
    },
  );

  Future<AgentToolResult> _setSourceImage(
    Map<String, dynamic> params,
    AbortSignal? signal,
  ) async {
    final selectionError = _sourceLoader.rejectSelection(params);
    if (selectionError != null) return selectionError;

    AgentImageSource? source;
    final committed = await _workflow.loadSourceImage(
      (request) async {
        final loaded = await _sourceLoader.load(params, signal: request);
        source = loaded;
        return loaded.bytes;
      },
      signal: signal,
      expandPanel: true,
    );
    throwIfAborted(signal);
    if (!committed) {
      return source?.error ??
          agentToolError(
            'source_changed',
            'The source slot was cleared or another image replaced this request.',
          );
    }
    final reference = source!.encodedReference;

    return agentToolJsonResult({
      if (reference != null) 'resource_ref': reference,
      ..._stateJson(),
    });
  }

  Map<String, dynamic> _stateJson() {
    final params = _params;
    final workflow = _workflowState;
    final source = params.sourceImage;
    final computer = _ref.read(localGenerationProvider);
    return {
      'ok': true,
      'has_source_image': source != null,
      'operation': computer.canvas.canvasOperation(workflow, params),
      'source_image': source == null
          ? null
          : {'width': workflow.sourceWidth, 'height': workflow.sourceHeight},
      'has_mask': params.maskImage != null,
    };
  }
}
