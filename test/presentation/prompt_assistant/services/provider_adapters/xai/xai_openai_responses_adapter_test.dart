import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/infrastructure/storage/secure_storage_service.dart';
import 'package:nai_launcher/features/agent/agent/agent_types.dart';
import 'package:nai_launcher/features/agent/prompt_assistant/models/agent_protocol.dart';
import 'package:nai_launcher/features/prompt/data/models/prompt_assistant/prompt_assistant_models.dart';
import 'package:nai_launcher/features/prompt/prompt_assistant/services/provider_adapters/prompt_assistant_adapter.dart';
import 'package:nai_launcher/features/prompt/prompt_assistant/services/provider_adapters/provider_adapter_registry.dart';
import 'package:nai_launcher/features/prompt/prompt_assistant/services/provider_adapters/xai/xai_oauth_client.dart';
import 'package:nai_launcher/features/prompt/prompt_assistant/services/provider_adapters/xai/xai_oauth_session.dart';
import 'package:nai_launcher/features/prompt/prompt_assistant/services/provider_adapters/xai/xai_oauth_token_manager.dart';

class _MemorySecureStorage extends SecureStorageService {
  final sessions = <String, String>{};

  @override
  Future<void> savePromptAssistantXaiOAuthSession(
    String providerId,
    String sessionJson,
  ) async => sessions[providerId] = sessionJson;

  @override
  Future<String?> getPromptAssistantXaiOAuthSession(String providerId) async =>
      sessions[providerId];

  @override
  Future<void> deletePromptAssistantXaiOAuthSession(String providerId) async =>
      sessions.remove(providerId);
}

class _RoutingFakeAdapter implements HttpClientAdapter {
  _RoutingFakeAdapter(this.handler);

  final FutureOr<ResponseBody> Function(RequestOptions options) handler;
  final authHeaders = <String?>[];
  var refreshCalls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.uri == XaiOAuthClient.tokenUri) {
      refreshCalls++;
    } else {
      authHeaders.add(options.headers['Authorization'] as String?);
    }
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonBody(Map<String, dynamic> data, {int status = 200}) =>
    ResponseBody.fromString(
      jsonEncode(data),
      status,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );

ResponseBody _sseBody(List<String> events, {int status = 200}) =>
    ResponseBody.fromBytes(
      utf8.encode('${events.join('\n\n')}\n\n'),
      status,
      headers: {
        Headers.contentTypeHeader: ['text/event-stream'],
      },
    );

