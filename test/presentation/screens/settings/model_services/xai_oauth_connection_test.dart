import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nai_launcher/core/constants/storage_keys.dart';
import 'package:nai_launcher/infrastructure/storage/local_storage_service.dart';
import 'package:nai_launcher/infrastructure/storage/secure_storage_service.dart';
import 'package:nai_launcher/features/prompt/data/models/prompt_assistant/prompt_assistant_models.dart';
import 'package:nai_launcher/features/prompt/prompt_assistant/providers/prompt_assistant_config_provider.dart';
import 'package:nai_launcher/features/prompt/prompt_assistant/services/prompt_assistant_service.dart';
import 'package:nai_launcher/features/prompt/prompt_assistant/services/provider_adapters/xai/xai_oauth_client.dart';
import 'package:nai_launcher/features/settings/screens/settings/sections/model_services/provider_connection_card.dart';
import 'package:nai_launcher/features/settings/screens/settings/sections/model_services/xai_oauth_login_dialog.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';

class _MockLocalStorageService extends Mock implements LocalStorageService {}

class _MemorySecureStorage extends SecureStorageService {
  final keys = <String, String>{};
  final xaiOAuthSessions = <String, String>{};

  @override
  Future<String?> getPromptAssistantApiKey(String providerId) async =>
      keys[providerId];

  @override
  Future<void> savePromptAssistantApiKey(
    String providerId,
    String apiKey,
  ) async => keys[providerId] = apiKey;

  @override
  Future<void> deletePromptAssistantApiKey(String providerId) async =>
      keys.remove(providerId);

  @override
  Future<String?> getPromptAssistantXaiOAuthSession(String providerId) async =>
      xaiOAuthSessions[providerId];

  @override
  Future<void> savePromptAssistantXaiOAuthSession(
    String providerId,
    String sessionJson,
  ) async => xaiOAuthSessions[providerId] = sessionJson;

  @override
  Future<void> deletePromptAssistantXaiOAuthSession(String providerId) async =>
      xaiOAuthSessions.remove(providerId);
}

class _FakeXaiOAuthAdapter implements HttpClientAdapter {
  _FakeXaiOAuthAdapter(this.handler);

  final FutureOr<ResponseBody> Function(RequestOptions options) handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => handler(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(Map<String, dynamic> body, {int status = 200}) =>
    ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );

String _fakeIdToken(String email) {
  final header = base64Url.encode(utf8.encode('{"alg":"RS256"}'));
  final payload = base64Url.encode(utf8.encode(jsonEncode({'email': email})));
  return '$header.$payload.sig';
}

Widget _harness({
  required ProviderContainer container,
  required String providerId,
  XaiOAuthUriLauncher? launchUri,
  XaiOAuthDelayFn? pollDelay,
  double textScale = 1,
}) {
  return UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      locale: const Locale('zh'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: Consumer(
            builder: (context, ref, _) {
              final provider = ref
                  .watch(promptAssistantConfigProvider)
                  .providers
                  .firstWhere((item) => item.id == providerId);
              return ProviderConnectionCard(
                provider: provider,
                xaiOAuthLaunchUri: launchUri,
                xaiOAuthPollDelay: pollDelay,
              );
            },
          ),
        ),
      ),
    ),
  );
}

