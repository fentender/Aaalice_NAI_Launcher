import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../../agent/agent.dart';
import '../../agent/audit/audit_event.dart';
import '../../agent/audit/audit_sink.dart';
import '../../agent/permissions/permissions.dart';
import '../../../../core/utils/app_logger.dart';
import '../providers/agent_chat_state.dart';
import 'agent_tool_registry_builder.dart';
import 'agent_image_observation_ledger.dart';
import 'defined_agent_tool.dart';

class AgentToolPermissionController {
  AgentToolPermissionController({
    required AgentAuditSink auditSink,
    required Future<int?> Function(String toolName, Map<String, dynamic> args)
    estimateAnlas,
    required List<String> Function(String toolName, Map<String, dynamic> args)
    describeFileTargets,
    required int? Function() chargeConfirmThreshold,
    required void Function(AgentToolApprovalRequest? request) onApprovalChanged,
    required bool Function() isMounted,
  }) : _auditSink = auditSink,
       _estimateAnlas = estimateAnlas,
       _describeFileTargets = describeFileTargets,
       _chargeConfirmThreshold = chargeConfirmThreshold,
       _onApprovalChanged = onApprovalChanged,
       _isMounted = isMounted;

  final AgentAuditSink _auditSink;
  final Future<int?> Function(String, Map<String, dynamic>) _estimateAnlas;
  final List<String> Function(String, Map<String, dynamic>)
  _describeFileTargets;
  // 调用时才读，保护模式阈值改动无需重建工具注册表。
  final int? Function() _chargeConfirmThreshold;
  final void Function(AgentToolApprovalRequest?) _onApprovalChanged;
  final bool Function() _isMounted;
  final Map<String, AgentPermissionDecision> _toolDecisions = {};

  AgentToolRegistry? _registry;
  Completer<bool>? _approvalCompleter;

  void configure(AgentToolRegistry registry) {
    _registry = registry;
  }

  bool advertises(String name) =>
      _registry!.tools.any((tool) => tool.name == name);

