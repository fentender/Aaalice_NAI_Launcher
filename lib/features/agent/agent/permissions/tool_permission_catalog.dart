import 'agent_permission.dart';

class AgentToolPermissionDescriptor {
  const AgentToolPermissionDescriptor({
    required this.toolName,
    required this.domain,
    required this.operation,
    this.mayConsumeAnlas = false,
    this.deletesStoredData = false,
    this.alwaysConfirm = false,
  });

  final String toolName;
  final AgentPermissionDomain domain;
  final AgentPermissionOperation operation;
  final bool mayConsumeAnlas;

  /// Permanently removes persisted user data, as opposed to page state.
  final bool deletesStoredData;
  final bool alwaysConfirm;
  AgentPermissionDomain? get _additionalDomain => null;

  (AgentPermissionDomain, AgentPermissionDecision) access(
    AgentPermissionPolicy policy,
  ) {
    final primary = policy.decide(domain, operation);
    final additional = _additionalDomain;
    if (primary == AgentPermissionDecision.block || additional == null) {
      return (domain, primary);
    }
    final secondary = policy.decide(additional, operation);
    return switch (secondary) {
      AgentPermissionDecision.block ||
      AgentPermissionDecision.ask => (additional, secondary),
      _ => (domain, primary),
    };
  }
}

class AgentToolRegistration extends AgentToolPermissionDescriptor {
  const AgentToolRegistration({
    required super.toolName,
    required super.domain,
    required super.operation,
    required this.effect,
    required this.target,
    super.deletesStoredData,
    super.alwaysConfirm,
    this.fileReadArgument,
    this.additionalWriteDomain,
  });

  final AgentToolEffect effect;
  final AgentToolTarget target;
  final String? fileReadArgument;
  final AgentPermissionDomain? additionalWriteDomain;

  @override
  AgentPermissionDomain? get _additionalDomain =>
      effect == AgentToolEffect.highImpact
      ? AgentPermissionDomain.highImpact
      : additionalWriteDomain;
}

/// Complete, immutable permission metadata for a known set of tools.
class AgentToolPermissionCatalog {
  AgentToolPermissionCatalog({
    required Iterable<String> toolNames,
    required Iterable<AgentToolPermissionDescriptor> descriptors,
  }) : _byName = _build(toolNames, descriptors);

  final Map<String, AgentToolPermissionDescriptor> _byName;

  Iterable<String> get toolNames => _byName.keys;

  AgentToolPermissionDescriptor descriptorFor(String toolName) {
    final descriptor = _byName[toolName];
    if (descriptor == null) {
      throw StateError('Tool "$toolName" has no permission descriptor.');
    }
    return descriptor;
  }

  AgentPermissionDecision decide({
    required String toolName,
    required AgentPermissionPolicy policy,
    int? estimatedAnlas,
    int? chargeConfirmThreshold,
  }) {
    final descriptor = descriptorFor(toolName);
    final (_, policyDecision) = descriptor.access(policy);
    if (descriptor.mayConsumeAnlas &&
        estimatedAnlas != null &&
        estimatedAnlas < 0) {
      return AgentPermissionDecision.block;
    }
    if (policy.skipApprovals) return policyDecision;
    // 其他策略仍需单独批准持久数据删除和要求逐次确认的工具。
    final ordinaryDecision =
        (descriptor.deletesStoredData || descriptor.alwaysConfirm) &&
            policyDecision == AgentPermissionDecision.allow
        ? AgentPermissionDecision.ask
        : policyDecision;
    if (ordinaryDecision == AgentPermissionDecision.block ||
        !descriptor.mayConsumeAnlas) {
      return ordinaryDecision;
    }
    if (estimatedAnlas == 0) return ordinaryDecision;
    return _decideCharge(
      chargeApproval: policy.chargeApproval,
      ordinaryDecision: ordinaryDecision,
      estimatedAnlas: estimatedAnlas,
      chargeConfirmThreshold: chargeConfirmThreshold,
    );
  }

