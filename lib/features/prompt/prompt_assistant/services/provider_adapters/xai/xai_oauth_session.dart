import 'dart:convert';

import '../../../../data/models/prompt_assistant/xai_auth_mode.dart';

/// xAI OAuth 持久化会话凭据，仅保存在本机安全存储中。
class XaiOAuthSession {
  const XaiOAuthSession({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAt,
    this.accountLabel,
  });

  final String accessToken;
  final String refreshToken;
  final DateTime expiresAt;
  final String? accountLabel;

  bool isExpiringSoon(
    DateTime now, {
    Duration margin = const Duration(minutes: 5),
  }) => !expiresAt.isAfter(now.toUtc().add(margin));

  XaiOAuthSessionSummary toSummary({bool needsReauth = false}) =>
      XaiOAuthSessionSummary(
        signedIn: true,
        accountLabel: accountLabel,
        needsReauth: needsReauth,
      );

  Map<String, dynamic> toJson() => {
    'accessToken': accessToken,
    'refreshToken': refreshToken,
    'expiresAt': expiresAt.toUtc().toIso8601String(),
    if (accountLabel case final label? when label.isNotEmpty)
      'accountLabel': label,
  };

  String encode() => jsonEncode(toJson());

  static XaiOAuthSession? tryDecode(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final accessToken = (decoded['accessToken'] as String? ?? '').trim();
      final refreshToken = (decoded['refreshToken'] as String? ?? '').trim();
      final expiresRaw = decoded['expiresAt'] as String?;
      if (accessToken.isEmpty || refreshToken.isEmpty || expiresRaw == null) {
        return null;
      }
      final expiresAt = DateTime.tryParse(expiresRaw)?.toUtc();
      if (expiresAt == null) return null;
      final label = (decoded['accountLabel'] as String?)?.trim();
      return XaiOAuthSession(
        accessToken: accessToken,
        refreshToken: refreshToken,
        expiresAt: expiresAt,
        accountLabel: label == null || label.isEmpty ? null : label,
      );
    } catch (_) {
      return null;
    }
  }

  /// 仅提取 id_token 负载中的非敏感展示标识，不做本地验签。
  static String? extractAccountLabelFromIdToken(String? idToken) {
    if (idToken == null || idToken.trim().isEmpty) return null;
    final parts = idToken.split('.');
    if (parts.length < 2) return null;
    try {
      final normalized = base64Url.normalize(parts[1]);
      final payload = jsonDecode(utf8.decode(base64Url.decode(normalized)));
      if (payload is! Map) return null;
      for (final key in const ['email', 'preferred_username', 'name', 'sub']) {
        final value = payload[key];
        if (value is String && value.trim().isNotEmpty) {
          return value.trim();
        }
      }
    } catch (_) {
      return null;
    }
    return null;
  }
}

/// RFC 8628 设备码授权初始化响应。
class XaiDeviceAuthorization {
  const XaiDeviceAuthorization({
    required this.deviceCode,
    required this.userCode,
    required this.verificationUri,
    this.verificationUriComplete,
    required this.expiresInSeconds,
    required this.intervalSeconds,
    required this.requestedAt,
  });

  final String deviceCode;
  final String userCode;
  final String verificationUri;
  final String? verificationUriComplete;
  final int expiresInSeconds;
  final int intervalSeconds;
  final DateTime requestedAt;

  DateTime get expiresAt =>
      requestedAt.toUtc().add(Duration(seconds: expiresInSeconds));

  Uri get launchUri => Uri.parse(
    (verificationUriComplete != null &&
            verificationUriComplete!.trim().isNotEmpty)
        ? verificationUriComplete!.trim()
        : verificationUri.trim(),
  );
}

sealed class XaiDevicePollResult {
  const XaiDevicePollResult();
}

final class XaiDevicePollPending extends XaiDevicePollResult {
  const XaiDevicePollPending();
}

final class XaiDevicePollSlowDown extends XaiDevicePollResult {
  const XaiDevicePollSlowDown();
}

final class XaiDevicePollAuthorized extends XaiDevicePollResult {
  const XaiDevicePollAuthorized(this.session);

  final XaiOAuthSession session;
}

enum XaiOAuthErrorCode {
  notSignedIn,
  accessDenied,
  expiredToken,
  invalidGrant,
  invalidResponse,
  requestFailed,
}

class XaiOAuthException implements Exception {
  const XaiOAuthException({
    required this.code,
    required this.message,
    this.reauthRequired = false,
    this.oauthError,
    this.httpStatus,
  });

  final XaiOAuthErrorCode code;
  final String message;
  final bool reauthRequired;
  final String? oauthError;
  final int? httpStatus;

  @override
  String toString() => message;
}
