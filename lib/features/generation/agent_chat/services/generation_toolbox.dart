import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../agent/agent/agent_types.dart';
import '../../../agent/data/models/agent/agent_settings.dart';
import '../../../creation/application/canvas_model_operations.dart';
import '../../../creation/agent_chat/services/agent_parameter_edit.dart';
import '../../../creation/agent_chat/services/canvas_agent_tool_plan.dart';
import '../../../prompt/data/models/prompt_assistant/prompt_assistant_models.dart';
import '../../../creation/application/image_workflow_controller.dart';
import '../../providers/generation/local_generation_controller.dart';
import '../../providers/image_generation_provider.dart';
import '../../../model_catalog/model_recommendations.dart';
import '../../../model_catalog/model_selection.dart';
import '../../../agent/agent_chat/services/defined_agent_tool.dart';
import '../../../agent/agent_chat/services/agent_resource_resolver.dart';
import 'generation_history_service.dart';
import '../../../agent/agent_chat/services/generation_image_read_contract.dart';
import 'generation_interrogation_service.dart';
import '../../../creation/agent_chat/services/generation_source_image_toolbox.dart';
import 'generation_status_service.dart';
import 'generation_tool_definitions.dart';
import 'generation_tool_limits.dart';
import '../../../agent/agent_chat/services/generation_workspace_path_resolver.dart';

/// 反推、画布状态与生成历史工具。
class GenerationToolbox {
  GenerationToolbox(
    Ref ref, {
    String? workspaceDir,
    bool allowOutsideWorkspace = false,
    String? protectedDirectory,
    AgentResourceResolver? resourceResolver,
    Uint8List? Function(int index)? readAttachedImage,
  }) : _ref = ref {
    final resolver = resourceResolver ?? AgentResourceResolver(ref);
    final pathResolver = GenerationWorkspacePathResolver(
      workspaceDir: workspaceDir,
      allowOutsideWorkspace: allowOutsideWorkspace,
      protectedDirectory: protectedDirectory,
    );
    final imageReadContract = GenerationImageReadContract(pathResolver);
    final history = GenerationHistoryService(
      ref,
      imageReadContract: imageReadContract,
      maxRecentImageLimit: maxRecentImageLimit,
    );
    _definitions = GenerationToolDefinitions(
      interrogation: GenerationInterrogationService(
        ref,
        pathResolver,
        resourceResolver: resolver,
        readAttachedImage: readAttachedImage,
      ),
      status: GenerationStatusService(
        ref,
        generatedImageReference: imageReadContract.resourceReference,
      ),
      settings: () {
        final computer = ref.read(localGenerationProvider);
        final workflow = ref.read(imageWorkflowControllerProvider);
        final params = ref.read(generationParamsNotifierProvider);
        final operation = computer.canvas.canvasOperation(workflow, params);
        final draft = computer.canvas.canvasDraft(operation);
        return {
          'operation': operation,
          'connected': computer.connected,
          'model': computer.canvas.selection,
          if (draft?.model.operationVersion case final version?)
            'revision': version.revision,
          if (draft?.model.selectionError case final error?)
            'selection_error': error,
          'parameters': draft?.parameters
              .withLocks(computer.canvas.canvasLocks)
              .encode(),
        };
      },
      history: history,
    );
    _sourceImage = GenerationSourceImageToolbox(
      ref,
      resolver: resolver,
      pathResolver: pathResolver,
    );
  }

  static const int maxGenerateCount = generationToolMaxGenerateCount;
  static const int maxRecentImageLimit = generationToolMaxRecentImageLimit;

  static bool agentChatSupportsImage({
    required AgentSettings settings,
    required PromptAssistantConfigState promptAssistant,
  }) => GenerationInterrogationService.agentChatSupportsImage(
    settings: settings,
    promptAssistant: promptAssistant,
  );

  late final GenerationToolDefinitions _definitions;
  late final GenerationSourceImageToolbox _sourceImage;
  final Ref _ref;

  List<AgentTool> tools() => [
    ..._definitions.tools(),
    ..._modelTools(),
    ..._sourceImage.tools(),
  ];

