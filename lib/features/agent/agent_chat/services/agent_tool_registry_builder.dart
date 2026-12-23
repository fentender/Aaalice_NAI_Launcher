import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/agent.dart';
import '../../agent/harness/env/dart_io_execution_env.dart';
import '../../agent/harness/harness_types.dart';
import '../../agent/harness/skills.dart';
import '../../agent/permissions/permissions.dart';
import '../../agent_settings/providers/agent_settings_provider.dart';
import '../../../prompt/data/models/prompt_assistant/prompt_assistant_models.dart';
import '../../../prompt/prompt_assistant/providers/web_access_provider.dart';
import '../../../../desktop/presentation/providers/krita/krita_bridge_notifier.dart';
import '../../../../shared/router/app_navigation.dart';
import '../../../../shared/router/app_routes.dart';
import 'agent_image_observation_ledger.dart';
import 'agent_attached_image.dart';
import 'agent_image_source_loader.dart';
import 'agent_resource_resolver.dart';
import 'application_context_toolbox.dart';
import 'creation_command.dart';
import 'execution_toolbox.dart';
import 'fixed_tags_toolbox.dart';
import 'gallery_toolbox.dart';
import 'generated_image_export_writer.dart';
import 'generation_image_favorite_toolbox.dart';
import 'generation_image_read_contract.dart';
import 'generation_image_workflow_launcher_adapter.dart';
import 'generation_image_workflow_service.dart';
import 'generation_image_workflow_toolbox.dart';
import 'generation_resource_toolbox.dart';
import 'generation_save_path_exporter.dart';
import 'generation_save_path_validator.dart';
import 'generation_toolbox.dart';
import 'generation_workspace_path_resolver.dart';
import 'image_resource_action_service.dart';
import 'image_resource_action_toolbox.dart';
import 'image_upscale_toolbox.dart';
import 'image_presentation_toolbox.dart';
import 'local_generation_toolbox.dart';
import 'prompt_toolbox.dart';
import '../../../queue/agent_chat/services/queue_toolbox.dart';
import 'tag_toolbox.dart';
import 'tag_library_toolbox.dart';
import 'web_access_toolbox.dart';
import 'agent_user_question_controller.dart';
import 'user_question_toolbox.dart';

class AgentToolRegistry {
  const AgentToolRegistry({
    required this.tools,
    required this.catalog,
    required this.policy,
  });

  final List<AgentTool> tools;
  final AgentToolPermissionCatalog catalog;
  final AgentPermissionPolicy policy;
}

/// Builds the single tool registry used by the active chat runtime.
class AgentToolRegistryBuilder {
  AgentToolRegistryBuilder({
    required Ref ref,
    required String workspaceDir,
    required Map<String, HarnessSkill> skills,
    required List<SkillDiagnostic> skillDiagnostics,
    required Future<int> Function() reloadSkills,
    required AgentResourceResolver resourceResolver,
    required QueueControlRuntime queueRuntime,
    ImageUpscaleToolbox? imageUpscaleToolbox,
    required String Function() activeSessionId,
    required bool Function() isMounted,
    required List<Message> Function() messages,
    required AgentUserQuestionController questionController,
    ImageResourceExportPreparer? prepareImageExport,
    AgentImageObservationLedger? observationLedger,
  }) : _ref = ref,
       _workspaceDir = workspaceDir,
       _skills = skills,
       _skillDiagnostics = skillDiagnostics,
       _reloadSkills = reloadSkills,
       _resourceResolver = resourceResolver,
       _queueRuntime = queueRuntime,
       _imageUpscaleToolbox = imageUpscaleToolbox,
       _activeSessionId = activeSessionId,
       _isMounted = isMounted,
       _messages = messages,
       _questionController = questionController,
       _prepareImageExport = prepareImageExport,
       _observationLedger = observationLedger ?? AgentImageObservationLedger();

  final Ref _ref;
  final String _workspaceDir;
  final Map<String, HarnessSkill> _skills;
  final List<SkillDiagnostic> _skillDiagnostics;
  final Future<int> Function() _reloadSkills;
  final AgentResourceResolver _resourceResolver;
  final QueueControlRuntime _queueRuntime;
  final ImageUpscaleToolbox? _imageUpscaleToolbox;
  final String Function() _activeSessionId;
  final bool Function() _isMounted;
  final List<Message> Function() _messages;
  final AgentUserQuestionController _questionController;
  final ImageResourceExportPreparer? _prepareImageExport;

  /// 跨 build() 保留：权限模式切换不该抹掉本会话已经看过的图。
  final AgentImageObservationLedger _observationLedger;

