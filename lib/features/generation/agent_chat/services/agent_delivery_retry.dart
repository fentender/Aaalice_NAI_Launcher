import 'dart:convert';

import '../../../agent/agent/agent_types.dart';
import '../../../agent/agent_chat/services/defined_agent_tool.dart';

class AgentDeliveryAttempt {
  AgentDeliveryAttempt({
    required this.sessionId,
    required this.pairingTarget,
    required String callId,
    required Iterable<String> resources,
  }) : deliveryId = jsonEncode([sessionId, callId]),
       resources = List.unmodifiable(resources);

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

/// 交付失败记录跨工具注册表重建保留，由原会话的同一工具重新执行。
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

  AgentToolResult recordFailure(T attempt, AgentToolResult result) {
    final details = result.details;
    if (!result.isError || details is! Map<String, dynamic>) return result;
    final code = details['code'];
    if (code != 'image_save_failed' &&
        code != 'computer_request_failed' &&
        code != 'computer_unavailable') {
      return result;
    }
    retain(attempt);
    return agentToolError(
      code as String,
      '${details['message']} Retry delivery with retry_delivery_id in this '
      'conversation. Do not run the workflow again.',
      details: {...details, ...attempt.retryDetails},
    );
  }
}
