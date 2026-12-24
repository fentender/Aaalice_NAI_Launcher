import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../infrastructure/network/network_failure_diagnostics.dart';
import '../../../../infrastructure/storage/secure_storage_service.dart';
import '../../../../core/utils/app_logger.dart';
import '../../../../core/utils/locale_provider.dart';
import '../../../../l10n/app_localizations.dart';
import '../datasources/remote/danbooru_api_service.dart';
import '../../../prompt/data/models/danbooru/danbooru_user.dart';

part 'danbooru_auth_service.g.dart';

/// Danbooru 认证状态
class DanbooruAuthState {
  final DanbooruCredentials? credentials;
  final DanbooruUser? user;
  final bool isLoading;
  final String? error;
  final DateTime? lastVerifiedAt;

  const DanbooruAuthState({
    this.credentials,
    this.user,
    this.isLoading = false,
    this.error,
    this.lastVerifiedAt,
  });

  bool get isLoggedIn => credentials != null && !needsReverification;

  /// 是否需要重新验证
  bool get needsReverification {
    final verifiedAt = lastVerifiedAt;
    return user == null ||
        verifiedAt == null ||
        DateTime.now().difference(verifiedAt) >= const Duration(hours: 24);
  }

  DanbooruAuthState copyWith({
    DanbooruCredentials? credentials,
    DanbooruUser? user,
    bool? isLoading,
    String? error,
    bool clearCredentials = false,
    bool clearUser = false,
    bool clearError = false,
    DateTime? lastVerifiedAt,
    bool clearVerifiedAt = false,
  }) {
    return DanbooruAuthState(
      credentials: clearCredentials ? null : (credentials ?? this.credentials),
      user: clearUser ? null : (user ?? this.user),
      isLoading: isLoading ?? this.isLoading,
      error: clearError ? null : (error ?? this.error),
      lastVerifiedAt: clearVerifiedAt
          ? null
          : (lastVerifiedAt ?? this.lastVerifiedAt),
    );
  }
}

class DanbooruCredentialVerifier {
  const DanbooruCredentialVerifier();

  Future<(DanbooruUser?, bool retryable)> verify(
    DanbooruCredentials credentials,
  ) async {
    final dio = _createDanbooruAuthDio();
    try {
      return await DanbooruApiService(
        dio,
      ).verifyCredentialsWithErrorType(credentials);
    } finally {
      dio.close();
    }
  }
}

@Riverpod(keepAlive: true)
DanbooruCredentialVerifier danbooruCredentialVerifier(Ref ref) {
  return const DanbooruCredentialVerifier();
}

Dio _createDanbooruAuthDio() {
  final dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 15),
      sendTimeout: const Duration(seconds: 15),
    ),
  );
  addNetworkFailureDiagnostics(dio, scope: 'Danbooru authentication');
  return dio;
}

/// Danbooru 认证服务
@Riverpod(keepAlive: true)
class DanbooruAuth extends _$DanbooruAuth {
  static const legacyCredentialsKey = 'danbooru_credentials';
  Future<void>? _pendingVerification;

  @override
  DanbooruAuthState build() {
    _pendingVerification = _loadSavedCredentials().whenComplete(() {
      _pendingVerification = null;
    });
    return const DanbooruAuthState();
  }

  /// 等待首次校验。后续 Danbooru 操作可重试临时失败或已到期的凭据。
  Future<void> ensureInitialized() {
    if (_pendingVerification case final pending?) return pending;
    final credentials = state.credentials;
    if (credentials == null || !state.needsReverification || state.isLoading) {
      return Future<void>.value();
    }

    return _pendingVerification = Future<void>.microtask(
      () => _verifySavedCredentials(credentials),
    ).whenComplete(() {
      _pendingVerification = null;
    });
  }

  AppLocalizations get _l10n =>
      lookupAppLocalizations(ref.read(localeNotifierProvider));

  /// 加载保存的凭据
  Future<void> _loadSavedCredentials() async {
    try {
      final storage = ref.read(secureStorageServiceProvider);
      final prefs = await SharedPreferences.getInstance();
      if (!ref.mounted) return;
      final secureJson = await storage.getDanbooruCredentials();
      if (!ref.mounted) return;
      DanbooruCredentials? credentials = _decodeCredentials(secureJson);

      if (credentials == null) {
        final legacyJson = prefs.getString(legacyCredentialsKey);
        credentials = _decodeCredentials(legacyJson);
        if (credentials != null && legacyJson != null) {
          try {
            await storage.saveDanbooruCredentials(legacyJson);
            final readBack = _decodeCredentials(
              await storage.getDanbooruCredentials(),
            );
            if (readBack != null && _sameCredentials(credentials, readBack)) {
              await prefs.remove(legacyCredentialsKey);
              AppLogger.i(
                'Migrated Danbooru credentials to secure storage',
                'DanbooruAuth',
              );
            }
          } catch (_) {
            // 迁移失败时保留原来的持久化凭据，并继续校验。
            AppLogger.w(
              'Danbooru credential migration deferred',
              'DanbooruAuth',
            );
          }
        }
      } else if (prefs.containsKey(legacyCredentialsKey)) {
        await prefs.remove(legacyCredentialsKey);
      }

      if (!ref.mounted || credentials == null) return;

      await _verifySavedCredentials(credentials);
    } catch (e, stack) {
      AppLogger.e(
        'Failed to load Danbooru credentials',
        e,
        stack,
        'DanbooruAuth',
      );
    }
  }

