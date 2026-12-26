import 'dart:async';
import 'dart:convert';

import '../../agent/agent_types.dart';

typedef AgentPlannedExecution =
    Future<AgentToolResult> Function(
      AbortSignal? signal,
      AgentToolUpdateCallback? onUpdate,
    );

/// 准备阶段冻结目标和操作，批准只适用于这个实例。
class AgentToolPlan {
  const AgentToolPlan({
    required this.current,
    required this.execute,
    this.onInvalidated,
    this.approvalArgs,
    this.schedulesGeneration = false,
    this.fileTargets = const [],
    bool? requiresApproval,
  }) : requiresApproval = requiresApproval ?? approvalArgs != null,
       rejection = null,
       correctable = false;

  AgentToolPlan.rejected(
    String code,
    String message, {
    Map<String, dynamic> details = const {},
  }) : this.rejectedResult(agentToolError(code, message, details: details));

  AgentToolPlan.rejectedResult(
    AgentToolResult error, {
    this.correctable = false,
  }) : rejection = error,
       current = _unavailable,
       onInvalidated = null,
       execute = ((_, _) async => error),
       approvalArgs = null,
       requiresApproval = false,
       schedulesGeneration = false,
       fileTargets = const [];

  static bool _unavailable() => false;

  final bool Function() current;
  // 仅在准备目标失效时解释原因，审批本身过期仍走原拒绝路径。
  final AgentToolResult Function()? onInvalidated;
  final AgentPlannedExecution execute;
  final Map<String, dynamic>? approvalArgs;
  final bool requiresApproval;
  final bool schedulesGeneration;
  final List<String> fileTargets;
  final AgentToolResult? rejection;
  final bool correctable;
}

/// Small adapter used by product Toolboxes to declare a schema and executor.
class DefinedAgentTool extends AgentTool {
  DefinedAgentTool({
    required super.name,
    required super.description,
    required Map<String, dynamic> parameters,
    required super.label,
    this.executionModeOverride,
    this.prepare,
    this.plan,
    this.schemaRejection,
    Future<AgentToolResult> Function(
      String toolCallId,
      Map<String, dynamic> params,
    )?
    executeFn,
    Future<AgentToolResult> Function(
      String toolCallId,
      Map<String, dynamic> params,
      AbortSignal? signal,
      AgentToolUpdateCallback? onUpdate,
    )?
    executeWithControl,
  }) : assert(
         executeFn != null || executeWithControl != null || plan != null,
         'Provide executeFn or executeWithControl',
       ),
       _executeFn =
           executeFn ??
           ((toolCallId, params) async => AgentToolResult(
             content: const [ToolResultTextContent('Tool not configured.')],
             details: const <String, dynamic>{},
             isError: true,
           )),
       _executeWithControl = executeWithControl,
       super(parameters: _strictToolParameters(parameters));

  final ToolExecutionMode? executionModeOverride;
  final Map<String, dynamic> Function(Map<String, dynamic>)? prepare;
  final AgentToolResult Function(String, ToolArgumentSchemaViolation)?
  schemaRejection;
  final FutureOr<AgentToolPlan?> Function(
    String,
    Map<String, dynamic>,
    AbortSignal?,
  )?
  plan;
  final _approved =
      Expando<({String callId, AgentToolPlan plan, bool Function() current})>();

  @override
  Map<String, dynamic> prepareArguments(Map<String, dynamic> args) {
    final prepared = prepare?.call(args) ?? super.prepareArguments(args);
    return plan == null ? prepared : Map.of(prepared);
  }

  @override
  AgentToolResult? onSchemaRejection(
    String toolCallId,
    ToolArgumentSchemaViolation violation,
  ) => schemaRejection?.call(toolCallId, violation);

  void bindInvocation(
    String callId,
    Map<String, dynamic> args,
    AgentToolPlan plan, {
    required bool Function() current,
  }) {
    _approved[args] = (callId: callId, plan: plan, current: current);
  }

  final Future<AgentToolResult> Function(
    String toolCallId,
    Map<String, dynamic> params,
  )
  _executeFn;
  final Future<AgentToolResult> Function(
    String toolCallId,
    Map<String, dynamic> params,
    AbortSignal? signal,
    AgentToolUpdateCallback? onUpdate,
  )?
  _executeWithControl;

  @override
  ToolExecutionMode? get executionMode => executionModeOverride;

  @override
  Future<AgentToolResult> execute(
    String toolCallId,
    Map<String, dynamic> params, [
    AbortSignal? signal,
    AgentToolUpdateCallback? onUpdate,
  ]) async {
    throwIfAborted(signal);
    if (plan case final preparePlan?) {
      final approval = _approved[params];
      _approved[params] = null;
      final prepared =
          approval?.plan ?? await preparePlan(toolCallId, params, signal);
      throwIfAborted(signal);
      if (prepared?.rejection case final rejection?) {
        return Future.value(rejection);
      }
      if (approval == null &&
          (prepared?.requiresApproval == true ||
              prepared?.fileTargets.isNotEmpty == true)) {
        return Future.value(
          agentToolError(
            'confirmation_required',
            'The application must approve this prepared operation.',
          ),
        );
      }
      final approvalExpired =
          approval != null &&
          (approval.callId != toolCallId || !approval.current());
      if (approvalExpired || prepared?.current() == false) {
        return Future.value(
          (approvalExpired ? null : prepared?.onInvalidated?.call()) ??
              agentToolError(
                'approval_expired',
                'The prepared target or approval is no longer current.',
              ),
        );
      }
      if (prepared != null) return prepared.execute(signal, onUpdate);
    }
    final controlled = _executeWithControl;
    return controlled != null
        ? controlled(toolCallId, params, signal, onUpdate)
        : _executeFn(toolCallId, params);
  }
}

Map<String, dynamic> _strictToolParameters(Map<String, dynamic> parameters) {
  if (parameters['type'] != 'object' ||
      parameters.containsKey('additionalProperties')) {
    return parameters;
  }
  return {...parameters, 'additionalProperties': false};
}

AgentToolResult agentToolTextResult(String text) {
  return AgentToolResult(content: [ToolResultTextContent(text)], details: null);
}

AgentToolResult agentToolJsonResult(Map<String, dynamic> value) {
  return AgentToolResult(
    content: [ToolResultTextContent(jsonEncode(value))],
    details: value,
  );
}

AgentToolResult agentToolError(
  String code,
  String message, {
  Map<String, dynamic> details = const {},
}) {
  final payload = <String, dynamic>{
    'ok': false,
    'code': code,
    'message': message,
  };
  details.forEach((key, value) => payload.putIfAbsent(key, () => value));
  return AgentToolResult(
    content: [ToolResultTextContent(jsonEncode(payload))],
    details: payload,
    isError: true,
  );
}
