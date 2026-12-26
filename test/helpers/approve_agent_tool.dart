import 'dart:async';
import 'dart:convert';

import 'package:nai_launcher/features/agent/agent/agent.dart';
import 'package:nai_launcher/features/agent/agent/audit/audit_sink.dart';
import 'package:nai_launcher/features/agent/agent/permissions/permissions.dart';
import 'package:nai_launcher/features/agent/agent/validate_tool_arguments.dart';
import 'package:nai_launcher/features/agent/agent_chat/providers/agent_chat_state.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/agent_prepared_file_targets.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/agent_tool_permission_controller.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/agent_tool_registry_builder.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/defined_agent_tool.dart';

Future<AgentToolResult> executeApprovedAgentTool(
  AgentTool tool,
  String id,
  Map<String, dynamic> args, {
  bool approve = true,
  bool fullAccess = true,
  bool skipApprovals = false,
  Map<AgentPermissionDomain, AgentAccessMode> domainOverrides = const {},
  FutureOr<void> Function(AgentToolApprovalRequest)? onApproval,
  AbortSignal? signal,
  AgentToolRegistry? registry,
}) async {
  late final AgentToolPermissionController controller;
  Object? approvalError;
  StackTrace? approvalStack;
  controller = AgentToolPermissionController(
    auditSink: MemoryAgentAuditSink(),
    estimateAnlas: (_, _) async => null,
    describeFileTargets: preparedFileTargets,
    chargeConfirmThreshold: () => null,
    isMounted: () => true,
    onApprovalChanged: (request) {
      if (request == null) return;
      scheduleMicrotask(() async {
        try {
          await onApproval?.call(request);
        } catch (error, stack) {
          approvalError = error;
          approvalStack = stack;
        } finally {
          controller.resolveApproval(
            request.responseId,
            approve && approvalError == null,
          );
        }
      });
    },
  );
  controller.configure(
    registry ??
        AgentToolRegistry(
          tools: [tool],
          catalog: AgentToolPermissionCatalog(
            toolNames: [tool.name],
            descriptors: [describeAgentToolPermission(tool.name)],
          ),
          policy: agentPermissionPolicy(
            safeMode: false,
            fullAccess: fullAccess,
            skipApprovals: skipApprovals,
            domainOverrides: domainOverrides,
          ),
        ),
  );
  final call = ToolCallContent(id: id, name: tool.name, arguments: args);
  final validated = validateToolArguments(tool, call);
  final assistant = AssistantMessage(
    content: [call],
    stopReason: StopReason.toolUse,
  );
  try {
    final decision = await controller.beforeToolCall(
      BeforeToolCallContext(
        assistantMessage: assistant,
        toolCall: call,
        args: validated,
        context: AgentContext(
          systemPrompt: '',
          messages: const [],
          tools: [tool],
        ),
      ),
      signal,
    );
    if (approvalError case final error?) {
      Error.throwWithStackTrace(error, approvalStack!);
    }
    if (decision?.block == true) {
      final reason = decision!.reason!;
      if (reason.startsWith('{')) {
        return AgentToolResult(
          content: [ToolResultTextContent(reason)],
          details: jsonDecode(reason),
          isError: true,
        );
      }
      return agentToolError('permission_denied', reason);
    }
    return await tool.execute(id, validated, signal);
  } finally {
    controller.dispose();
  }
}