  DanbooruCredentials? _decodeCredentials(String? encoded) {
    if (encoded == null || encoded.isEmpty) return null;
    try {
      final credentials = DanbooruCredentials.fromJson(
        jsonDecode(encoded) as Map<String, dynamic>,
      );
      if (credentials.username.trim().isEmpty ||
          credentials.apiKey.trim().isEmpty) {
        return null;
      }
      return credentials;
    } catch (_) {
      return null;
    }
  }

  bool _sameCredentials(DanbooruCredentials first, DanbooruCredentials second) {
    return first.username == second.username && first.apiKey == second.apiKey;
  }

  Future<void> _verifySavedCredentials(DanbooruCredentials credentials) async {
    if (!ref.mounted) return;
    state = state.copyWith(
      credentials: credentials,
      isLoading: true,
      clearError: true,
    );
    try {
      final (user, retryable) = await ref
          .read(danbooruCredentialVerifierProvider)
          .verify(credentials);
      if (!ref.mounted) return;
      if (user != null) {
        _markVerified(credentials, user);
      } else if (retryable) {
        state = state.copyWith(
          clearVerifiedAt: true,
          error: _l10n.networkError_unavailable,
        );
      } else {
        state = DanbooruAuthState(
          isLoading: true,
          error: _l10n.networkError_authFailed,
        );
        try {
          await _deleteSavedCredentials();
        } catch (error, stack) {
          if (ref.mounted) _reportStorageFailure(error, stack);
        }
      }
    } finally {
      if (ref.mounted && state.isLoading) {
        state = state.copyWith(isLoading: false);
      }
    }
  }

  /// 验证成功并确认安全存储可读后，再更新当前账号。
  Future<bool> login(String username, String apiKey) async {
    await _pendingVerification;
    if (!ref.mounted || state.isLoading) return false;
    if (username.isEmpty || apiKey.isEmpty) {
      state = state.copyWith(
        error: username.isEmpty
            ? _l10n.danbooru_usernameRequired
            : _l10n.danbooru_apiKeyRequired,
      );
      return false;
    }

    final credentials = DanbooruCredentials(username: username, apiKey: apiKey);
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      final (user, retryable) = await ref
          .read(danbooruCredentialVerifierProvider)
          .verify(credentials);
      if (!ref.mounted) return false;
      if (user == null) {
        state = state.copyWith(
          error: retryable
              ? _l10n.networkError_unavailable
              : _l10n.networkError_authFailed,
        );
        return false;
      }

      try {
        final storage = ref.read(secureStorageServiceProvider);
        await storage.saveDanbooruCredentials(jsonEncode(credentials.toJson()));
        final readBack = _decodeCredentials(
          await storage.getDanbooruCredentials(),
        );
        if (readBack == null || !_sameCredentials(credentials, readBack)) {
          throw const FormatException('Credential read-back failed');
        }
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(legacyCredentialsKey);
      } catch (error, stack) {
        if (ref.mounted) _reportStorageFailure(error, stack);
        return false;
      }

      if (!ref.mounted) return false;
      _markVerified(credentials, user);
      return true;
    } finally {
      if (ref.mounted && state.isLoading) {
        state = state.copyWith(isLoading: false);
      }
    }
  }

  void _markVerified(DanbooruCredentials credentials, DanbooruUser user) {
    state = DanbooruAuthState(
      credentials: credentials,
      user: user,
      lastVerifiedAt: DateTime.now(),
    );
  }

  /// 登出
  Future<void> logout() async {
    await _pendingVerification;
    if (!ref.mounted || state.isLoading) return;
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      await _deleteSavedCredentials();
      if (ref.mounted) state = const DanbooruAuthState();
    } catch (error, stack) {
      if (ref.mounted) _reportStorageFailure(error, stack);
    } finally {
      if (ref.mounted && state.isLoading) {
        state = state.copyWith(isLoading: false);
      }
    }
  }

  Future<void> _deleteSavedCredentials() async {
    final storage = ref.read(secureStorageServiceProvider);
    final prefs = await SharedPreferences.getInstance();
    await Future.wait([
      storage.deleteDanbooruCredentials(),
      prefs.remove(legacyCredentialsKey),
    ]);
  }

  void _reportStorageFailure(Object error, StackTrace stack) {
    AppLogger.e('Danbooru credential storage failed', error, stack, 'DanbooruAuth');
    state = state.copyWith(error: _l10n.common_secureStorageUnavailable);
  }

  /// 清除错误
  void clearError() {
    state = state.copyWith(clearError: true);
  }

  /// 获取 Basic Auth 头
  String? getAuthHeader() {
    if (!state.isLoggedIn) return null;
    final creds = state.credentials!;

    final encoded = base64Encode(
      utf8.encode('${creds.username}:${creds.apiKey}'),
    );
    return 'Basic $encoded';
  }
}