  Future<BeforeToolCallResult?> beforeToolCall(
    BeforeToolCallContext context,
    AbortSignal? signal,
  ) async {
    final registry = _registry;
    if (registry == null) {
      await writeAudit(
        id: '${context.toolCall.id}.decision',
        summary: '${context.toolCall.name} permission catalog unavailable',
        result: AgentPermissionDecision.block,
      );
      return const BeforeToolCallResult(
        block: true,
        reason: 'Agent tool permission catalog is unavailable.',
      );
    }
    if (registry.unavailableCanvasTools[context.toolCall.name]
        case final retired?) {
      final replacement = retired.replacement;
      final canCorrect = replacement != null && advertises(replacement);
      return BeforeToolCallResult.rejected(
        agentToolError(
          'canvas_tool_unavailable',
          replacement == null || canCorrect
              ? retired.message
              : '当前画板操作不可用。请使用本轮可见的工具核对状态。',
          details: {
            'accepted': false,
            'retryable': canCorrect,
            if (canCorrect) 'replacement': replacement,
          },
        ),
      );
    }
    final catalog = registry.catalog;
    final descriptor = catalog.descriptorFor(context.toolCall.name);
    final trustedCanvas = registry.trustsCanvasTool(descriptor);
    final permissionPolicy = trustedCanvas
        ? registry.canvasPolicy!
        : registry.policy;
    final args = context.args is Map<String, dynamic>
        ? Map<String, dynamic>.from(context.args as Map<String, dynamic>)
        : const <String, dynamic>{};
    final (accessDomain, accessDecision) = descriptor.access(permissionPolicy);
    if (accessDecision == AgentPermissionDecision.block) {
      return _denyAccess(context, accessDomain, descriptor.operation);
    }
    if (descriptor case AgentToolRegistration(fileReadArgument: final field?)) {
      if (args[field] is String &&
          permissionPolicy.decide(
                AgentPermissionDomain.file,
                AgentPermissionOperation.read,
              ) ==
              AgentPermissionDecision.block) {
        return _denyAccess(
          context,
          AgentPermissionDomain.file,
          AgentPermissionOperation.read,
        );
      }
    }
    Future<BeforeToolCallResult>? checkFileAccess(List<String> targets) {
      if (targets.isEmpty) return null;
      for (final domain in [
        AgentPermissionDomain.file,
        AgentPermissionDomain.highImpact,
      ]) {
        if (permissionPolicy.decide(domain, AgentPermissionOperation.create) ==
            AgentPermissionDecision.block) {
          return _denyAccess(context, domain, AgentPermissionOperation.create);
        }
      }
      return null;
    }

    final explicitFileTargets = _describeFileTargets(
      context.toolCall.name,
      args,
    );
    if (checkFileAccess(explicitFileTargets) case final denial?) return denial;
    int? estimatedAnlas;
    if (descriptor.mayConsumeAnlas) {
      estimatedAnlas = await _estimateAnlas(context.toolCall.name, args);
    }
    final validated = context.args;
    final registered = context.context.tools
        ?.where((tool) => tool.name == context.toolCall.name)
        .firstOrNull;
    final definition = switch (registered) {
      ImageObservingAgentTool(inner: final DefinedAgentTool tool) => tool,
      final DefinedAgentTool tool => tool,
      _ => null,
    };
    final plan = validated is Map<String, dynamic>
        ? await definition?.plan?.call(context.toolCall.id, validated, signal)
        : null;
    if (plan?.rejection case final rejected?) {
      if (!plan!.correctable) {
        await writeAudit(
          id: '${context.toolCall.id}.preparation',
          summary: '${context.toolCall.name} preparation rejected',
          result: AgentPermissionDecision.block,
        );
      }
      return BeforeToolCallResult.rejected(rejected);
    }
    final fileTargets = plan?.fileTargets.isNotEmpty == true
        ? plan!.fileTargets
        : explicitFileTargets;
    if (checkFileAccess(fileTargets) case final denial?) return denial;
    var decision = _decideWithFileTargets(
      catalog: catalog,
      policy: permissionPolicy,
      toolName: context.toolCall.name,
      estimatedAnlas: estimatedAnlas,
      fileTargets: fileTargets,
    );
    if (plan?.schedulesGeneration == true) {
      final queue = permissionPolicy.decide(
        AgentPermissionDomain.generationQueue,
        AgentPermissionOperation.create,
      );
      if (queue == AgentPermissionDecision.block) {
        return _denyAccess(
          context,
          AgentPermissionDomain.generationQueue,
          AgentPermissionOperation.create,
        );
      }
      decision = mergeDecisions(decision, queue);
    }
    // 多图和仅保存仍受队列领域约束。显式修改锁定字段沿用编辑计划的确认。
    if (plan?.requiresApproval == true &&
        !permissionPolicy.skipApprovals &&
        !(trustedCanvas && plan!.schedulesGeneration)) {
      decision = mergeDecisions(decision, AgentPermissionDecision.ask);
    }
    bool current() =>
        _isMounted() &&
        signal?.aborted != true &&
        identical(registry, _registry);
    BeforeToolCallResult? authorize() {
      final approvalExpired = !current();
      if (approvalExpired || plan?.current() == false) {
        if (plan?.onInvalidated case final diagnose? when !approvalExpired) {
          return BeforeToolCallResult.rejected(diagnose());
        }
        return const BeforeToolCallResult(
          block: true,
          reason: 'The prepared target or approval is no longer current.',
        );
      }
      if (plan != null) {
        definition!.bindInvocation(
          context.toolCall.id,
          validated as Map<String, dynamic>,
          plan,
          current: current,
        );
      }
      return null;
    }

    _toolDecisions[context.toolCall.id] = decision;
    await writeAudit(
      id: '${context.toolCall.id}.decision',
      summary:
          '${context.toolCall.name} ${descriptor.domain.name}/'
          '${descriptor.operation.name}'
          '${fileTargets.isEmpty ? '' : ' file/create'}',
      result: decision,
    );
    if (decision == AgentPermissionDecision.allow) {
      return authorize();
    }
    if (!current() || plan?.current() == false) return authorize();
    if (decision == AgentPermissionDecision.block) {
      return BeforeToolCallResult(
        block: true,
        reason: estimatedAnlas != null && estimatedAnlas < 0
            ? 'The Anlas cost of this call cannot be calculated, so it was '
                  'not sent; check the tool limits (for example the source '
                  'image size) and adjust the arguments.'
            : _permissionReason(accessDomain, descriptor.operation),
      );
    }
    final previousApproval = _approvalCompleter;
    if (previousApproval != null && !previousApproval.isCompleted) {
      previousApproval.complete(false);
    }
    final completer = Completer<bool>();
    _approvalCompleter = completer;
    final approvalId = plan == null ? null : const Uuid().v4();
    _activeApprovalToolCallId = approvalId ?? context.toolCall.id;
    _onApprovalChanged(
      AgentToolApprovalRequest(
        toolCallId: context.toolCall.id,
        toolName: context.toolCall.name,
        args: plan?.approvalArgs ?? args,
        estimatedAnlas: estimatedAnlas,
        fileTargets: fileTargets,
        approvalId: approvalId,
        permission: descriptor,
        hasPreparedArguments: plan?.approvalArgs != null,
      ),
    );

    void onAbort(String? _) {
      if (!completer.isCompleted) {
        completer.complete(false);
      }
    }

    signal?.addListener(onAbort);
    final approved = await completer.future;
    signal?.removeListener(onAbort);
    if (identical(_approvalCompleter, completer)) {
      _approvalCompleter = null;
      _activeApprovalToolCallId = null;
      if (_isMounted()) {
        _onApprovalChanged(null);
      }
    }
    await writeAudit(
      id: '${context.toolCall.id}.approval',
      summary: '${context.toolCall.name} user approval',
      result: approved
          ? AgentPermissionDecision.allow
          : AgentPermissionDecision.block,
    );
    if (!approved) _toolDecisions.remove(context.toolCall.id);
    return approved
        ? authorize()
        : const BeforeToolCallResult(
            block: true,
            reason: 'The user declined this tool call.',
          );
  }

