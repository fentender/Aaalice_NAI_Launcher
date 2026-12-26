import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../features/agent/agent/agent_types.dart';
import '../../../../features/agent/agent/permissions/permissions.dart';
import '../../../core/mcp/mcp_image_http_endpoint.dart';
import '../../../../features/agent/agent_chat/services/agent_image_observation_ledger.dart';
import '../../../../features/agent/agent_chat/services/agent_resource_resolver.dart';
import '../../../../features/agent/agent_chat/services/agent_tool_registry_builder.dart';
import '../../../../features/agent/agent_chat/services/agent_user_question_controller.dart';
import '../../../../features/agent/agent_chat/services/defined_agent_tool.dart';
import '../../../../features/agent/memory/agent_memory_store.dart';
import '../../../../features/queue/agent_chat/services/queue_toolbox.dart';
import '../../../../features/prompt/data/models/prompt_assistant/prompt_assistant_models.dart';
import '../../../../features/settings/providers/share_image_settings_provider.dart';
import 'mcp_image_response_service.dart';
import 'mcp_image_tool_descriptions.dart';
import 'mcp_tool_session_scope.dart';

/// 外部 MCP 客户端可见的工具面。
abstract final class McpExternalToolSurface {
  /// 排除依赖内置聊天交互、应用配对电脑的工具和外部客户端自带的检索与技能。
  static const Set<String> excludedToolNames = {
    'ask_user_question',
    'enqueue_current_canvas',
    'list_local_generation_capabilities',
    'run_local_generation',
    'get_local_generation_task',
    'cancel_local_generation_task',
    'inspect_local_generation_images',
    'deliver_local_generation_images',
    'read',
    'read_skill',
    'read_skill_resource',
    'get_skill_diagnostics',
    'reload_skills',
    'web_search',
    'web_read',
  };

  /// 保留注册顺序，让 `tools/list` 在同一权限模式下逐次一致。
  static AgentToolRegistry filter(AgentToolRegistry registry) {
    final tools = [
      for (final tool in registry.tools)
        if (!excludedToolNames.contains(tool.name))
          if (_descriptionFor(tool) case final description?)
            DefinedAgentTool(
              name: tool.name,
              label: tool.label,
              description: description,
              parameters: _parametersFor(tool.name, tool.parameters),
              executionModeOverride: tool.executionMode,
              prepare: tool.prepareArguments,
              executeWithControl: tool.execute,
            )
          else
            tool,
    ];
    final blockedTools = registry.blockedTools
        .where((tool) => !excludedToolNames.contains(tool.name))
        .toList();
    final registeredTools = [...tools, ...blockedTools];
    return AgentToolRegistry(
      tools: tools,
      blockedTools: blockedTools,
      catalog: AgentToolPermissionCatalog(
        toolNames: registeredTools.map((tool) => tool.name),
        descriptors: registeredTools.map(
          (tool) => registry.catalog.descriptorFor(tool.name),
        ),
      ),
      policy: registry.policy,
    );
  }

  static String? _descriptionFor(AgentTool tool) =>
      mcpImageToolDescriptions[tool.name];

  static Map<String, dynamic> _parametersFor(
    String name,
    Map<String, dynamic> parameters,
  ) => {
    ...parameters,
    'properties': {
      ...parameters['properties'] as Map<String, dynamic>,
      if (McpImageResponseService.displayTools.contains(name)) ...{
        'include_display_file': {
          'type': 'boolean',
          'description':
              'Include a safe same-machine display-cache file. Defaults to true for Codex and link-only clients, false otherwise.',
        },
        'include_display_url': {
          'type': 'boolean',
          'description':
              'Include a temporary same-machine HTTP display reference. Defaults to true for every client.',
        },
      },
    },
  };
}

/// 为外部 MCP 客户端组装第二套工具注册表，复用聊天端同一份工具与权限目录，
/// 但换上不依赖聊天会话的替身依赖。
class McpExternalToolRegistryFactory {
  McpExternalToolRegistryFactory({
    required Ref ref,
    required Directory supportDir,
    required String workspaceDir,
    required bool Function() isHostAlive,
    AgentImageObservationLedger? observationLedger,
    McpImageDisplayPublisher? publishDisplayImage,
  }) : _isHostAlive = isHostAlive {
    final resolver = AgentResourceResolver.withDraftHistory(ref, supportDir);
    imageResponses = McpImageResponseService(
      resolve: resolver.resolve,
      validate: resolver.validateImageResource,
      publishDisplayImage: publishDisplayImage,
      shouldStripMetadata: () {
        if (!_isHostAlive()) throw StateError('MCP host is unavailable');
        return ref
            .read(shareImageSettingsProvider)
            .effectiveStripMetadataForCopyAndDrag;
      },
    );
    _builder = AgentToolRegistryBuilder(
      ref: ref,
      workspaceDir: workspaceDir,
      protectedDirectory: () => AgentMemoryStore.directoryPath(supportDir),
      skills: const {},
      skillDiagnostics: const [],
      reloadSkills: () async => 0,
      resourceResolver: resolver,
      queueRuntime: QueueControlRuntime(),
      activeSessionId: _resolveSessionId,
      observationLedger: observationLedger,
      isMounted: _isHostAlive,
      messages: () => const [],
      questionController: AgentUserQuestionController(onChanged: (_) {}),
      prepareImageExport: imageResponses.prepareExportImage,
    );
  }

  /// 只在工具跑在任何 `tools/call` 之外时兜底：正常路径一律用传输会话 id，
  /// 否则一个客户端看过的图会替另一个客户端放行坐标敏感操作。
  static const String _unscopedSessionId = 'mcp';

  static String _resolveSessionId() =>
      McpToolSessionScope.currentSessionId ?? _unscopedSessionId;

  final bool Function() _isHostAlive;
  late final AgentToolRegistryBuilder _builder;
  late final McpImageResponseService imageResponses;

  AgentToolRegistry build(AgentPermissionMode mode) {
    return McpExternalToolSurface.filter(_builder.build(permissionMode: mode));
  }
}
