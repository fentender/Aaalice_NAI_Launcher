import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:nai_launcher/infrastructure/storage/local_storage_service.dart';
import 'package:nai_launcher/infrastructure/storage/secure_storage_service.dart';
import 'package:nai_launcher/features/agent/agent_chat/providers/agent_chat_notifier.dart';
import 'package:nai_launcher/features/agent/agent_chat/widgets/agent_chat_panel.dart';
import 'package:nai_launcher/features/agent/agent_settings/providers/agent_settings_provider.dart';
import 'package:nai_launcher/features/settings/screens/settings/settings_screen.dart';
import 'package:nai_launcher/features/settings/screens/settings/settings_section.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';
import 'package:nai_launcher/design_system/layouts/interaction_policy.dart';
import 'package:nai_launcher/app/routing/app_routes.dart';
import '../../../helpers/agent_provider_wait.dart';

void main() {
  testWidgets(
    'unconfigured panel shows settings button and new-chat toast across 320px viewports',
    (tester) async {
      final supportDir = Directory.systemTemp.createTempSync(
        'agent_chat_unconfigured_',
      );
      final container = ProviderContainer(
        overrides: [
          localStorageServiceProvider.overrideWithValue(_MemoryLocalStorage()),
          secureStorageServiceProvider.overrideWithValue(
            _MemorySecureStorage(),
          ),
          agentSettingsProvider.overrideWith(
            () => AgentSettingsNotifier(
              supportDirectory: supportDir,
              workspaceDirectory: supportDir,
              environment: const {},
            ),
          ),
          agentChatNotifierProvider.overrideWith(
            () => _SpyAgentChatNotifier(
              supportDir: supportDir,
              workspaceDir: supportDir,
            ),
          ),
        ],
      );
      addTearDown(() {
        container.dispose();
        if (supportDir.existsSync()) supportDir.deleteSync(recursive: true);
      });

      await tester.runAsync(() async {
        container.read(agentChatNotifierProvider);
        container.read(agentSettingsProvider);
        await waitForChatAndSettings(container, agentChatNotifierProvider);
      });
      final notifier =
          container.read(agentChatNotifierProvider.notifier)
              as _SpyAgentChatNotifier;
      notifier.setRouteReady(false);

      Widget buildPanel({
        required Size size,
        required bool fullScreen,
        double textScale = 1.0,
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
              body: InteractionPolicyScope(
                initialPolicy: const InteractionPolicy(
                  modality: InteractionModality.touch,
                  touchAvailable: true,
                  precisePointerAvailable: false,
                ),
                child: SizedBox(
                  width: size.width,
                  height: size.height,
                  child: AgentChatPanel(
                    fullScreen: fullScreen,
                    onExpand: fullScreen && size.height < 500 ? () {} : null,
                  ),
                ),
              ),
            ),
          ),
        );
      }

      for (final (size, fullScreen, scale) in const [
        (Size(320, 420), true, 1.0),
        (Size(320, 420), true, 1.6),
        (Size(320, 640), true, 1.0),
        (Size(320, 640), false, 1.0),
      ]) {
        await tester.pumpWidget(
          buildPanel(size: size, fullScreen: fullScreen, textScale: scale),
        );
        await tester.pump();
        expect(
          tester.takeException(),
          isNull,
          reason: 'no overflow at $size fullScreen=$fullScreen scale=$scale',
        );
        final button = find.byKey(const ValueKey('agent-chat-open-settings'));
        expect(
          button,
          findsOneWidget,
          reason: 'button visible at $size fullScreen=$fullScreen',
        );
        expect(find.text('配置智能体'), findsOneWidget);
        expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
      }

      // Tap top-right + in fullScreen mobile mode when unconfigured.
      await tester.pumpWidget(
        buildPanel(size: const Size(360, 640), fullScreen: true),
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('agent-chat-mobile-new-session')),
      );
      await tester.pump();
      expect(notifier.newSessionCalls, 0);
      expect(find.text('未配置聊天模型，无法新建会话。请先前往设置添加供应商。'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));

      // Tap top-right + in non-fullScreen mode when unconfigured.
      await tester.pumpWidget(
        buildPanel(size: const Size(360, 640), fullScreen: false),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('agent-chat-new-session')));
      await tester.pump();
      expect(notifier.newSessionCalls, 0);
      expect(find.text('未配置聊天模型，无法新建会话。请先前往设置添加供应商。'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));

      // When route becomes ready, tapping + creates a session normally.
      notifier.setRouteReady(true);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('agent-chat-new-session')));
      await tester.pump();
      expect(notifier.newSessionCalls, 1);
      expect(find.text('未配置聊天模型，无法新建会话。请先前往设置添加供应商。'), findsNothing);
    },
  );

  testWidgets(
    'centered settings button navigates to agent settings with default fallback',
    (tester) async {
      final supportDir = Directory.systemTemp.createTempSync(
        'agent_chat_nav_settings_',
      );
      final container = ProviderContainer(
        overrides: [
          localStorageServiceProvider.overrideWithValue(_MemoryLocalStorage()),
          secureStorageServiceProvider.overrideWithValue(
            _MemorySecureStorage(),
          ),
          agentSettingsProvider.overrideWith(
            () => AgentSettingsNotifier(
              supportDirectory: supportDir,
              workspaceDirectory: supportDir,
              environment: const {},
            ),
          ),
          agentChatNotifierProvider.overrideWith(
            () => _SpyAgentChatNotifier(
              supportDir: supportDir,
              workspaceDir: supportDir,
            ),
          ),
        ],
      );
      addTearDown(() {
        container.dispose();
        if (supportDir.existsSync()) supportDir.deleteSync(recursive: true);
      });

      await tester.runAsync(() async {
        container.read(agentChatNotifierProvider);
        container.read(agentSettingsProvider);
        await waitForChatAndSettings(container, agentChatNotifierProvider);
      });
      final notifier =
          container.read(agentChatNotifierProvider.notifier)
              as _SpyAgentChatNotifier;
      notifier.setRouteReady(false);

      // Case 1: fullScreen=true without onOpenSettings pushes SettingsScreen(agent).
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: AgentChatPanel(fullScreen: true, onExpand: () {}),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('agent-chat-open-settings')));
      await tester.pumpAndSettle();
      final settingsScreen = tester.widget<SettingsScreen>(
        find.byType(SettingsScreen),
      );
      expect(settingsScreen.initialSection, SettingsSection.agent);

      // Case 2: fullScreen=false without onOpenSettings uses GoRouter ?section=agent.
      String? navigatedUri;
      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => const Scaffold(
              body: SizedBox(
                width: 420,
                height: 720,
                child: AgentChatPanel(fullScreen: false),
              ),
            ),
          ),
          GoRoute(
            path: AppRoutes.settings,
            builder: (_, state) {
              navigatedUri = state.uri.toString();
              return const Scaffold(body: Text('settings-target'));
            },
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            routerConfig: router,
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('agent-chat-open-settings')));
      await tester.pumpAndSettle();
      expect(navigatedUri, '${AppRoutes.settings}?section=agent');
      expect(find.text('settings-target'), findsOneWidget);
    },
  );
}

class _SpyAgentChatNotifier extends AgentChatNotifier {
  _SpyAgentChatNotifier({
    required super.supportDir,
    required super.workspaceDir,
  }) : super(presetSkills: const []);

  int newSessionCalls = 0;

  void setRouteReady(bool value) {
    state = state.copyWith(routeReady: value);
  }

  @override
  Future<void> newSession() async {
    newSessionCalls++;
  }
}

class _MemoryLocalStorage extends LocalStorageService {
  final Map<String, Object?> _values = {};

  @override
  T? getSetting<T>(String key, {T? defaultValue}) {
    final value = _values[key];
    return value == null ? defaultValue : value as T;
  }

  @override
  Future<void> setSetting<T>(String key, T value) async {
    _values[key] = value;
  }
}

class _MemorySecureStorage extends SecureStorageService {
  @override
  Future<String?> getAgentWebAccessExaApiKey() async => null;
}
