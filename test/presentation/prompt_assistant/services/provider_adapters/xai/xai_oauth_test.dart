import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/infrastructure/storage/secure_storage_service.dart';
import 'package:nai_launcher/features/prompt/data/models/prompt_assistant/xai_auth_mode.dart';
import 'package:nai_launcher/features/prompt/prompt_assistant/services/provider_adapters/xai/xai_oauth_client.dart';
import 'package:nai_launcher/features/prompt/prompt_assistant/services/provider_adapters/xai/xai_oauth_session.dart';
import 'package:nai_launcher/features/prompt/prompt_assistant/services/provider_adapters/xai/xai_oauth_token_manager.dart';

class _FakeHttpResponse {
  const _FakeHttpResponse(this.statusCode, this.body);

  final int statusCode;
  final Map<String, dynamic> body;
}

class _RecordedRequest {
  const _RecordedRequest(this.uri, this.form);

  final Uri uri;
  final Map<String, String> form;
}

class _FakeXaiAuthServer implements HttpClientAdapter {
  _FakeXaiAuthServer(this.handler);

  final FutureOr<_FakeHttpResponse> Function(_RecordedRequest request) handler;
  final requests = <_RecordedRequest>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final form = <String, String>{};
    if (options.data is Map) {
      for (final entry in (options.data as Map).entries) {
        form[entry.key.toString()] = entry.value.toString();
      }
    } else if (requestStream != null) {
      final bytes = await requestStream.expand((chunk) => chunk).toList();
      form.addAll(Uri.splitQueryString(utf8.decode(bytes)));
    }
    final recorded = _RecordedRequest(options.uri, form);
    requests.add(recorded);

