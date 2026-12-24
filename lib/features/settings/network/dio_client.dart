import 'package:dio/dio.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../l10n/app_localizations.dart';
import '../../../core/utils/locale_provider.dart';
import '../../../infrastructure/network/proxy_settings_provider.dart';
import '../../../core/constants/api_constants.dart';
import '../../../core/utils/app_logger.dart';
import '../../../core/utils/log_url_redaction.dart';
import '../../../infrastructure/network/browser_identity/accept_language.dart';
import '../../../infrastructure/network/browser_identity/browser_headers_interceptor.dart';
import '../../../infrastructure/network/browser_identity/chrome_identity.dart';
import '../../../infrastructure/network/dio_error_response_parser.dart';
import '../../../infrastructure/network/js_compatible_json.dart';

part 'dio_client.g.dart';

/// 让请求形态对齐 Chrome 浏览器。
BrowserHeadersInterceptor _browserHeadersInterceptor(Ref ref) {
  return BrowserHeadersInterceptor(
    identity: ChromeIdentity.current(),
    resolveAcceptLanguage: () =>
        acceptLanguageForLocale(ref.read(localeNotifierProvider)),
  );
}

/// 共用 HTTP/1.1 客户端。
@Riverpod(keepAlive: true)
Dio dioClient(Ref ref) {
  final proxyAddress = ref.watch(currentProxyAddressProvider);

  final dio = Dio(
    BaseOptions(
      connectTimeout: ApiConstants.connectTimeout,
      receiveTimeout: ApiConstants.receiveTimeout,
      headers: ApiConstants.defaultHeaders,
    ),
  );

  dio.transformer = JsCompatibleJsonTransformer();
  dio.interceptors.add(_browserHeadersInterceptor(ref));
  dio.interceptors.add(ErrorInterceptor(ref));

  AppLogger.d(() {
    final route = proxyAddress != null && proxyAddress.isNotEmpty
        ? 'proxy: ${formatProxyAddressForLog(proxyAddress)}'
        : 'direct';
    return 'Dio using HTTP/1.1 adapter ($route)';
  }, 'NETWORK');

  return dio;
}

/// 错误处理拦截器
class ErrorInterceptor extends Interceptor {
  ErrorInterceptor(this._ref);

  final Ref _ref;

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    final message =
        'DIO Error: ${err.type.name}\n'
        'Status: ${err.response?.statusCode}\n'
        'URL: ${redactUriForLog(err.requestOptions.uri)}\n'
        'Response Data: ${formatDioErrorResponseDataForLog(err.response?.data)}';

    if (err.type == DioExceptionType.connectionTimeout ||
        err.type == DioExceptionType.receiveTimeout ||
        err.type == DioExceptionType.sendTimeout ||
        err.type == DioExceptionType.connectionError ||
        err.type == DioExceptionType.cancel) {
      AppLogger.w(message, 'DIO');
    } else {
      AppLogger.e(message, null, null, 'DIO');
    }

    final error = _mapError(err);
    handler.next(error);
  }

  DioException _mapError(DioException err) {
    final l10n = lookupAppLocalizations(_ref.read(localeNotifierProvider));
    final message = switch (err.type) {
      DioExceptionType.connectionTimeout => l10n.networkError_connectionTimeout,
      DioExceptionType.sendTimeout => l10n.networkError_sendTimeout,
      DioExceptionType.receiveTimeout => l10n.networkError_receiveTimeout,
      DioExceptionType.badResponse => _parseResponseError(err.response, l10n),
      DioExceptionType.cancel => l10n.networkError_requestCancelled,
      DioExceptionType.connectionError => l10n.networkError_connection,
      _ => err.message ?? l10n.networkError_unknown,
    };

    return DioException(
      requestOptions: err.requestOptions,
      response: err.response,
      type: err.type,
      error: err.error,
      message: message,
    );
  }

  String _parseResponseError(Response? response, AppLocalizations l10n) {
    if (response == null) return l10n.networkError_noResponse;

    final responseDetails = parseDioErrorResponseDetails(response.data);
    if (responseDetails != null) return responseDetails;

    return switch (response.statusCode) {
      400 => l10n.networkError_badRequest,
      401 => l10n.networkError_authFailed,
      403 => l10n.networkError_forbidden,
      404 => l10n.networkError_notFound,
      409 => l10n.networkError_conflict,
      429 => l10n.networkError_rateLimited,
      500 => l10n.networkError_serverInternal,
      502 => l10n.networkError_badGateway,
      503 => l10n.networkError_unavailable,
      final code => l10n.networkError_requestFailed(code ?? 0),
    };
  }
}