void main() {
  late DateTime now;
  late _MemorySecureStorage secure;
  late XaiOAuthTokenManager manager;
  late ProviderConfig xaiOAuthProvider;

  setUp(() async {
    now = DateTime.utc(2026, 12, 24, 1);
    secure = _MemorySecureStorage();
    manager = XaiOAuthTokenManager(
      secureStorage: secure,
      client: XaiOAuthClient(clock: () => now),
      clock: () => now,
    );
    await manager.saveAuthorizedSession(
      'xai',
      XaiOAuthSession(
        accessToken: 'acc-1',
        refreshToken: 'ref-1',
        expiresAt: now.add(const Duration(hours: 6)),
      ),
    );
    xaiOAuthProvider = ProviderPreset.xai.createConfig().copyWith(
      xaiAuthMode: XaiAuthMode.oauth,
    );
  });

  Dio dioWith(_RoutingFakeAdapter adapter) {
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(dio.close);
    return dio;
  }

  test('fetchModels 与 complete 在 401 时强制刷新令牌并重试一次', () async {
    final server = _RoutingFakeAdapter((options) {
      if (options.uri == XaiOAuthClient.tokenUri) {
        return _jsonBody({
          'access_token': 'acc-2',
          'refresh_token': 'ref-2',
          'expires_in': 21600,
        });
      }
      final auth = options.headers['Authorization'] as String?;
      if (auth == 'Bearer acc-1') {
        return _jsonBody({'error': 'unauthorized'}, status: 401);
      }
      if (options.uri.path.endsWith('/models')) {
        return _jsonBody({
          'data': [
            {'id': 'grok-4.7'},
          ],
        });
      }
      return _jsonBody({'output_text': 'OK'});
    });
    final dio = dioWith(server);
    final adapter = providerAdapterFor(
      xaiOAuthProvider,
      xaiOAuthTokenManager: manager,
    );

    final models = await adapter.fetchModels(
      dio: dio,
      provider: xaiOAuthProvider,
      apiKey: 'ignored-static-key',
    );
    expect(models, ['grok-4.7']);
    expect(server.refreshCalls, 1);
    expect(server.authHeaders, ['Bearer acc-1', 'Bearer acc-2']);

    final answer = await adapter.complete(
      dio: dio,
      request: PromptAssistantRequest(
        sessionId: 's1',
        provider: xaiOAuthProvider,
        model: 'grok-4.7',
        systemPrompt: 'sys',
        userParts: [PromptAssistantContentPart.text('hi')],
        apiKey: 'ignored-static-key',
      ),
      cancelToken: CancelToken(),
    );
    expect(answer, 'OK');
    expect(server.refreshCalls, 1);
    expect(server.authHeaders.last, 'Bearer acc-2');
  });

  test('403 订阅/权限拒绝直接透传，不触发刷新', () async {
    final server = _RoutingFakeAdapter((options) {
      return _jsonBody({
        'error': {'message': 'subscription required'},
      }, status: 403);
    });
    final dio = dioWith(server);
    final adapter = providerAdapterFor(
      xaiOAuthProvider,
      xaiOAuthTokenManager: manager,
    );

    await expectLater(
      adapter.complete(
        dio: dio,
        request: PromptAssistantRequest(
          sessionId: 's1',
          provider: xaiOAuthProvider,
          model: 'grok-4.7',
          systemPrompt: 'sys',
          userParts: [PromptAssistantContentPart.text('hi')],
          apiKey: null,
        ),
        cancelToken: CancelToken(),
      ),
      throwsA(
        isA<DioException>().having((e) => e.response?.statusCode, 'status', 403),
      ),
    );
    expect(server.refreshCalls, 0);
  });

  test('completeAgent 首包前 401 自动刷新并重试一次', () async {
    final server = _RoutingFakeAdapter((options) {
      if (options.uri == XaiOAuthClient.tokenUri) {
        return _jsonBody({
          'access_token': 'acc-2',
          'refresh_token': 'ref-2',
          'expires_in': 21600,
        });
      }
      if (options.headers['Authorization'] == 'Bearer acc-1') {
        return _jsonBody({'error': 'expired'}, status: 401);
      }
      return _sseBody([
        'event: response.output_text.delta\ndata: {"delta":"hello"}',
        'event: response.completed\ndata: {"response":{"output":[]}}',
      ]);
    });
    final dio = dioWith(server);
    final adapter = providerAdapterFor(
      xaiOAuthProvider,
      xaiOAuthTokenManager: manager,
    );

    final events = await adapter
        .completeAgent(
          dio: dio,
          request: AgentChatRequest(
            sessionId: 'agent',
            provider: xaiOAuthProvider,
            model: 'grok-4.7',
            systemPrompt: 'sys',
            messages: [UserMessage.text('hi')],
            tools: const [],
            apiKey: null,
          ),
          cancelToken: CancelToken(),
        )
        .toList();

    expect(server.refreshCalls, 1);
    expect(server.authHeaders, ['Bearer acc-1', 'Bearer acc-2']);
    expect(events.whereType<AgentWireTextDelta>().single.delta, 'hello');
    expect(events.whereType<AgentWireFinish>(), hasLength(1));
  });

  test('xAI 静态 API Key 模式保持原行为，不调用 OAuth 管理器', () async {
    final staticProvider = ProviderPreset.xai.createConfig();
    final server = _RoutingFakeAdapter((options) {
      return _jsonBody({'output_text': 'static-ok'});
    });
    final dio = dioWith(server);
    final adapter = providerAdapterFor(
      staticProvider,
      xaiOAuthTokenManager: manager,
    );

    final result = await adapter.complete(
      dio: dio,
      request: PromptAssistantRequest(
        sessionId: 's1',
        provider: staticProvider,
        model: 'grok-4.7',
        systemPrompt: 'sys',
        userParts: [PromptAssistantContentPart.text('hi')],
        apiKey: 'xai-static-key',
      ),
      cancelToken: CancelToken(),
    );
    expect(result, 'static-ok');
    expect(server.refreshCalls, 0);
    expect(server.authHeaders, ['Bearer xai-static-key']);
  });
}
