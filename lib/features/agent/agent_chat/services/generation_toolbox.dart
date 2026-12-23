import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/agent_types.dart';
import '../../data/models/agent/agent_settings.dart';
import '../../../prompt/data/models/prompt_assistant/prompt_assistant_models.dart';
import '../../../generation/providers/generation/image_workflow_controller.dart';
import '../../../generation/providers/generation/local_generation_controller.dart';
import '../../../generation/providers/image_generation_provider.dart';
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
  }) {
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
          'parameters': draft?.parameters.withLocks(computer.canvasLocks).encode(),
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

  List<AgentTool> tools() => [..._definitions.tools(), ..._sourceImage.tools()];
}