  Future<BeforeToolCallResult> _denyAccess(
    BeforeToolCallContext context,
    AgentPermissionDomain domain,
    AgentPermissionOperation operation,
  ) async {
    final reason = _permissionReason(domain, operation);
    await writeAudit(
      id: '${context.toolCall.id}.decision',
      summary: '${context.toolCall.name} ${domain.name}/${operation.name}',
      result: AgentPermissionDecision.block,
      error: reason,
    );
    return BeforeToolCallResult(block: true, reason: reason);
  }

  String _permissionReason(
    AgentPermissionDomain domain,
    AgentPermissionOperation operation,
  ) =>
      'Permission denied: enable ${operation == AgentPermissionOperation.read ? 'read' : 'write'} '
      'access for ${domain.name} in Agent tool settings.';

  /// 放大工具的显式导出路径还需要文件写入与高影响操作授权。
  AgentPermissionDecision _decideWithFileTargets({
    required AgentToolPermissionCatalog catalog,
    required AgentPermissionPolicy policy,
    required String toolName,
    required int? estimatedAnlas,
    required List<String> fileTargets,
  }) {
    final decision = catalog.decide(
      toolName: toolName,
      policy: policy,
      estimatedAnlas: estimatedAnlas,
      chargeConfirmThreshold: _chargeConfirmThreshold(),
    );
    if (fileTargets.isEmpty) {
      return decision;
    }
    return mergeDecisions(
      decision,
      mergeDecisions(
        policy.decide(
          AgentPermissionDomain.file,
          AgentPermissionOperation.create,
        ),
        policy.decide(
          AgentPermissionDomain.highImpact,
          AgentPermissionOperation.create,
        ),
      ),
    );
  }

  @visibleForTesting
  static AgentPermissionDecision mergeDecisions(
    AgentPermissionDecision a,
    AgentPermissionDecision b,
  ) {
    if (a == AgentPermissionDecision.block ||
        b == AgentPermissionDecision.block) {
      return AgentPermissionDecision.block;
    }
    if (a == AgentPermissionDecision.confirmCharge ||
        b == AgentPermissionDecision.confirmCharge) {
      return AgentPermissionDecision.confirmCharge;
    }
    if (a == AgentPermissionDecision.ask || b == AgentPermissionDecision.ask) {
      return AgentPermissionDecision.ask;
    }
    return AgentPermissionDecision.allow;
  }

  bool resolveApproval(String toolCallId, bool approved) {
    final completer = _approvalCompleter;
    if (completer == null ||
        completer.isCompleted ||
        _activeApprovalToolCallId != toolCallId) {
      return false;
    }
    completer.complete(approved);
    return true;
  }

  String? _activeApprovalToolCallId;

  void cancelApproval() {
    final toolCallId = _activeApprovalToolCallId;
    if (toolCallId != null) resolveApproval(toolCallId, false);
  }

  AgentPermissionDecision takeDecision(String toolCallId) =>
      _toolDecisions.remove(toolCallId) ?? AgentPermissionDecision.block;

  Future<void> writeAudit({
    required String id,
    required String summary,
    required AgentPermissionDecision result,
    String? error,
  }) async {
    try {
      await _auditSink.write(
        AgentAuditEvent(
          id: id.replaceAll(RegExp(r'[^A-Za-z0-9._:-]'), '_'),
          summary: summary,
          result: result,
          error: error,
          timestamp: DateTime.now(),
        ),
      );
    } catch (error, stackTrace) {
      AppLogger.e('agent audit write failed', error, stackTrace, 'AgentChat');
    }
  }

  void dispose() => cancelApproval();
}