void main() {
  late _MockLocalStorageService local;
  late _MemorySecureStorage secure;
  late Dio dio;

  ProviderContainer createContainer({required HttpClientAdapter httpAdapter}) {
    local = _MockLocalStorageService();
    when(
      () => local.getSetting<String>(StorageKeys.promptAssistantConfigJson),
    ).thenReturn(null);
    when(
      () => local.setSetting<String>(
        StorageKeys.promptAssistantConfigJson,
        any(),
      ),
    ).thenAnswer((_) async {});
    secure = _MemorySecureStorage();
    dio = Dio()..httpClientAdapter = httpAdapter;
    addTearDown(dio.close);
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(local),
        secureStorageServiceProvider.overrideWithValue(secure),
        promptAssistantDioProvider.overrideWithValue(dio),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  testWidgets('非 xAI 服务商不显示 OAuth 认证切换入口', (tester) async {
    final container = createContainer(
      httpAdapter: _FakeXaiOAuthAdapter((_) => _json({})),
    );
    final notifier = container.read(promptAssistantConfigProvider.notifier);
    await notifier.upsertProvider(ProviderPreset.openaiResponses.createConfig());

    await tester.pumpWidget(
      _harness(container: container, providerId: 'openai_responses'),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('model-services-xai-auth-mode')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('model-services-api-key')), findsOneWidget);
  });

  testWidgets('xAI 预设可切换 OAuth 完成设备码登录与退出且保留 API Key', (tester) async {
    final pollGate = Completer<void>();
    var pollAttempt = 0;
    Uri? launchedUri;
    final container = createContainer(
      httpAdapter: _FakeXaiOAuthAdapter((options) async {
        if (options.uri == XaiOAuthClient.deviceAuthorizationUri) {
          return _json({
            'device_code': 'dev-1',
            'user_code': 'JZJZ-2T3B',
            'verification_uri': 'https://accounts.x.ai/oauth2/device',
            'verification_uri_complete':
                'https://accounts.x.ai/oauth2/device?user_code=JZJZ-2T3B',
            'expires_in': 1800,
            'interval': 5,
          });
        }
        pollAttempt++;
        if (pollAttempt == 1) {
          return _json({'error': 'authorization_pending'}, status: 400);
        }
        await pollGate.future;
        return _json({
          'access_token': 'acc-1',
          'refresh_token': 'ref-1',
          'expires_in': 21600,
          'id_token': _fakeIdToken('alice@example.com'),
        });
      }),
    );

    final notifier = container.read(promptAssistantConfigProvider.notifier);
    await notifier.upsertProvider(ProviderPreset.xai.createConfig());
    await notifier.setProviderApiKey('xai', 'xai-static-key');

    await tester.pumpWidget(
      _harness(
        container: container,
        providerId: 'xai',
        launchUri: (uri) async {
          launchedUri = uri;
          return true;
        },
        pollDelay: (_) => Future<void>.value(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('model-services-xai-mode-oauth')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('model-services-xai-oauth-panel')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('model-services-api-key')), findsNothing);

    await tester.tap(
      find.byKey(const ValueKey('model-services-xai-oauth-signin')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('JZJZ-2T3B'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('xai-oauth-open-browser')));
    await tester.pump();
    expect(
      launchedUri,
      Uri.parse('https://accounts.x.ai/oauth2/device?user_code=JZJZ-2T3B'),
    );

    pollGate.complete();
    await tester.pumpAndSettle();

    expect(find.textContaining('alice@example.com'), findsOneWidget);
    expect(secure.keys['xai'], 'xai-static-key');
    expect(secure.xaiOAuthSessions['xai'], isNotNull);

    final signOut = find.byKey(
      const ValueKey('model-services-xai-oauth-signout'),
    );
    final labels = AppLocalizations.of(tester.element(signOut))!;
    final session = secure.xaiOAuthSessions['xai'];
    await tester.tap(signOut);
    await tester.pumpAndSettle();
    await tester.tap(find.text(labels.common_cancel));
    await tester.pumpAndSettle();
    expect(secure.xaiOAuthSessions['xai'], session);
    expect(find.textContaining('alice@example.com'), findsOneWidget);

    // 退出登录应清理 OAuth 会话并保留原有静态 API Key。
    await tester.tap(signOut);
    await tester.pumpAndSettle();
    await tester.tap(find.text(labels.common_delete));
    await tester.pumpAndSettle();

    expect(secure.xaiOAuthSessions['xai'], isNull);
    expect(secure.keys['xai'], 'xai-static-key');
  });

  testWidgets('设备码被拒绝时展示明确错误，取消关闭无残留', (tester) async {
    final container = createContainer(
      httpAdapter: _FakeXaiOAuthAdapter((options) {
        if (options.uri == XaiOAuthClient.deviceAuthorizationUri) {
          return _json({
            'device_code': 'dev-1',
            'user_code': 'DENY-0001',
            'verification_uri': 'https://accounts.x.ai/oauth2/device',
            'expires_in': 1800,
            'interval': 5,
          });
        }
        return _json({'error': 'access_denied'}, status: 400);
      }),
    );

    final notifier = container.read(promptAssistantConfigProvider.notifier);
    await notifier.upsertProvider(
      ProviderPreset.xai.createConfig().copyWith(xaiAuthMode: XaiAuthMode.oauth),
    );

    await tester.pumpWidget(
      _harness(
        container: container,
        providerId: 'xai',
        pollDelay: (_) => Future<void>.value(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('model-services-xai-oauth-signin')),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('xai-oauth-error-text')), findsOneWidget);
    expect(find.byKey(const ValueKey('xai-oauth-retry-button')), findsOneWidget);

    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('xai-oauth-footer')),
        matching: find.byType(TextButton),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('xai-oauth-login-form')), findsNothing);
  });

  testWidgets('320/600/840/1180/1600 宽度与 3x 文本下无布局溢出', (tester) async {
    final pollBlock = Completer<void>();
    addTearDown(() {
      if (!pollBlock.isCompleted) pollBlock.complete();
    });
    final container = createContainer(
      httpAdapter: _FakeXaiOAuthAdapter((options) {
        if (options.uri == XaiOAuthClient.deviceAuthorizationUri) {
          return _json({
            'device_code': 'dev-1',
            'user_code': 'RESP-2026',
            'verification_uri': 'https://accounts.x.ai/oauth2/device',
            'expires_in': 1800,
            'interval': 5,
          });
        }
        return _json({'error': 'authorization_pending'}, status: 400);
      }),
    );
    final notifier = container.read(promptAssistantConfigProvider.notifier);
    await notifier.upsertProvider(
      ProviderPreset.xai.createConfig().copyWith(xaiAuthMode: XaiAuthMode.oauth),
    );

    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    tester.view.devicePixelRatio = 1;

    for (final width in [320.0, 600.0, 840.0, 1180.0, 1600.0]) {
      tester.view.physicalSize = Size(width, 900);
      await tester.pumpWidget(
        _harness(
          container: container,
          providerId: 'xai',
          textScale: width == 320.0 ? 3.0 : 1.0,
          pollDelay: (_) => pollBlock.future,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'width=$width card');
      expect(
        find.byKey(const ValueKey('model-services-xai-oauth-signin')),
        findsOneWidget,
      );
    }

    // 在最严苛的 320px + 3x 文本下打开登录弹窗也必须无溢出。
    tester.view.physicalSize = const Size(320, 800);
    await tester.pumpWidget(
      _harness(
        container: container,
        providerId: 'xai',
        textScale: 3.0,
        pollDelay: (_) => pollBlock.future,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('model-services-xai-oauth-signin')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull, reason: '320px 3x dialog');
    expect(find.byKey(const ValueKey('xai-oauth-user-code')), findsOneWidget);

    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('xai-oauth-footer')),
        matching: find.byType(TextButton),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('xai-oauth-login-form')), findsNothing);
  });
}
