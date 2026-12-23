import 'package:dio/dio.dart';

import 'xai_oauth_session.dart';

/// xAI OAuth 2.0 RFC 8628 Device Flow 与 Refresh Token 客户端。
class XaiOAuthClient {
  const XaiOAuthClient({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  /// xAI Grok CLI 公共客户端标识与端点常量，集中维护便于上游变更时调整。
  static const clientId = 'b1a00492-073a-47ea-816f-4c329264a828';
  static const scope =
      'openid profile email offline_access grok-cli:access api:access';
  static const deviceGrantType =
      'urn:ietf:params:oauth:grant-type:device_code';

  static final deviceAuthorizationUri = Uri.parse(
    'https://auth.x.ai/oauth2/device/code',
  );
  static final tokenUri = Uri.parse('https://auth.x.ai/oauth2/token');

  final DateTime Function() _clock;

  Future<XaiDeviceAuthorization> requestDeviceCode(
    Dio dio, {
    CancelToken? cancelToken,
  }) async {
    final requestedAt = _clock().toUtc();
    final Response<dynamic> response;
    try {
      response = await dio.postUri<dynamic>(
        deviceAuthorizationUri,
        data: {'client_id': clientId, 'scope': scope},
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          headers: const {'Accept': 'application/json'},
          responseType: ResponseType.json,
          sendTimeout: const Duration(seconds: 20),
          receiveTimeout: const Duration(seconds: 30),
        ),
        cancelToken: cancelToken,
      );
    } on DioException catch (error) {
      if (error.type == DioExceptionType.cancel) rethrow;
      throw _fromDioError(error, defaultMessage: 'Failed to start xAI OAuth');
    }

    final data = response.data;
    if (data is! Map) {
      throw const XaiOAuthException(
        code: XaiOAuthErrorCode.invalidResponse,
        message: 'xAI device authorization returned an invalid payload',
      );
    }
    final deviceCode = (data['device_code'] as String? ?? '').trim();
    final userCode = (data['user_code'] as String? ?? '').trim();
    final verificationUri = (data['verification_uri'] as String? ?? '').trim();
    final verificationUriComplete =
        (data['verification_uri_complete'] as String?)?.trim();
    final expiresIn = (data['expires_in'] as num?)?.toInt();
    final interval = (data['interval'] as num?)?.toInt();
    if (deviceCode.isEmpty || userCode.isEmpty || verificationUri.isEmpty) {
      throw const XaiOAuthException(
        code: XaiOAuthErrorCode.invalidResponse,
        message: 'xAI device authorization response is missing required fields',
      );
    }
    return XaiDeviceAuthorization(
      deviceCode: deviceCode,
      userCode: userCode,
      verificationUri: verificationUri,
      verificationUriComplete:
          verificationUriComplete == null || verificationUriComplete.isEmpty
          ? null
          : verificationUriComplete,
      expiresInSeconds: expiresIn != null && expiresIn > 0 ? expiresIn : 1800,
      intervalSeconds: interval != null && interval > 0 ? interval : 5,
      requestedAt: requestedAt,
    );
  }

  Future<XaiDevicePollResult> pollDeviceToken(
    Dio dio, {
    required String deviceCode,
    CancelToken? cancelToken,
  }) async {
    final issuedAt = _clock().toUtc();
    try {
      final response = await dio.postUri<dynamic>(
        tokenUri,
        data: {
          'grant_type': deviceGrantType,
          'device_code': deviceCode,
          'client_id': clientId,
        },
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          headers: const {'Accept': 'application/json'},
          responseType: ResponseType.json,
          sendTimeout: const Duration(seconds: 20),
          receiveTimeout: const Duration(seconds: 30),
        ),
        cancelToken: cancelToken,
      );
      return XaiDevicePollAuthorized(
        _parseTokenResponse(response.data, issuedAt: issuedAt),
      );
    } on DioException catch (error) {
      if (error.type == DioExceptionType.cancel) rethrow;
      final oauthError = _oauthErrorCode(error.response?.data);
      switch (oauthError) {
        case 'authorization_pending':
          return const XaiDevicePollPending();
        case 'slow_down':
          return const XaiDevicePollSlowDown();
        case 'expired_token':
          throw XaiOAuthException(
            code: XaiOAuthErrorCode.expiredToken,
            message: 'xAI authorization code expired',
            oauthError: oauthError,
            httpStatus: error.response?.statusCode,
          );
        case 'access_denied':
          throw XaiOAuthException(
            code: XaiOAuthErrorCode.accessDenied,
            message: 'xAI authorization was denied',
            oauthError: oauthError,
            httpStatus: error.response?.statusCode,
          );
        default:
          throw _fromDioError(
            error,
            defaultMessage: 'Failed to poll xAI OAuth token',
          );
      }
    }
  }