    final reply = await handler(recorded);
    return ResponseBody.fromString(
      jsonEncode(reply.body),
      reply.statusCode,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _MemorySecureStorage extends SecureStorageService {
  final sessions = <String, String>{};

  @override
  Future<void> savePromptAssistantXaiOAuthSession(
    String providerId,
    String sessionJson,
  ) async {
    sessions[providerId] = sessionJson;
  }

  @override
  Future<String?> getPromptAssistantXaiOAuthSession(String providerId) async =>
      sessions[providerId];

  @override
  Future<void> deletePromptAssistantXaiOAuthSession(String providerId) async {
    sessions.remove(providerId);
  }
}

String _fakeIdToken(Map<String, dynamic> payload) {
  final header = base64Url.encode(utf8.encode('{"alg":"RS256"}'));
  final body = base64Url.encode(utf8.encode(jsonEncode(payload)));
  return '$header.$body.sig';
}

void main() {
  late DateTime now;
  late XaiOAuthClient client;

  setUp(() {
    now = DateTime.utc(2026, 12, 24, 0, 30);
    client = XaiOAuthClient(clock: () => now);
  });

  Dio dioWith(_FakeXaiAuthServer server) {
    final dio = Dio()..httpClientAdapter = server;
    addTearDown(dio.close);
    return dio;
  }

  group('XaiOAuthClient', () {
    test('requestDeviceCode 请求标准 RFC 8628 参数并解析返回字段', () async {
      final server = _FakeXaiAuthServer(
        (_) => const _FakeHttpResponse(200, {
          'device_code': 'dev-code-1',
          'user_code': 'ABCD-1234',
          'verification_uri': 'https://accounts.x.ai/oauth2/device',
          'verification_uri_complete':
              'https://accounts.x.ai/oauth2/device?user_code=ABCD-1234',
          'expires_in': 1800,
          'interval': 5,
        }),
      );
      final auth = await client.requestDeviceCode(dioWith(server));

      expect(server.requests.single.uri, XaiOAuthClient.deviceAuthorizationUri);
      expect(server.requests.single.form, {
        'client_id': XaiOAuthClient.clientId,
        'scope': XaiOAuthClient.scope,
      });
      expect(auth.deviceCode, 'dev-code-1');
      expect(auth.userCode, 'ABCD-1234');
      expect(
        auth.launchUri,
        Uri.parse('https://accounts.x.ai/oauth2/device?user_code=ABCD-1234'),
      );
      expect(auth.intervalSeconds, 5);
    });

    test('pollDeviceToken 正确处理 pending、slow_down 与授权成功', () async {
      var step = 0;
      final server = _FakeXaiAuthServer((_) {
        step++;
        if (step == 1) {
          return const _FakeHttpResponse(400, {
            'error': 'authorization_pending',
          });
        }
        if (step == 2) {
          return const _FakeHttpResponse(400, {'error': 'slow_down'});
        }
        return _FakeHttpResponse(200, {
          'access_token': 'acc-1',
          'refresh_token': 'ref-1',
          'expires_in': 21600,
          'id_token': _fakeIdToken({'email': 'alice@example.com'}),
        });
      });
      final dio = dioWith(server);

      expect(
        await client.pollDeviceToken(dio, deviceCode: 'dev-1'),
        isA<XaiDevicePollPending>(),
      );
      expect(
        await client.pollDeviceToken(dio, deviceCode: 'dev-1'),
        isA<XaiDevicePollSlowDown>(),
      );
      final result = await client.pollDeviceToken(dio, deviceCode: 'dev-1');
      expect(result, isA<XaiDevicePollAuthorized>());
      final session = (result as XaiDevicePollAuthorized).session;
      expect(session.accessToken, 'acc-1');
      expect(session.refreshToken, 'ref-1');
      expect(session.accountLabel, 'alice@example.com');
      expect(session.expiresAt, now.add(const Duration(seconds: 21600)));
    });

    test('pollDeviceToken 遇到 expired_token 与 access_denied 抛出明确错误码', () async {
      final expiredServer = _FakeXaiAuthServer(
        (_) => const _FakeHttpResponse(400, {'error': 'expired_token'}),
      );
      await expectLater(
        client.pollDeviceToken(dioWith(expiredServer), deviceCode: 'dev-1'),
        throwsA(
          isA<XaiOAuthException>().having(
            (e) => e.code,
            'code',
            XaiOAuthErrorCode.expiredToken,
          ),
        ),
      );

      final deniedServer = _FakeXaiAuthServer(
        (_) => const _FakeHttpResponse(400, {'error': 'access_denied'}),
      );
      await expectLater(
        client.pollDeviceToken(dioWith(deniedServer), deviceCode: 'dev-1'),
        throwsA(
          isA<XaiOAuthException>().having(
            (e) => e.code,
            'code',
            XaiOAuthErrorCode.accessDenied,
          ),
        ),
      );
    });
  });

  group('XaiOAuthTokenManager', () {
    late _MemorySecureStorage secure;
    late XaiOAuthTokenManager manager;

    setUp(() {
      secure = _MemorySecureStorage();
      manager = XaiOAuthTokenManager(
        secureStorage: secure,
        client: client,
        clock: () => now,
      );
    });

    test('有效期内直接复用令牌，临近 5 分钟自动单飞刷新并持久化轮换后的 refresh_token', () async {
      await manager.saveAuthorizedSession(
        'xai',
        XaiOAuthSession(
          accessToken: 'acc-1',
          refreshToken: 'ref-1',
          expiresAt: now.add(const Duration(hours: 6)),
          accountLabel: 'alice@example.com',
        ),
      );

      final release = Completer<void>();
      final server = _FakeXaiAuthServer((_) async {
        await release.future;
        return const _FakeHttpResponse(200, {
          'access_token': 'acc-2',
          'refresh_token': 'ref-2',
          'expires_in': 21600,
        });
      });
      final dio = dioWith(server);

      expect(await manager.accessToken(dio, 'xai'), 'acc-1');
      expect(server.requests, isEmpty);

      // 推进到距离过期不足 5 分钟，触发并发单飞刷新。
      now = now.add(const Duration(hours: 5, minutes: 56));
      final f1 = manager.accessToken(dio, 'xai');
      final f2 = manager.accessToken(dio, 'xai');
      await pumpEventQueue();
      release.complete();

      expect(await Future.wait([f1, f2]), ['acc-2', 'acc-2']);
      expect(server.requests, hasLength(1));
      expect(server.requests.single.form['refresh_token'], 'ref-1');

      // 验证轮换后的新 refresh_token 与既有 accountLabel 已原子写回安全存储。
      final persisted = XaiOAuthSession.tryDecode(secure.sessions['xai']);
      expect(persisted?.accessToken, 'acc-2');
      expect(persisted?.refreshToken, 'ref-2');
      expect(persisted?.accountLabel, 'alice@example.com');
    });

    test('invalid_grant 标记需重新登录并通知监听者，500 错误不误标掉登', () async {
      await manager.saveAuthorizedSession(
        'xai',
        XaiOAuthSession(
          accessToken: 'acc-1',
          refreshToken: 'ref-1',
          expiresAt: now.subtract(const Duration(minutes: 1)),
          accountLabel: 'alice@example.com',
        ),
      );
      final events = <(String, XaiOAuthSessionSummary)>[];
      manager.addListener((id, summary) => events.add((id, summary)));

      final serverError = _FakeXaiAuthServer(
        (_) => const _FakeHttpResponse(500, {'error': 'server_error'}),
      );
      await expectLater(
        manager.accessToken(dioWith(serverError), 'xai'),
        throwsA(isA<DioException>()),
      );
      expect(events, isEmpty);

      final invalidGrant = _FakeXaiAuthServer(
        (_) => const _FakeHttpResponse(400, {'error': 'invalid_grant'}),
      );
      await expectLater(
        manager.accessToken(dioWith(invalidGrant), 'xai'),
        throwsA(
          isA<XaiOAuthException>().having(
            (e) => e.reauthRequired,
            'reauthRequired',
            isTrue,
          ),
        ),
      );
      expect(events.single.$1, 'xai');
      expect(events.single.$2.signedIn, isTrue);
      expect(events.single.$2.needsReauth, isTrue);

      await manager.clear('xai');
      expect(secure.sessions['xai'], isNull);
      expect(events.last.$2, XaiOAuthSessionSummary.signedOut);
    });
  });
}