  /// [estimatedAnlas] is positive or unknown here; [chargeConfirmThreshold]
  /// is null when the high-cost warning is off.
  static AgentPermissionDecision _decideCharge({
    required AgentChargeApproval chargeApproval,
    required AgentPermissionDecision ordinaryDecision,
    required int? estimatedAnlas,
    required int? chargeConfirmThreshold,
  }) {
    final waived = switch (chargeApproval) {
      AgentChargeApproval.confirmEach => false,
      AgentChargeApproval.confirmAtThreshold =>
        estimatedAnlas != null &&
            (chargeConfirmThreshold == null ||
                estimatedAnlas < chargeConfirmThreshold),
    };
    // Waiving the charge must not also waive a write the domain still asks for.
    return waived ? ordinaryDecision : AgentPermissionDecision.confirmCharge;
  }

  static Map<String, AgentToolPermissionDescriptor> _build(
    Iterable<String> toolNames,
    Iterable<AgentToolPermissionDescriptor> descriptors,
  ) {
    final expected = <String>{};
    for (final name in toolNames) {
      _validateName(name);
      if (!expected.add(name)) {
        throw ArgumentError.value(name, 'toolNames', 'Duplicate tool name');
      }
    }

    final result = <String, AgentToolPermissionDescriptor>{};
    for (final descriptor in descriptors) {
      _validateName(descriptor.toolName);
      if (!expected.contains(descriptor.toolName)) {
        throw ArgumentError.value(
          descriptor.toolName,
          'descriptors',
          'Descriptor refers to an unknown tool',
        );
      }
      if (result.containsKey(descriptor.toolName)) {
        throw ArgumentError.value(
          descriptor.toolName,
          'descriptors',
          'Duplicate permission descriptor',
        );
      }
      result[descriptor.toolName] = descriptor;
    }

    final missing = expected.difference(result.keys.toSet());
    if (missing.isNotEmpty) {
      throw ArgumentError(
        'Missing permission descriptors for: ${missing.toList()..sort()}',
      );
    }
    return Map.unmodifiable(result);
  }

  static void _validateName(String name) {
    if (name.trim().isEmpty) {
      throw ArgumentError.value(name, 'toolName', 'Must not be empty');
    }
  }
}

typedef _Domain = AgentPermissionDomain;
typedef _Operation = AgentPermissionOperation;
typedef _Effect = AgentToolEffect;
typedef _Target = AgentToolTarget;

class _ToolDeclaration {
  const _ToolDeclaration(
    this.domain,
    this.operation,
    this.effect,
    this.target, {
    this.deletes = false,
    this.confirms = false,
    this.fileReadArgument,
    this.editsSharedPrompts = false,
  });

  final _Domain domain;
  final _Operation operation;
  final _Effect effect;
  final _Target target;
  final bool deletes;
  final bool confirms;
  final String? fileReadArgument;
  final bool editsSharedPrompts;
}