  Future<XaiOAuthSession> refreshSession(
    Dio dio, {
    required XaiOAuthSession current,
  }) async {
    final issuedAt = _clock().toUtc();
    try {
      final response = await dio.postUri<dynamic>(
        tokenUri,
        data: {
          'grant_type': 'refresh_token',
          'refresh_token': current.refreshToken,
          'client_id': clientId,
        },
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          headers: const {'Accept': 'application/json'},
          responseType: ResponseType.json,
          sendTimeout: const Duration(seconds: 20),
          receiveTimeout: const Duration(seconds: 30),
        ),
      );
      return _parseTokenResponse(
        response.data,
        issuedAt: issuedAt,
        fallbackRefreshToken: current.refreshToken,
        fallbackAccountLabel: current.accountLabel,
      );
    } on DioException catch (error) {
      final status = error.response?.statusCode;
      final oauthError = _oauthErrorCode(error.response?.data);
      // 429、网络错误与 5xx 属于瞬时失败，保留现有会话原样上抛。
      if (status != null && status >= 400 && status < 500 && status != 429) {
        final description = _oauthErrorDescription(error.response?.data);
        final detail = [
          if (oauthError != null) oauthError,
          if (description != null) description,
        ].join(': ');
        throw XaiOAuthException(
          code: XaiOAuthErrorCode.invalidGrant,
          message: detail.isEmpty
              ? 'xAI OAuth session expired (HTTP $status); sign in again'
              : 'xAI OAuth session expired ($detail); sign in again',
          reauthRequired: true,
          oauthError: oauthError,
          httpStatus: status,
        );
      }
      rethrow;
    }
  }

  XaiOAuthSession _parseTokenResponse(
    dynamic data, {
    required DateTime issuedAt,
    String? fallbackRefreshToken,
    String? fallbackAccountLabel,
  }) {
    if (data is! Map) {
      throw const XaiOAuthException(
        code: XaiOAuthErrorCode.invalidResponse,
        message: 'xAI token endpoint returned an invalid payload',
      );
    }
    final accessToken = (data['access_token'] as String? ?? '').trim();
    final rawRefreshToken = (data['refresh_token'] as String? ?? '').trim();
    final refreshToken = rawRefreshToken.isNotEmpty
        ? rawRefreshToken
        : (fallbackRefreshToken ?? '').trim();
    if (accessToken.isEmpty || refreshToken.isEmpty) {
      throw const XaiOAuthException(
        code: XaiOAuthErrorCode.invalidResponse,
        message: 'xAI token response is missing access_token or refresh_token',
      );
    }
    final expiresIn = (data['expires_in'] as num?)?.toInt();
    final idToken = data['id_token'] as String?;
    final accountLabel =
        XaiOAuthSession.extractAccountLabelFromIdToken(idToken) ??
        fallbackAccountLabel;
    return XaiOAuthSession(
      accessToken: accessToken,
      refreshToken: refreshToken,
      expiresAt: issuedAt.add(
        Duration(seconds: expiresIn != null && expiresIn > 0 ? expiresIn : 3600),
      ),
      accountLabel: accountLabel,
    );
  }

  XaiOAuthException _fromDioError(
    DioException error, {
    required String defaultMessage,
  }) {
    final status = error.response?.statusCode;
    final oauthError = _oauthErrorCode(error.response?.data);
    final description = _oauthErrorDescription(error.response?.data);
    final detail = [
      if (status != null) 'HTTP $status',
      if (oauthError != null) oauthError,
      if (description != null) description,
    ].join(': ');
    return XaiOAuthException(
      code: XaiOAuthErrorCode.requestFailed,
      message: detail.isEmpty
          ? '$defaultMessage: ${error.message ?? error.type.name}'
          : '$defaultMessage ($detail)',
      oauthError: oauthError,
      httpStatus: status,
    );
  }

  String? _oauthErrorCode(dynamic data) {
    if (data is! Map) return null;
    final error = data['error'];
    return error is String && error.trim().isNotEmpty ? error.trim() : null;
  }

  String? _oauthErrorDescription(dynamic data) {
    if (data is! Map) return null;
    final description = data['error_description'] ?? data['message'];
    return description is String && description.trim().isNotEmpty
        ? description.trim()
        : null;
  }
}
