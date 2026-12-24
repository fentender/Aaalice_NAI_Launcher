import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../../../infrastructure/storage/secure_storage_service.dart';
import '../../../../data/models/prompt_assistant/xai_auth_mode.dart';
import 'xai_oauth_client.dart';
import 'xai_oauth_session.dart';

typedef XaiOAuthSessionListener =
    void Function(String providerId, XaiOAuthSessionSummary summary);

final xaiOAuthClientProvider = Provider<XaiOAuthClient>(
  (ref) => const XaiOAuthClient(),
);

final xaiOAuthTokenManagerProvider = Provider<XaiOAuthTokenManager>((ref) {
  return XaiOAuthTokenManager(
    secureStorage: ref.watch(secureStorageServiceProvider),
    client: ref.watch(xaiOAuthClientProvider),
  );
});

/// 进程内 xAI OAuth 令牌管理器：按 providerId 合并并发刷新，并将轮换后的
/// refresh_token 原子持久化回本机安全存储。
class XaiOAuthTokenManager {
  XaiOAuthTokenManager({
    required SecureStorageService secureStorage,
    XaiOAuthClient? client,
    DateTime Function()? clock,
  }) : _secure = secureStorage,
       _client = client ?? XaiOAuthClient(clock: clock),
       _clock = clock ?? DateTime.now;

  static const refreshMargin = Duration(minutes: 5);

  final SecureStorageService _secure;
  final XaiOAuthClient _client;
  final DateTime Function() _clock;
  final Map<String, XaiOAuthSession> _sessions = {};
  final Map<String, Future<XaiOAuthSession>> _pendingRefresh = {};
  final Set<String> _invalidated = {};
  final Set<String> _reauthRequired = {};
  final List<XaiOAuthSessionListener> _listeners = [];

  void addListener(XaiOAuthSessionListener listener) {
    _listeners.add(listener);
  }

  void removeListener(XaiOAuthSessionListener listener) {
    _listeners.remove(listener);
  }

  void _notify(String providerId, XaiOAuthSessionSummary summary) {
    for (final listener in List<XaiOAuthSessionListener>.of(_listeners)) {
      listener(providerId, summary);
    }
  }

  Future<XaiOAuthSessionSummary> loadSummary(String providerId) async {
    final session = await _loadSession(providerId);
    if (session == null) return XaiOAuthSessionSummary.signedOut;
    return session.toSummary(
      needsReauth: _reauthRequired.contains(providerId),
    );
  }

  Future<XaiOAuthSessionSummary> saveAuthorizedSession(
    String providerId,
    XaiOAuthSession session,
  ) async {
    await _secure.savePromptAssistantXaiOAuthSession(
      providerId,
      session.encode(),
    );
    _sessions[providerId] = session;
    _invalidated.remove(providerId);
    _reauthRequired.remove(providerId);
    final summary = session.toSummary();
    _notify(providerId, summary);
    return summary;
  }

  Future<String> accessToken(
    Dio dio,
    String providerId, {
    bool forceRefresh = false,
  }) async {
    final pending = _pendingRefresh[providerId];
    if (pending != null) {
      return (await pending).accessToken;
    }

    final session = await _loadSession(providerId);
    if (session == null) {
      throw const XaiOAuthException(
        code: XaiOAuthErrorCode.notSignedIn,
        message: 'xAI OAuth is not signed in. Please sign in to your xAI account.',
        reauthRequired: true,
      );
    }

    final mustRefresh =
        forceRefresh ||
        _invalidated.contains(providerId) ||
        _reauthRequired.contains(providerId) ||
        session.isExpiringSoon(_clock(), margin: refreshMargin);
    if (!mustRefresh) {
      return session.accessToken;
    }

    final refreshFuture = _pendingRefresh[providerId] ??=
        _refresh(dio, providerId, session).whenComplete(() {
          _pendingRefresh.remove(providerId);
        });
    return (await refreshFuture).accessToken;
  }

  /// 远端返回 401 时调用，使内存中的短期 access_token 立即失效。
  void invalidateAccessToken(String providerId) {
    _invalidated.add(providerId);
  }

  Future<void> clear(String providerId) async {
    _sessions.remove(providerId);
    _invalidated.remove(providerId);
    _reauthRequired.remove(providerId);
    await _secure.deletePromptAssistantXaiOAuthSession(providerId);
    _notify(providerId, XaiOAuthSessionSummary.signedOut);
  }

  Future<XaiOAuthSession?> _loadSession(String providerId) async {
    final cached = _sessions[providerId];
    if (cached != null) return cached;
    final raw = await _secure.getPromptAssistantXaiOAuthSession(providerId);
    final decoded = XaiOAuthSession.tryDecode(raw);
    if (decoded != null) {
      _sessions[providerId] = decoded;
    }
    return decoded;
  }

  Future<XaiOAuthSession> _refresh(
    Dio dio,
    String providerId,
    XaiOAuthSession current,
  ) async {
    try {
      final next = await _client.refreshSession(dio, current: current);
      // 必须先持久化轮换后的 refresh_token 再更新缓存。
      await _secure.savePromptAssistantXaiOAuthSession(
        providerId,
        next.encode(),
      );
      _sessions[providerId] = next;
      _invalidated.remove(providerId);
      _reauthRequired.remove(providerId);
      _notify(providerId, next.toSummary());
      return next;
    } on XaiOAuthException catch (error) {
      if (error.reauthRequired) {
        _invalidated.add(providerId);
        _reauthRequired.add(providerId);
        _notify(providerId, current.toSummary(needsReauth: true));
      }
      rethrow;
    }
  }
}