/// 工具注册使用精确协议名。新工具需要声明目标、影响和授权条件。
AgentToolRegistration describeAgentToolPermission(
  String toolName, {
  bool usesSharedCanvas = true,
}) {
  final declaration = switch (toolName) {
    'ask_user_question' => const _ToolDeclaration(
      _Domain.status,
      _Operation.read,
      _Effect.query,
      _Target.application,
    ),
    'get_application_context' => const _ToolDeclaration(
      _Domain.appNavigation,
      _Operation.read,
      _Effect.query,
      _Target.application,
    ),
    'navigate_application' => const _ToolDeclaration(
      _Domain.appNavigation,
      _Operation.execute,
      _Effect.editCreation,
      _Target.application,
    ),
    'select_generated_image' => const _ToolDeclaration(
      _Domain.appNavigation,
      _Operation.execute,
      _Effect.editCreation,
      _Target.sharedCanvas,
    ),
    'read_skill' ||
    'read_skill_resource' ||
    'get_skill_diagnostics' => const _ToolDeclaration(
      _Domain.skills,
      _Operation.read,
      _Effect.query,
      _Target.skills,
    ),
    'reload_skills' => const _ToolDeclaration(
      _Domain.skills,
      _Operation.update,
      _Effect.configureApplication,
      _Target.skills,
    ),
    'read' => const _ToolDeclaration(
      _Domain.file,
      _Operation.read,
      _Effect.query,
      _Target.files,
    ),
    'save_generated_image' => const _ToolDeclaration(
      _Domain.file,
      _Operation.create,
      _Effect.highImpact,
      _Target.files,
    ),
    'copy_generated_image_to_clipboard' ||
    'send_generated_image_to_krita' => const _ToolDeclaration(
      _Domain.externalActions,
      _Operation.execute,
      _Effect.highImpact,
      _Target.externalApplication,
    ),
    'web_read' || 'web_search' => const _ToolDeclaration(
      _Domain.web,
      _Operation.read,
      _Effect.query,
      _Target.web,
    ),
    'get_prompt_state' => const _ToolDeclaration(
      _Domain.prompt,
      _Operation.read,
      _Effect.query,
      _Target.sharedCanvas,
    ),
    'set_positive_prompt' || 'set_negative_prompt' => const _ToolDeclaration(
      _Domain.prompt,
      _Operation.update,
      _Effect.editCreation,
      _Target.sharedCanvas,
    ),
    'get_creation_tags' => const _ToolDeclaration(
      _Domain.prompt,
      _Operation.read,
      _Effect.query,
      _Target.boundCreation,
    ),
    'set_creation_prompt' ||
    'edit_creation_tags' ||
    'draw_canvas_random_tags' => const _ToolDeclaration(
      _Domain.prompt,
      _Operation.update,
      _Effect.editCreation,
      _Target.boundCreation,
    ),
    'save_creation_preset' ||
    'save_creation_category' ||
    'draw_category_icon' => const _ToolDeclaration(
      _Domain.prompt,
      _Operation.update,
      _Effect.manageResources,
      _Target.boundCreation,
    ),
    'create_creation_library' => const _ToolDeclaration(
      _Domain.prompt,
      _Operation.create,
      _Effect.manageResources,
      _Target.boundCreation,
    ),
    'suggest_local_prompts' => const _ToolDeclaration(
      _Domain.inpaint,
      _Operation.read,
      _Effect.query,
      _Target.boundCreation,
    ),
    'preview_generation_models' ||
    'list_canvas_loras' => const _ToolDeclaration(
      _Domain.generation,
      _Operation.read,
      _Effect.query,
      _Target.boundCreation,
    ),
    'update_generation_target' || 'set_canvas_loras' => const _ToolDeclaration(
      _Domain.generation,
      _Operation.update,
      _Effect.editCreation,
      _Target.boundCreation,
    ),
    'submit_generation_target' => const _ToolDeclaration(
      _Domain.generation,
      _Operation.execute,
      _Effect.generationAndQueue,
      _Target.boundCreation,
    ),
    'get_generation_settings' ||
    'get_generation_source_image' => const _ToolDeclaration(
      _Domain.generation,
      _Operation.read,
      _Effect.query,
      _Target.sharedCanvas,
    ),
    'set_generation_source_image' => const _ToolDeclaration(
      _Domain.generation,
      _Operation.update,
      _Effect.editCreation,
      _Target.sharedCanvas,
      fileReadArgument: 'image_path',
    ),
    'switch_generation_model' => const _ToolDeclaration(
      _Domain.generation,
      _Operation.update,
      _Effect.editCreation,
      _Target.sharedCanvas,
    ),
    'open_generation_image_workflow' => const _ToolDeclaration(
      _Domain.generation,
      _Operation.execute,
      _Effect.editCreation,
      _Target.sharedCanvas,
    ),
    'clear_generation_source_image' => const _ToolDeclaration(
      _Domain.generation,
      _Operation.delete,
      _Effect.editCreation,
      _Target.sharedCanvas,
    ),
    'list_generation_models' => const _ToolDeclaration(
      _Domain.generation,
      _Operation.read,
      _Effect.query,
      _Target.sharedCanvas,
    ),
    'list_local_generation_capabilities' => const _ToolDeclaration(
      _Domain.generation,
      _Operation.read,
      _Effect.query,
      _Target.computerWorkflow,
    ),
    'run_local_generation' => const _ToolDeclaration(
      _Domain.generation,
      _Operation.execute,
      _Effect.generationAndQueue,
      _Target.computerWorkflow,
      editsSharedPrompts: true,
    ),
    'get_local_generation_task' => const _ToolDeclaration(
      _Domain.generation,
      _Operation.read,
      _Effect.query,
      _Target.computerTask,
    ),
    'cancel_local_generation_task' => const _ToolDeclaration(
      _Domain.generation,
      _Operation.execute,
      _Effect.generationAndQueue,
      _Target.computerTask,
    ),
    'get_recent_images' ||
    'inspect_images' ||
    'display_images' ||
    'inspect_local_generation_images' => const _ToolDeclaration(
      _Domain.generation,
      _Operation.read,
      _Effect.query,
      _Target.generatedImages,
    ),
    'interrogate_image' => const _ToolDeclaration(
      _Domain.generation,
      _Operation.read,
      _Effect.query,
      _Target.generatedImages,
      fileReadArgument: 'path',
    ),
    'deliver_local_generation_images' => const _ToolDeclaration(
      _Domain.generation,
      _Operation.execute,
      _Effect.manageResources,
      _Target.sharedCanvas,
    ),
    'upscale_image' => const _ToolDeclaration(
      _Domain.generation,
      _Operation.update,
      _Effect.generationAndQueue,
      _Target.generatedImages,
      fileReadArgument: 'image_path',
    ),
    'get_generation_status' ||
    'inspect_generation_queue' ||
    'inspect_generation_queue_task' => const _ToolDeclaration(
      _Domain.generationQueue,
      _Operation.read,
      _Effect.query,
      _Target.generationQueue,
    ),
    'enqueue_current_canvas' => const _ToolDeclaration(
      _Domain.generationQueue,
      _Operation.create,
      _Effect.generationAndQueue,
      _Target.sharedCanvas,
      confirms: true,
    ),
    'prepare_generation_queue_execution' => const _ToolDeclaration(
      _Domain.generationQueue,
      _Operation.create,
      _Effect.generationAndQueue,
      _Target.generationQueue,
    ),
    'reorder_generation_queue_task' ||
    'start_generation_queue' ||
    'pause_generation_queue' ||
    'resume_generation_queue' ||
    'stop_generation_queue' ||
    'retry_failed_generation_queue_task' ||
    'retry_all_failed_generation_queue_tasks' => const _ToolDeclaration(
      _Domain.generationQueue,
      _Operation.update,
      _Effect.generationAndQueue,
      _Target.generationQueue,
    ),
    'delete_generation_queue_task' ||
    'clear_failed_generation_queue_tasks' => const _ToolDeclaration(
      _Domain.generationQueue,
      _Operation.delete,
      _Effect.highImpact,
      _Target.generationQueue,
      deletes: true,
    ),
    'clear_completed_generation_queue_tasks' => const _ToolDeclaration(
      _Domain.generationQueue,
      _Operation.delete,
      _Effect.highImpact,
      _Target.generationQueue,
    ),
    'search_tags' ||
    'list_fixed_tags' ||
    'list_tag_library_entries' ||
    'get_tag_library_entry' ||
    'list_tag_library_categories' => const _ToolDeclaration(
      _Domain.tagAndFixedTags,
      _Operation.read,
      _Effect.query,
      _Target.promptLibrary,
    ),
    'create_fixed_tag' ||
    'create_tag_library_entry' ||
    'create_tag_library_category' => const _ToolDeclaration(
      _Domain.tagAndFixedTags,
      _Operation.create,
      _Effect.manageResources,
      _Target.promptLibrary,
    ),
    'add_fixed_tag_from_library' ||
    'update_fixed_tag' ||
    'toggle_fixed_tag_enabled' ||
    'reorder_fixed_tag' ||
    'update_tag_library_entry' ||
    'toggle_tag_library_favorite' ||
    'update_tag_library_category' => const _ToolDeclaration(
      _Domain.tagAndFixedTags,
      _Operation.update,
      _Effect.manageResources,
      _Target.promptLibrary,
    ),
    'delete_fixed_tag' ||
    'delete_tag_library_entry' ||
    'delete_tag_library_category' => const _ToolDeclaration(
      _Domain.tagAndFixedTags,
      _Operation.delete,
      _Effect.highImpact,
      _Target.promptLibrary,
      deletes: true,
    ),
    'search_local_gallery' ||
    'get_local_gallery_detail' => const _ToolDeclaration(
      _Domain.localGallery,
      _Operation.read,
      _Effect.query,
      _Target.localLibrary,
    ),
    'toggle_local_gallery_favorite' ||
    'set_generated_image_favorite' => const _ToolDeclaration(
      _Domain.localGallery,
      _Operation.update,
      _Effect.manageResources,
      _Target.localLibrary,
    ),
    'list_online_gallery_sources' ||
    'browse_online_gallery' ||
    'search_online_gallery' ||
    'get_online_gallery_detail' => const _ToolDeclaration(
      _Domain.onlineGallery,
      _Operation.read,
      _Effect.query,
      _Target.onlineLibrary,
    ),
    'toggle_online_gallery_favorite' => const _ToolDeclaration(
      _Domain.onlineGallery,
      _Operation.update,
      _Effect.manageResources,
      _Target.onlineLibrary,
    ),
    'search_memory' || 'read_memory' => const _ToolDeclaration(
      _Domain.memory,
      _Operation.read,
      _Effect.query,
      _Target.application,
    ),
    'save_memory' => const _ToolDeclaration(
      _Domain.memory,
      _Operation.create,
      _Effect.manageResources,
      _Target.application,
    ),
    'update_memory' => const _ToolDeclaration(
      _Domain.memory,
      _Operation.update,
      _Effect.manageResources,
      _Target.application,
    ),
    'delete_memory' => const _ToolDeclaration(
      _Domain.memory,
      _Operation.delete,
      _Effect.manageResources,
      _Target.application,
      deletes: true,
    ),
    _ => throw StateError('Tool "$toolName" has no permission descriptor.'),
  };
  return AgentToolRegistration(
    toolName: toolName,
    domain: declaration.domain,
    operation: declaration.operation,
    effect: declaration.effect,
    target: declaration.target,
    deletesStoredData: declaration.deletes,
    alwaysConfirm: declaration.confirms,
    fileReadArgument: declaration.fileReadArgument,
    additionalWriteDomain: declaration.editsSharedPrompts && usesSharedCanvas
        ? AgentPermissionDomain.prompt
        : null,
  );
}

