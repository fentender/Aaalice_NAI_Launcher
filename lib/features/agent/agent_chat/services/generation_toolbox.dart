import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/agent_types.dart';
import '../../data/models/agent/agent_settings.dart';
import '../../../prompt/data/models/prompt_assistant/prompt_assistant_models.dart';
import '../../../generation/providers/generation/image_workflow_controller.dart';
import '../../../generation/providers/generation/local_generation_controller.dart';
import '../../../generation/providers/generation/creation_parameters.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../../model_catalog/model_recommendations.dart';
import '../../../model_catalog/model_selection.dart';
import 'defined_agent_tool.dart';
import 'agent_resource_resolver.dart';
import 'generation_history_service.dart';
import 'generation_image_read_contract.dart';
import 'generation_interrogation_service.dart';
import 'generation_source_image_toolbox.dart';
import 'generation_status_service.dart';
import 'generation_tool_definitions.dart';
import 'generation_tool_limits.dart';
import 'generation_workspace_path_resolver.dart';

/// 反推、画布状态与生成历史工具。
class GenerationToolbox {
  GenerationToolbox(
    Ref ref, {
    String? workspaceDir,
    bool allowOutsideWorkspace = false,
    AgentResourceResolver? resourceResolver,
    Uint8List? Function(int index)? readAttachedImage,
  }) : _ref = ref {
    final resolver = resourceResolver ?? AgentResourceResolver(ref);
    final pathResolver = GenerationWorkspacePathResolver(
      workspaceDir: workspaceDir,
      allowOutsideWorkspace: allowOutsideWorkspace,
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
        final operation = computer.canvasOperation(workflow, params);
        final draft = computer.canvasDraft(operation);
        return {
          'operation': operation,
          'connected': computer.connected,
          'model': computer.selection,
          'workflow': draft?.model.id,
          'parameters': draft?.parameters
              .withLocks(computer.canvasLocks)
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
        final operation = computer.canvasOperation(workflow, params);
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
          'current_model': computer.selection,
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
      executeFn: (_, args) async {
        final query = args['model'];
        if (query is! String || query.trim().isEmpty) {
          return agentToolError(
            'invalid_value',
            'model must be a non-empty string.',
          );
        }
        if (args['mode'] != null && args['mode'] is! String ||
            args['ratio'] != null && args['ratio'] is! String ||
            args['explicit_locked'] != null &&
                (args['explicit_locked'] is! List ||
                    (args['explicit_locked'] as List).any(
                      (value) => value is! String,
                    ))) {
          return agentToolError(
            'invalid_value',
            'mode and ratio must be strings, and explicit_locked must be an array.',
          );
        }
        final computer = _ref.read(localGenerationProvider);
        final workflow = _ref.read(imageWorkflowControllerProvider);
        final params = _ref.read(generationParamsNotifierProvider);
        bool targetCurrent() =>
            _ref.mounted &&
            _ref.read(imageWorkflowControllerProvider) == workflow &&
            _ref.read(generationParamsNotifierProvider) == params;
        final operation = computer.canvasOperation(workflow, params);
        final options = ModelOptions(
          computer,
          operation,
          localAllowed:
              !workflow.focusedInpaintEnabled &&
              !workflow.isOutpaint &&
              !workflow.isEnhance &&
              !workflow.isUpscale,
        );
        final lookup = options.find(query);
        if (lookup case ModelLookupAmbiguous(:final candidates)) {
          return agentToolError(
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
          return agentToolError(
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
        final modelId = switch (lookup) {
          ModelLookupMatched(:final model) => model.id,
          _ => query.trim(),
        };
        final values = args['values'];
        if (values != null && values is! Map) {
          return agentToolError(
            'invalid_value',
            'values must be an object of scalar parameters.',
          );
        }
        if (values is Map && values.keys.any((key) => key is! String)) {
          return agentToolError(
            'invalid_value',
            'values must use string field ids.',
          );
        }
        if (values is Map &&
            values.values.any(
              (value) => value == null || value is List || value is Map,
            )) {
          return agentToolError(
            'invalid_value',
            'values must contain scalar parameters only.',
          );
        }
        final explicit = {
          for (final value in (args['explicit_locked'] as List? ?? const []))
            value as String,
        };
        final requestedFields = <String>{
          'model',
          if (args['mode'] != null) 'mode',
          if (args['ratio'] != null) 'ratio',
          if (values is Map)
            ...values.keys.cast<String>().map(CreationParameters.lockFor),
        };
        final unrelatedLocks = explicit.difference(requestedFields);
        if (unrelatedLocks.isNotEmpty) {
          return agentToolError(
            'invalid_value',
            'explicit_locked may only contain fields changed in this call: ${unrelatedLocks.join(', ')}.',
          );
        }
        final outcome = await selectCanvasModelForAgent(
          pc: computer,
          workflow: workflow,
          input: params,
          mounted: () => _ref.mounted,
          currentWorkflow: () => _ref.read(imageWorkflowControllerProvider),
          currentParameters: () => _ref.read(generationParamsNotifierProvider),
          request: ModelSwitchRequest(
            modelId: modelId,
            tier: args['mode'] as String?,
            aspect: args['ratio'] as String?,
            patch: {if (values is Map) ...Map<String, Object>.from(values)},
            explicitLocked: explicit,
          ),
          current: targetCurrent,
        );
        if (!outcome.ok) {
          return agentToolError(
            outcome.code ?? 'model_switch_failed',
            outcome.message ?? 'The model could not be switched.',
            details: outcome.details.cast<String, dynamic>(),
          );
        }
        if (!outcome.ok || !targetCurrent()) {
          return agentToolError(
            'target_changed',
            'The generation target changed before the switch could be confirmed.',
          );
        }
        final activeWorkflow = _ref.read(imageWorkflowControllerProvider);
        final activeParams = _ref.read(generationParamsNotifierProvider);
        final activeOperation = computer.canvasOperation(
          activeWorkflow,
          activeParams,
        );
        final actualDraft = computer.canvasDraft(activeOperation);
        final actualModel = computer.selection;
        final actualParameters = actualDraft?.parameters.withLocks(
          computer.canvasLocks,
        );
        if (actualModel == null ||
            activeOperation != operation ||
            actualDraft == null ||
            actualModel != outcome.modelId ||
            actualParameters == null ||
            jsonEncode(actualParameters.encode()) !=
                jsonEncode(outcome.parameters?.encode())) {
          return agentToolError(
            'target_changed',
            'The model switch did not match the active canvas state.',
          );
        }
        return agentToolJsonResult({
          'ok': true,
          'model': actualModel,
          'operation': operation,
          if (outcome.autoAdjusted.isNotEmpty)
            'auto_adjusted': outcome.autoAdjusted,
          if (outcome.parameters != null)
            'parameters': actualParameters.encode(),
        });
      },
    ),
  ];
}
