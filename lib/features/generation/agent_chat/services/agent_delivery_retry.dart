import 'dart:convert';

import '../../../agent/agent/agent_types.dart';
import '../../../agent/agent_chat/services/defined_agent_tool.dart';

class AgentDeliveryAttempt {
  AgentDeliveryAttempt({
    required String sessionId,
    required String pairingTarget,
    required String callId,
    required Iterable<String> resources,
  }) : this.restore(
         sessionId: sessionId,
         pairingTarget: pairingTarget,
         deliveryId: jsonEncode([sessionId, callId]),
         resources: resources,
       );

  AgentDeliveryAttempt.restore({
    required this.sessionId,
    required this.pairingTarget,
    required this.deliveryId,
    required Iterable<String> resources,
  }) : resources = List.unmodifiable(resources);

  final String sessionId;
  final String pairingTarget;
  final String deliveryId;
  final List<String> resources;

  Map<String, dynamic> get retryDetails => {
    'retry_delivery_id': deliveryId,
    'resources': resources,
    'retry_delivery_only': true,
  };
}

AgentToolResult deliveryFailureResult(
  AgentDeliveryAttempt attempt,
  AgentToolResult result, {
  Map<String, dynamic> extra = const {},
}) {
  final details = result.details;
  if (!result.isError || details is! Map<String, dynamic>) return result;
  final code = details['code'];
  if (code == 'computer_pairing_invalid') return result;
  return agentToolError(
    code as String,
    '${details['message']} Retry delivery with retry_delivery_id in this '
    'conversation. Do not run the workflow again.',
    details: {...details, ...attempt.retryDetails, ...extra},
  );
}

/// 在当前应用进程保留交付附带的素材，持久重试记录由电脑任务层管理。
class AgentDeliveryRetryStore<T extends AgentDeliveryAttempt> {
  final _pending = <(String, String), T>{};

  T? find(String sessionId, String? pairingTarget, String deliveryId) {
    final attempt = _pending[(sessionId, deliveryId)];
    return attempt?.pairingTarget == pairingTarget ? attempt : null;
  }

  void retainTarget(String? pairingTarget) {
    _pending.removeWhere(
      (_, attempt) => attempt.pairingTarget != pairingTarget,
    );
  }

  void forgetSession(String sessionId) {
    _pending.removeWhere((_, attempt) => attempt.sessionId == sessionId);
  }

  void forgetTarget(String pairingTarget) {
    _pending.removeWhere(
      (_, attempt) => attempt.pairingTarget == pairingTarget,
    );
  }

  void retain(T attempt) {
    _pending[(attempt.sessionId, attempt.deliveryId)] = attempt;
  }

  void forget(T attempt) {
    _pending.remove((attempt.sessionId, attempt.deliveryId));
  }
}
