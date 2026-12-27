import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/agent.dart';
import '../../agent/harness/env/dart_io_execution_env.dart';
import '../../agent/harness/harness_types.dart';
import '../../agent/harness/skills.dart';
import '../../agent/permissions/permissions.dart';
import '../../../prompt/data/models/prompt_assistant/prompt_assistant_models.dart';
import '../../../prompt/prompt_assistant/providers/web_access_provider.dart';
import '../../../../desktop/presentation/providers/krita/krita_bridge_notifier.dart';
import '../../../../app/routing/app_navigation.dart';
import '../../../../app/routing/app_routes.dart';
import 'agent_image_observation_ledger.dart';
import 'agent_attached_image.dart';
import 'agent_image_source_loader.dart';
import 'agent_resource_resolver.dart';
import 'application_context_toolbox.dart';
import '../../../creation/agent_chat/services/creation_command.dart';
import 'defined_agent_tool.dart';
import 'execution_toolbox.dart';
import '../../../prompt/agent_chat/services/fixed_tags_toolbox.dart';
import '../../../library/agent_chat/services/gallery_toolbox.dart';
import 'generated_image_export_writer.dart';
import '../../../library/agent_chat/services/generation_image_favorite_toolbox.dart';
import 'generation_image_read_contract.dart';
import '../../../../app/composition/workflows/agent_generation_image_workflow_launcher.dart';
import '../../../creation/agent_chat/services/generation_image_workflow_service.dart';
import '../../../creation/agent_chat/services/generation_image_workflow_toolbox.dart';
import '../../../generation/agent_chat/services/generation_resource_toolbox.dart';
import 'generation_save_path_exporter.dart';
import 'generation_save_path_validator.dart';
import '../../../generation/agent_chat/services/generation_toolbox.dart';
import 'generation_workspace_path_resolver.dart';
import 'image_resource_action_service.dart';
import 'image_resource_action_toolbox.dart';
import '../../../generation/agent_chat/services/image_upscale_toolbox.dart';
import 'image_presentation_toolbox.dart';
import '../../../generation/agent_chat/services/local_generation_toolbox.dart';
import '../../../generation/providers/generation/local_generation_controller.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../../prompt/agent_chat/services/prompt_toolbox.dart';
import 'skill_toolbox.dart';
import '../../../queue/agent_chat/services/queue_toolbox.dart';
import '../../../prompt/agent_chat/services/tag_toolbox.dart';
import '../../../prompt/agent_chat/services/tag_library_toolbox.dart';
import 'web_access_toolbox.dart';
import 'agent_user_question_controller.dart';
import 'user_question_toolbox.dart';
import '../../memory/agent_memory_toolbox.dart';

class AgentToolRegistry {
  const AgentToolRegistry({
    required this.tools,
    required this.catalog,
    required this.policy,
    this.canvasPolicy,
    this.blockedTools = const [],
    this.unavailableCanvasTools = const {},
  });

  final List<AgentTool> tools;
  final AgentToolPermissionCatalog catalog;
  final AgentPermissionPolicy policy;
  final AgentPermissionPolicy? canvasPolicy;
  final List<AgentTool> blockedTools;
  final Map<String, ({String? replacement, String message})>
  unavailableCanvasTools;

  // 执行入口识别受限工具并解释拒绝原因，工具列表仍只展示可用项。
  List<AgentTool> get dispatchTools => [...tools, ...blockedTools];

  bool trustsCanvasTool(AgentToolPermissionDescriptor descriptor) =>
      canvasPolicy != null &&
      descriptor is AgentToolRegistration &&
      descriptor.target == AgentToolTarget.boundCreation &&
      descriptor.fileReadArgument == null &&
      !descriptor.mayConsumeAnlas &&
      !descriptor.alwaysConfirm &&
      !descriptor.deletesStoredData &&
      (descriptor.effect == AgentToolEffect.editCreation ||
          descriptor.effect == AgentToolEffect.generationAndQueue);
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
    String Function()? protectedDirectory,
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
       _protectedDirectory = protectedDirectory,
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
  final String Function()? _protectedDirectory;