  List<AgentTool> _modelTools() => [
    DefinedAgentTool(
      name: 'list_generation_models',
      label: 'List Generation Models',
      description:
          'List models available for the current generation canvas. The result uses exact model ids and published names.',
      parameters: const {
        'type': 'object',
        'properties': {
          'query': {'type': 'string'},
        },
        'additionalProperties': false,
      },
      executeFn: (_, args) async {
        final computer = _ref.read(localGenerationProvider);
        final workflow = _ref.read(imageWorkflowControllerProvider);
        final params = _ref.read(generationParamsNotifierProvider);
        final operation = computer.canvas.canvasOperation(workflow, params);
        final options = ModelOptions(
          computer,
          operation,
          localAllowed:
              !workflow.focusedInpaintEnabled &&
              !workflow.isOutpaint &&
              !workflow.isEnhance &&
              !workflow.isUpscale,
        );
        final query = args['query'] as String?;
        return agentToolJsonResult({
          'ok': true,
          'target': 'canvas',
          'operation': operation,
          'current_model': computer.canvas.selection,
          'models': options.describe(query: query),
        });
      },
    ),
    DefinedAgentTool(
      name: 'switch_generation_model',
      label: 'Switch Generation Model',
      description:
          'Switch the model of the current generation canvas. Resolve by exact id, published name or alias. Ambiguous names are rejected with candidates. Incompatible unlocked unspecified parameters use target defaults; locked or explicitly requested conflicts are rejected with details.',
      parameters: const {
        'type': 'object',
        'properties': {
          'model': {'type': 'string'},
          'mode': {'type': 'string'},
          'ratio': {'type': 'string'},
          'values': {'type': 'object'},
          'explicit_locked': {
            'type': 'array',
            'items': {'type': 'string'},
          },
        },
        'required': ['model'],
        'additionalProperties': false,
      },
      executionModeOverride: ToolExecutionMode.sequential,
      plan: (_, args, _) {
        final AgentParameterEdit edit;
        try {
          edit = AgentParameterEdit(args);
        } on FormatException catch (error) {
          return AgentToolPlan.rejected('invalid_value', error.message);
        }
        final query = edit.model!;
        final operations = _ref.read(canvasModelOperationsProvider);
        final baseline = operations.beginEdit();
        final workflow = baseline.flow;
        final operation = baseline.operation;
        final options = ModelOptions(
          baseline.computer,
          operation,
          localAllowed:
              !workflow.focusedInpaintEnabled &&
              !workflow.isOutpaint &&
              !workflow.isEnhance &&
              !workflow.isUpscale,
        );
        final lookup = options.find(query);
        if (lookup case ModelLookupAmbiguous(:final candidates)) {
          return AgentToolPlan.rejected(
            'model_ambiguous',
            'Choose one exact model id from the candidates.',
            details: {
              'candidates': [
                for (final candidate in candidates)
                  ModelOptions.candidateSummary(candidate),
              ],
            },
          );
        }
        if (lookup case ModelLookupNotFound(:final candidates)) {
          return AgentToolPlan.rejected(
            'model_not_found',
            'The requested model is not available for the current canvas.',
            details: {
              'query': query,
              'candidates': [
                for (final candidate in candidates)
                  ModelOptions.candidateSummary(candidate),
              ],
            },
          );
        }
        final modelId = (lookup as ModelLookupMatched).model.id;
        return canvasAgentToolPlan(
          operations,
          operations.planCanvasAgentEdit(
            baseline: baseline,
            request: ModelSwitchRequest(
              modelId: modelId,
              tier: edit.mode,
              aspect: edit.ratio,
              patch: edit.values,
              explicitLocked: edit.requestedLocks,
            ),
          ),
          current: () => _ref.mounted,
          complete: (result, _) async {
            final outcome = result.outcome;
            return agentToolJsonResult({
              'ok': true,
              'model': outcome.modelId!,
              'operation': operation,
              if (outcome.autoAdjusted.isNotEmpty)
                'auto_adjusted': outcome.autoAdjusted,
              'parameters': outcome.parameters!.encode(),
            });
          },
        );
      },
    ),
  ];
}
