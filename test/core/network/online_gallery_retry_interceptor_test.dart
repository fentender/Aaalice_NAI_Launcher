import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nai_launcher/features/library/network/online_gallery_retry_interceptor.dart';

class _Client extends Mock implements Dio {}

/// 以拦截器完成转交或交付响应为断言时机。
class _Outcome extends ErrorInterceptorHandler {
  final done = Completer<Object>();

  @override
  void next(DioException error) => done.complete(error);

  @override
  void resolve(Response<dynamic> response) => done.complete(response);
}

void main() {
  final now = DateTime.utc(2026, 1, 1);
  late _Client client;
  late List<Duration> delays;
  late List<RequestOptions> requests;
  late OnlineGalleryRetryInterceptor interceptor;

  setUpAll(() => registerFallbackValue(RequestOptions(path: '/fallback')));
  setUp(() {
    client = _Client();
    requests = [];
    delays = [];
    when(() => client.fetch(any())).thenAnswer((call) async {
      final options = call.positionalArguments.single as RequestOptions;
      requests.add(options);
      return Response(requestOptions: options, data: 'result');
    });
    interceptor = OnlineGalleryRetryInterceptor(
      dio: client,
      clockFn: () => now,
      delayFn: (duration, token) async => delays.add(duration),
    );
  });

  DioException failure({
    String method = 'GET',
    DioExceptionType type = DioExceptionType.connectionTimeout,
    int? status,
    String? retryAfter,
    CancelToken? token,
  }) {
    final options = RequestOptions(
      path: '/gallery',
      method: method,
      queryParameters: {'page': 3},
      cancelToken: token,
    );
    return DioException(
      requestOptions: options,
      type: status == null ? type : DioExceptionType.badResponse,
      response: status == null
          ? null
          : Response(
              requestOptions: options,
              statusCode: status,
              headers: Headers.fromMap({
                if (retryAfter != null) 'retry-after': [retryAfter],
              }),
            ),
    );
  }

  Future<Object> handle(DioException error) {
    final outcome = _Outcome();
    interceptor.onError(error, outcome);
    return outcome.done.future;
  }

  Future<void> expectRetry(DioException error, {int delayMs = 500}) async {
    final result = await handle(error);
    expect((result as Response).data, 'result');
    expect(delays, [Duration(milliseconds: delayMs)]);
    final original = error.requestOptions;
    expect(requests.single.method, original.method);
    expect(requests.single.uri, original.uri);
    expect(requests.single.cancelToken, same(original.cancelToken));
  }

  Future<void> expectPassThrough(DioException error) async {
    expect(await handle(error), same(error));
    expect(delays, isEmpty);
    verifyNever(() => client.fetch(any()));
  }

  test('HEAD 重试保留原请求与取消令牌', () async {
    await expectRetry(failure(method: 'HEAD', token: CancelToken()));
  });
  for (final method in ['POST', 'PUT']) {
    test('$method 连接超时也不重发', () => expectPassThrough(failure(method: method)));
  }

  for (final type in [
    DioExceptionType.connectionTimeout,
    DioExceptionType.sendTimeout,
    DioExceptionType.receiveTimeout,
    DioExceptionType.connectionError,
  ]) {
    test('GET 遇到 $type 可重试并交付结果', () => expectRetry(failure(type: type)));
  }
  for (final status in [429, 500, 502, 503, 504]) {
    test('HTTP $status 可重试并交付结果', () => expectRetry(failure(status: status)));
  }
  for (final status in [400, 401, 403, 404, 409, 501]) {
    test(
      'HTTP $status 保留原错误且不重发',
      () => expectPassThrough(failure(status: status)),
    );
  }
  for (final type in [
    DioExceptionType.cancel,
    DioExceptionType.unknown,
    DioExceptionType.badCertificate,
    DioExceptionType.transformTimeout,
  ]) {
    test('$type 保留原错误且不重发', () => expectPassThrough(failure(type: type)));
  }

  test('持续超时仅重试两次，递增退避后交付最后一次错误', () async {
    final errors = <DioException>[];
    when(() => client.fetch(any())).thenAnswer((call) async {
      final request = call.positionalArguments.single as RequestOptions;
      requests.add(request);
      final error = DioException(
        requestOptions: request,
        type: DioExceptionType.receiveTimeout,
      );
      errors.add(error);
      if (errors.length > 2) throw StateError('超出重试上限');
      throw error;
    });
    final result = await handle(failure());
    expect(delays, const [Duration(milliseconds: 500), Duration(seconds: 1)]);
    expect(requests, hasLength(2));
    expect(result, same(errors.last));
  });

  for (final entry in {
    '30': 30000,
    HttpDate.format(now.add(const Duration(seconds: 30))): 30000,
    '600': 300000,
    HttpDate.format(now.subtract(const Duration(minutes: 1))): 500,
    'invalid': 500,
  }.entries) {
    test('Retry-After ${entry.key} 对应等待 ${entry.value}ms', () async {
      await expectRetry(
        failure(status: 429, retryAfter: entry.key),
        delayMs: entry.value,
      );
    });
  }

  test('进入真实退避后取消，交还原错误且没有网络重发', () async {
    interceptor = OnlineGalleryRetryInterceptor(dio: client);
    final token = CancelToken();
    final error = failure(token: token);
    final pending = handle(error);
    token.cancel();
    expect(await pending, same(error));
    verifyNever(() => client.fetch(any()));
  });
}