  AgentToolRegistry build({
    CreationCommand? creation,
    bool artwork = false,
    bool artworkConversation = false,
    required bool fullAccess,
    required AgentPermissionMode permissionMode,
  }) {
    final webAccessEnabled = _ref
        .read(agentSettingsProvider)
        .settings
        .chat
        .webAccessEnabled;
    final resourceResolver = _resourceResolver;
    Uint8List? readAttachedImage(int index) =>
        readAgentAttachedImage(_messages(), index);

    final pathResolver = GenerationWorkspacePathResolver(
      workspaceDir: _workspaceDir,
      allowOutsideWorkspace: fullAccess,
    );
    final readContract = GenerationImageReadContract(pathResolver);
    final exportWriter = GeneratedImageExportWriter(env: pathResolver.env);
    _imageUpscaleToolbox?.configure(
      sourceLoader: AgentImageSourceLoader(
        resolver: resourceResolver,
        pathResolver: pathResolver,
      ),
      savePathValidator: GenerationSavePathValidator(
        pathResolver: pathResolver,
        exportWriter: exportWriter,
      ),
      exporter: GenerationSavePathExporter(
        writer: exportWriter,
        prepareExport: _prepareImageExport,
      ),
      readContract: readContract,
    );
    final workflowService = GenerationImageWorkflowService(
      loadResource: generationWorkflowResourceLoader(_ref),
      activeSessionId: _activeSessionId,
      isMounted: _isMounted,
      launcher: ApplicationGenerationImageWorkflowLauncher(
        ref: _ref,
        navigator: () => _ref
            .read(appNavigationProvider)
            .routerDelegate
            .navigatorKey
            .currentState,
        openGeneration: () async =>
            _ref.read(appNavigationProvider).go(AppRoutes.generation),
      ),
    );
    final imageActionService = ImageResourceActionService(
      prepareExport: _prepareImageExport,
      resolve: (reference) async {
        await resourceResolver.validateImageResource(reference);
        final resolved = await resourceResolver.resolve(reference);
        final bytes = resolved?.bytes;
        return resolved == null || bytes == null
            ? null
            : ResolvedImageResourceActionSource(
                label: resolved.label,
                bytes: bytes,
              );
      },
      env: DartIoExecutionEnv(
        workingDirectory: _workspaceDir,
        allowOutsideWorkingDirectory: fullAccess,
      ),
      readKritaBridgeState: () {
        final state = _ref.read(kritaBridgeNotifierProvider);
        return ImageResourceKritaBridgeState(
          configured: state.enabled,
          connected: state.status == KritaBridgeStatus.connected,
        );
      },
      sendToKrita: (bytes, {required name}) => _ref
          .read(kritaBridgeNotifierProvider.notifier)
          .sendImageToKrita(bytes, name: name),
    );
    final tools = <AgentTool>[
      ...UserQuestionToolbox(_questionController).tools(),
      if (creation != null) ...creation.tools(),
      if (creation == null || artworkConversation) ...[
        ...PromptToolbox(
          _ref,
          skills: _skills,
          skillDiagnostics: _skillDiagnostics,
          reloadSkills: _reloadSkills,
        ).tools(),
        ...ExecutionToolbox(
          _workspaceDir,
          allowOutsideWorkspace: fullAccess,
        ).tools(),
        ...GenerationToolbox(
          _ref,
          workspaceDir: _workspaceDir,
          allowOutsideWorkspace: fullAccess,
          resourceResolver: resourceResolver,
          readAttachedImage: readAttachedImage,
        ).tools(),
        ...LocalGenerationToolbox(
          _ref,
          resolver: resourceResolver,
          readAttachedImage: readAttachedImage,
          readContract: readContract,
        ).tools(),
        ...QueueToolbox(_ref, _queueRuntime).tools(),
        ...TagToolbox(_ref).tools(),
        ...ApplicationContextToolbox(_ref).tools(),
        ...TagLibraryToolbox(_ref, resourceResolver: resourceResolver).tools(),
        ...FixedTagsToolbox(_ref).tools(),
        ...GalleryToolbox(_ref).tools(),
        ...ImagePresentationToolbox(resourceResolver).tools(),
        ...GenerationResourceToolbox(_ref).tools(),
        ...GenerationImageWorkflowToolbox(workflowService).tools(),
        ...?_imageUpscaleToolbox?.tools(),
        ...GenerationImageFavoriteToolbox(_ref).tools(),
        ...ImageResourceActionToolbox(imageActionService).tools(),
        if (webAccessEnabled)
          ...WebAccessToolbox(
            config: _ref
                .read(webAccessConfigProvider)
                .config
                .copyWith(enabled: true),
            loadGateway: () => _ref.read(webAccessGatewayProvider),
          ).tools(),
      ],
    ].where((tool) => !artwork || !_canvasToolNames.contains(tool.name)).toList();
    final catalog = AgentToolPermissionCatalog(
      toolNames: tools.map((tool) => tool.name),
      descriptors: tools.map((tool) => describeAgentToolPermission(tool.name)),
    );
    final policy = agentPermissionPolicy(
      safeMode: permissionMode == AgentPermissionMode.safe,
      fullAccess: permissionMode.grantsFullAccess,
      chargeApproval: permissionMode.autoApprovesCharges
          ? AgentChargeApproval.confirmAtThreshold
          : AgentChargeApproval.confirmEach,
    );
    return AgentToolRegistry(
      tools: [
        for (final tool in tools)
          if (_canRegisterTool(catalog.descriptorFor(tool.name), policy))
            // 任何工具都可能把图喂给模型，记录点放在注册表出口而不是某个工具内部。
            ImageObservingAgentTool(
              tool,
              ledger: _observationLedger,
              activeSessionId: _activeSessionId,
            ),
      ],
      catalog: catalog,
      policy: policy,
    );
  }

  bool _canRegisterTool(
    AgentToolPermissionDescriptor descriptor,
    AgentPermissionPolicy policy,
  ) {
    final mode = policy.modeFor(descriptor.domain);
    if (mode == AgentAccessMode.blocked) return false;
    return mode != AgentAccessMode.readOnly ||
        descriptor.operation == AgentPermissionOperation.read;
  }

  static const _canvasToolNames = {
    'get_prompt_state',
    'set_positive_prompt',
    'set_negative_prompt',
    'get_generation_settings',
    'get_generation_source_image',
    'set_generation_source_image',
    'clear_generation_source_image',
    'open_generation_image_workflow',
    'select_generated_image',
    'deliver_local_generation_images',
  };
}