  /// 跨 build() 保留：权限模式切换不该抹掉本会话已经看过的图。
  final AgentImageObservationLedger _observationLedger;

  void retainDeliveryTarget(String? target) {
    _imageUpscaleToolbox?.retainDeliveryTarget(target);
  }

  void forgetDeliverySession(String sessionId) {
    _imageUpscaleToolbox?.forgetDeliverySession(sessionId);
  }

  Future<void> _forgetDeliveryTarget(String target) async {
    _imageUpscaleToolbox?.forgetDeliveryTarget(target);
    await _ref.read(localGenerationProvider).invalidateAgentTarget(target);
  }

  AgentToolRegistry build({
    CreationCommand? creation,
    bool canvasConversation = false,
    bool artwork = false,
    bool artworkConversation = false,
    required AgentPermissionMode permissionMode,
    bool skipApprovals = false,
    bool webAccessEnabled = false,
    Map<AgentPermissionDomain, AgentAccessMode> domainOverrides = const {},
    AgentMemoryToolbox? memory,
  }) {
    final fullAccess = permissionMode.grantsFullAccess;
    final canvas =
        !artwork &&
        (canvasConversation || creation?.boundNewImageCanvas == true);
    final resourceResolver = _resourceResolver;
    final protectedDirectory = _protectedDirectory?.call();
    Uint8List? readAttachedImage(int index) =>
        readAgentAttachedImage(_messages(), index);

    final pathResolver = GenerationWorkspacePathResolver(
      workspaceDir: _workspaceDir,
      allowOutsideWorkspace: fullAccess,
      protectedDirectory: protectedDirectory,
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
      onPairingRejected: _forgetDeliveryTarget,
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
      onSaved: (id) => _ref
          .read(imageGenerationNotifierProvider.notifier)
          .manageTemporaryImages(exported: {id}),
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
        protectedDirectory: protectedDirectory,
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
    final policy = agentPermissionPolicy(
      safeMode: permissionMode == AgentPermissionMode.safe,
      fullAccess: fullAccess,
      skipApprovals:
          skipApprovals && permissionMode == AgentPermissionMode.fullAccess,
      domainOverrides: domainOverrides,
      chargeApproval: permissionMode.autoApprovesCharges
          ? AgentChargeApproval.confirmAtThreshold
          : AgentChargeApproval.confirmEach,
    );
    final canvasPolicy =
        creation?.boundNewImageCanvas == true &&
            !artwork &&
            permissionMode != AgentPermissionMode.safe
        ? AgentPermissionPolicy(
            {
              ...policy.modes,
              for (final domain in [
                AgentPermissionDomain.prompt,
                AgentPermissionDomain.generation,
                AgentPermissionDomain.generationQueue,
              ])
                domain: domainOverrides[domain] ?? AgentAccessMode.allowWrite,
            },
            chargeApproval: policy.chargeApproval,
            skipApprovals: policy.skipApprovals,
          )
        : null;
    final queue = QueueToolbox(
      _ref,
      _queueRuntime,
      activeSessionId: _activeSessionId,
      skipApprovals: policy.skipApprovals,
    );
    final promptTools = PromptToolbox(_ref).tools();
    final applicationTools = ApplicationContextToolbox(_ref).tools();
    final generationTools = GenerationToolbox(
      _ref,
      workspaceDir: _workspaceDir,
      allowOutsideWorkspace: fullAccess,
      protectedDirectory: protectedDirectory,
      resourceResolver: resourceResolver,
      readAttachedImage: readAttachedImage,
    ).tools();
    final queueTools = queue.tools();
    final candidates = <AgentTool>[
      ...UserQuestionToolbox(_questionController).tools(),
      ...?memory?.tools(),
      if (creation != null) ...creation.tools(),
      if (canvas) ...[
        ...promptTools.where((tool) => tool.name == 'get_prompt_state'),
        ...applicationTools.where(
          (tool) => tool.name == 'get_application_context',
        ),
        ...generationTools.where(
          (tool) => const {
            'get_generation_status',
            'get_generation_settings',
            'list_generation_models',
          }.contains(tool.name),
        ),
        ...queueTools.where(
          (tool) => creation?.boundNewImageCanvas == true
              ? tool.name != 'enqueue_current_canvas'
              : const {
                  'inspect_generation_queue',
                  'inspect_generation_queue_task',
                }.contains(tool.name),
        ),
      ],
      if (!canvas && (creation == null || artworkConversation)) ...[
        ...promptTools,
        ...SkillToolbox(
          skills: _skills,
          skillDiagnostics: _skillDiagnostics,
          reloadSkills: _reloadSkills,
        ).tools(),
        ...ExecutionToolbox(
          _workspaceDir,
          allowOutsideWorkspace: fullAccess,
          protectedDirectory: protectedDirectory,
        ).tools(),
        ...generationTools,
        ...LocalGenerationToolbox(
          _ref,
          resolver: resourceResolver,
          readAttachedImage: readAttachedImage,
          readContract: readContract,
          activeSessionId: _activeSessionId,
          onPairingRejected: _forgetDeliveryTarget,
          useSharedCanvas: !artwork,
        ).tools(),
        ...queueTools,
        ...TagToolbox(_ref).tools(),
        ...applicationTools,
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
    ];
    final registrations =
        [
          for (final tool in candidates)
            (
              tool,
              describeAgentToolPermission(
                tool.name,
                usesSharedCanvas: !artwork,
              ),
            ),
        ].where((entry) {
          final (_, registration) = entry;
          return switch (registration.target) {
            AgentToolTarget.sharedCanvas => !artwork,
            AgentToolTarget.boundCreation => creation != null,
            _ => true,
          };
        }).toList();
    final catalog = AgentToolPermissionCatalog(
      toolNames: registrations.map((entry) => entry.$1.name),
      descriptors: registrations.map((entry) => entry.$2),
    );
    final unavailableCanvasTools = <String, ({String? replacement, String message})>{
      if (canvas) ...{
        'set_positive_prompt': (
          replacement: 'set_creation_prompt',
          message:
              '编辑画板正向草稿时请用 set_creation_prompt 的 positive 字段。独立方案请在 plans 中填写 positive。',
        ),
        'set_negative_prompt': (
          replacement: 'set_creation_prompt',
          message:
              '编辑画板负向草稿时请用 set_creation_prompt 的 negative 字段。独立方案请在 plans 中填写 negative。',
        ),
        'switch_generation_model': (
          replacement: 'update_generation_target',
          message: '修改当前画板模型请用 update_generation_target。',
        ),
        for (final name in ['enqueue_current_canvas', 'run_local_generation'])
          name: (
            replacement: 'submit_generation_target',
            message: '请用 submit_generation_target 提交画板方案，使用 count 或 plans。',
          ),
        if (creation == null)
          'submit_generation_target': (
            replacement: null,
            message: '当前操作没有可确认的画板绑定，不能提交。请核对现有工具回执和队列。',
          ),
      },
    };
    return AgentToolRegistry(
      tools: [
        for (final (tool, registration) in registrations)
          if (registration.access(policy).$2 != AgentPermissionDecision.block)
            // 任何工具都可能把图喂给模型，记录点放在注册表出口而不是某个工具内部。
            ImageObservingAgentTool(
              tool,
              ledger: _observationLedger,
              activeSessionId: _activeSessionId,
            ),
      ],
      blockedTools: [
        for (final (tool, registration) in registrations)
          if (registration.access(policy).$2 == AgentPermissionDecision.block)
            DefinedAgentTool(
              name: tool.name,
              label: tool.label,
              description: '',
              parameters: const {
                'type': 'object',
                'additionalProperties': true,
              },
              executeFn: (_, _) => throw StateError(
                'Blocked tool reached execution: ${tool.name}',
              ),
            ),
        for (final name in unavailableCanvasTools.keys)
          DefinedAgentTool(
            name: name,
            label: name,
            description: '',
            parameters: const {'type': 'object', 'additionalProperties': true},
            executeFn: (_, _) => throw StateError(
              'Unavailable canvas tool reached execution: $name',
            ),
          ),
      ],
      catalog: catalog,
      policy: policy,
      canvasPolicy: canvasPolicy,
      unavailableCanvasTools: unavailableCanvasTools,
    );
  }
}