AgentPermissionPolicy agentPermissionPolicy({
  required bool safeMode,
  required bool fullAccess,
  bool skipApprovals = false,
  AgentChargeApproval chargeApproval = AgentChargeApproval.confirmEach,
  Map<AgentPermissionDomain, AgentAccessMode> domainOverrides = const {},
}) {
  assert(
    fullAccess || chargeApproval == AgentChargeApproval.confirmEach,
    'Unattended charges require full access.',
  );
  final mode = fullAccess
      ? AgentAccessMode.allowWrite
      : safeMode
      ? AgentAccessMode.readOnly
      : AgentAccessMode.askBeforeWrite;
  final unattended = fullAccess && !safeMode && skipApprovals;
  return AgentPermissionPolicy(
    {
      for (final domain in AgentPermissionDomain.values)
        // 普通模式允许运行内整理记忆。用户仍可单独收紧该领域，删除沿用数据保护。
        if (domain == AgentPermissionDomain.memory)
          domain: safeMode
              ? (domainOverrides[domain] == AgentAccessMode.blocked
                    ? AgentAccessMode.blocked
                    : AgentAccessMode.readOnly)
              : domainOverrides[domain] ?? AgentAccessMode.allowWrite
        else
          domain: switch (domainOverrides[domain]) {
            AgentAccessMode.askBeforeWrite when unattended => mode,
            final override? when override.index < mode.index => override,
            _ => mode,
          },
    },
    chargeApproval: chargeApproval,
    skipApprovals: unattended,
  );
}
