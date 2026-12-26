import 'dart:convert';
import 'package:nai_launcher/features/prompt/application/studio_library.dart';
import 'package:nai_launcher/features/prompt/autocomplete/autocomplete_providers.dart'
    show autocompleteCacheDatabaseProvider;
import 'package:nai_launcher/features/prompt/autocomplete/autocomplete_cache_database.dart';
import 'package:nai_launcher/features/prompt/autocomplete/zh_dictionary_service.dart';
import 'package:nai_launcher/features/prompt/database/datasources/translation_data_source.dart';
import 'package:nai_launcher/features/prompt/autocomplete/fast_tag_service_provider.dart';
import 'package:nai_launcher/features/agent/agent_chat/widgets/agent_question_notifications.dart';
import 'package:nai_launcher/features/agent/agent_chat/models/agent_user_question_request.dart';
import '../../../fixtures/user_questions.dart';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart' as md;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nai_launcher/features/agent/agent/agent_types.dart';
import 'package:nai_launcher/features/agent/agent_chat/widgets/agent_chat_session_picker.dart';
import 'package:nai_launcher/features/settings/shortcuts/shortcut_config.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:nai_launcher/core/constants/storage_keys.dart';
import 'package:nai_launcher/infrastructure/network/web_access/web_access_models.dart';
import 'package:nai_launcher/infrastructure/platform/platform_capabilities.dart';
import 'package:nai_launcher/infrastructure/storage/local_storage_service.dart';
import 'package:nai_launcher/infrastructure/storage/secure_storage_service.dart';
import 'package:nai_launcher/features/agent/data/models/agent/agent_settings.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';
import 'package:nai_launcher/design_system/layouts/interaction_policy.dart';
import 'package:nai_launcher/features/agent/agent_chat/providers/agent_chat_notifier.dart';
import 'package:nai_launcher/features/agent/agent_chat/widgets/agent_chat_panel.dart';
import 'package:nai_launcher/features/agent/agent_settings/providers/agent_settings_provider.dart';
import 'package:nai_launcher/features/prompt/prompt_assistant/providers/web_access_provider.dart';
import 'package:nai_launcher/features/settings/providers/shortcuts_provider.dart';
import 'package:nai_launcher/design_system/components/image_card_hover_motion.dart';
import 'package:nai_launcher/features/library/widgets/image_card/draggable_memory_image.dart';
import 'package:nai_launcher/features/library/widgets/image_detail/file_image_detail_data.dart';
import 'package:nai_launcher/features/library/widgets/image_detail/image_detail_viewer.dart';
import 'package:nai_launcher/features/library/widgets/gallery/draggable_image_card.dart';
import 'package:nai_launcher/shared/providers/mobile_shell_overlay_provider.dart';
import 'package:nai_launcher/features/generation/screens/generation/mobile_layout.dart';
import 'package:nai_launcher/features/generation/screens/generation/widgets/generation_workspace_row.dart';
import 'package:nai_launcher/features/generation/screens/generation/widgets/image_preview.dart';
import 'package:nai_launcher/features/generation/screens/generation/widgets/right_panel.dart';
import 'package:nai_launcher/design_system/theme/core/layered_surface_style.dart';
import 'package:nai_launcher/shared/utils/clipboard_image.dart';
import 'package:nai_launcher/shared/utils/dropped_file_reader.dart';

import '../../../helpers/ink_expectations.dart';
import '../../../helpers/agent_provider_wait.dart';
import '../../../helpers/provider_wait.dart';

void main() {
  late Directory hiveDir;

  setUpAll(() async {
    hiveDir = Directory.systemTemp.createTempSync('agent_chat_panel_hive_');
    Hive.init(hiveDir.path);
    // Memory backend: writes under FakeAsync never finish and lock the box
    await Hive.openBox(StorageKeys.settingsBox, bytes: Uint8List(0));
    await Hive.openBox<String>(
      StorageKeys.replicationQueueBox,
      bytes: Uint8List(0),
    );
    await Hive.openBox<String>(
      StorageKeys.queueExecutionStateBox,
      bytes: Uint8List(0),
    );
  });

  tearDownAll(() async {
    // Bounded wait: a locked box fails fast instead of hitting the watchdog
    await Hive.close().timeout(const Duration(seconds: 10));
    if (hiveDir.existsSync()) hiveDir.deleteSync(recursive: true);
  });

  setUp(() {
    PlatformCapabilities.debugOverride = PlatformCapabilities.forPlatform(
      TargetPlatform.windows,
    );
  });

  tearDown(() => PlatformCapabilities.debugOverride = null);

  testWidgets('手机新图画板只收紧列表末尾已完成回复', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 712);
    addTearDown(tester.view.reset);
    final chat = _ReadyGestureChat();
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(_MemoryLocalStorage()),
        agentChatNotifierProvider.overrideWith(() => chat),
      ],
    );
    addTearDown(container.dispose);
    Future<void> pumpPanel({required bool canvas}) => tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: InteractionPolicyScope(
            initialPolicy: InteractionPolicy.touchFirst,
            child: Scaffold(body: AgentChatPanel(generationCanvas: canvas)),
          ),
        ),
      ),
    );
    final messages = [
      UserMessage.text('First draft'),
      AssistantMessage(
        content: [const AssistantTextContent('First reply')],
        stopReason: StopReason.stop,
      ),
      UserMessage.text('Next draft'),
      AssistantMessage(
        content: [
          const AssistantTextContent(
            'A softer sky.\n\nKeep the mountain shapes.',
          ),
        ],
        stopReason: StopReason.stop,
      ),
    ];
    final footer = find.byKey(
      const ValueKey('agent-assistant-message-footer-3'),
    );
    final action = find.byKey(const ValueKey('agent-assistant-message-copy-3'));
    final retry = find.byKey(const ValueKey('agent-assistant-message-retry-3'));
    final surface = find.byKey(const ValueKey('agent-chat-composer-surface'));
    final lastTurn = find.byKey(const ValueKey('agent-turn-content-1'));
    double bottomPadding(Finder turn, Finder row) =>
        tester.getBottomLeft(turn).dy - tester.getBottomLeft(row).dy;
    double composerGap() =>
        tester.getTopLeft(surface).dy - tester.getBottomLeft(footer).dy;

    await pumpPanel(canvas: true);
    chat.showTranscript(messages);
    await tester.pumpAndSettle();
    expect(composerGap(), closeTo(6, .01));
    expect(tester.getSize(action).shortestSide, greaterThanOrEqualTo(48));
    expect(tester.getSize(retry).shortestSide, greaterThanOrEqualTo(48));
    expect(
      bottomPadding(
        find.byKey(const ValueKey('agent-turn-content-0')),
        find.byKey(const ValueKey('agent-assistant-message-footer-1')),
      ),
      closeTo(18, .01),
    );

    tester.view.viewInsets = const FakeViewPadding(bottom: 200);
    await tester.pumpAndSettle();
    expect(composerGap(), closeTo(6, .01));
    tester.view.resetViewInsets();
    chat.showTranscript(
      [...messages, UserMessage.text('A new turn')],
      streaming: AssistantMessage(
        content: [const AssistantTextContent('Streaming')],
        stopReason: StopReason.pending,
      ),
    );
    await tester.pump();
    expect(bottomPadding(lastTurn, footer), closeTo(18, .01));
    expect(footer, findsOneWidget);

    chat.showTranscript(messages);
    await pumpPanel(canvas: false);
    await tester.pumpAndSettle();
    expect(bottomPadding(lastTurn, footer), closeTo(18, .01));

    final history = [
      ...messages,
      for (var i = 2; i < 12; i++) ...[
        UserMessage.text('Draft $i'),
        AssistantMessage(
          content: [AssistantTextContent('Reply $i')],
          stopReason: StopReason.stop,
        ),
      ],
    ];
    final lastReply = history.removeLast() as AssistantMessage;
    chat.showTranscript(
      history,
      streaming: AssistantMessage(
        content: lastReply.content,
        stopReason: StopReason.pending,
      ),
    );
    await pumpPanel(canvas: true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final transcript = find.descendant(
      of: find.byType(AgentChatPanel),
      matching: find.byType(CustomScrollView),
    );
    await tester.timedDrag(
      transcript,
      const Offset(0, 500),
      const Duration(milliseconds: 800),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    final jump = find.byKey(const ValueKey('agent-chat-jump-to-latest'));
    expect(jump.hitTestable(), findsOneWidget);
    final historyReply = find.text('Reply 7').hitTestable();
    final historyY = tester.getTopLeft(historyReply).dy;
    chat.showTranscript([...history, lastReply]);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(historyReply).dy, closeTo(historyY, .01));
    await tester.tap(jump);
    await tester.pumpAndSettle();
    expect(jump, findsNothing);
    expect(find.text('Reply 11').hitTestable(), findsOneWidget);
  });

  testWidgets(
    'pending question card and footer fit the real panel constraints',
    (tester) async {
      final tempDir = Directory.systemTemp.createTempSync(
        'agent_question_panel_',
      );
      final container = ProviderContainer(
        overrides: [
          localStorageServiceProvider.overrideWithValue(_MemoryLocalStorage()),
          agentChatNotifierProvider.overrideWith(
            () => _TestAgentChatNotifier(
              supportDir: tempDir,
              workspaceDir: tempDir,
            ),
          ),
        ],
      );
      addTearDown(() {
        container.dispose();
        tempDir.deleteSync(recursive: true);
      });
      await tester.runAsync(() async {
        await _waitForInitialized(container);
      });
      final notifier =
          container.read(agentChatNotifierProvider.notifier)
              as _TestAgentChatNotifier;
      notifier.setRunStatus(AgentChatRunStatus.running);
      notifier.setQuestion(
        AgentUserQuestionRequest(
          toolCallId: 'panel-question',
          questions: testQuestions(),
          expiresAt: DateTime.now().add(const Duration(minutes: 2)),
        ),
      );
      tester.view.physicalSize = const Size(1000, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      for (final (width, height) in [
        (360.0, 420.0),
        (700.0, 420.0),
        (360.0, 900.0),
        (700.0, 900.0),
      ]) {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              locale: const Locale('zh'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: SizedBox(
                  width: width,
                  height: height,
                  child: const AgentChatPanel(),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final panel = find.byType(AgentChatPanel);
        final cancel = find.byKey(const ValueKey('user-question-cancel'));
        expect(
          find.byKey(const ValueKey('user-question-card')),
          findsOneWidget,
        );
        expect(cancel.hitTestable(), findsOneWidget);
        expect(
          tester
              .getRect(find.byKey(const ValueKey('user-question-card')))
              .bottom,
          closeTo(tester.getRect(panel).bottom - 8, 0.01),
        );
        expect(
          tester.getRect(panel).contains(tester.getRect(cancel).bottomRight),
          isTrue,
        );
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('session selector is disabled during a session transition', (
    tester,
  ) async {
    final tempDir = Directory.systemTemp.createTempSync(
      'agent_chat_panel_test_',
    );
    late ProviderContainer container;
    addTearDown(() {
      container.dispose();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });
    final storage = _MemoryLocalStorage();
    container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(storage),
        agentChatNotifierProvider.overrideWith(() {
          return _TestAgentChatNotifier(
            supportDir: tempDir,
            workspaceDir: tempDir,
          );
        }),
      ],
    );
    await tester.runAsync(() async {
      await _waitForInitialized(container);
    });

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          locale: Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(width: 240, height: 720, child: AgentChatPanel()),
          ),
        ),
      ),
    );
    expect(
      find.byKey(const ValueKey('agent-chat-compact-header')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('agent-chat-compact-more')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    AgentChatSessionPicker selector() => tester.widget(
      find.byKey(const ValueKey('agent-chat-session-selector')),
    );
    expect(selector().enabled, isTrue);

    final notifier =
        container.read(agentChatNotifierProvider.notifier)
            as _TestAgentChatNotifier;
    notifier.setSessionTransitioning(true);
    await tester.pump();

    expect(selector().enabled, isFalse);
    expect(
      find.byKey(const ValueKey('agent-chat-session-loading')),
      findsOneWidget,
    );

    notifier.setSessionTransitioning(false);
    await tester.pump();
    expect(selector().enabled, isTrue);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          locale: Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(width: 960, height: 720, child: AgentChatPanel()),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey('agent-chat-desktop-header')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Ctrl+V admits clipboard images through the shared rule', (
    tester,
  ) async {
    final tempDir = Directory.systemTemp.createTempSync(
      'agent_chat_panel_paste_test_',
    );
    late ProviderContainer container;
    addTearDown(() {
      container.dispose();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });
    final clipboard = <DroppedFileData>[
      DroppedFileData(
        fileName: 'clip.png',
        bytes: Uint8List.fromList(const [137, 80, 78, 71, 13, 10, 26, 10]),
      ),
      DroppedFileData(
        fileName: 'clip.bmp',
        bytes: Uint8List.fromList([0x42, 0x4D, 0, 0, 0, 0]),
      ),
    ];
    final priorities = <ClipboardContentPriority>[];
    container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(_MemoryLocalStorage()),
        agentChatNotifierProvider.overrideWith(() {
          return _TestAgentChatNotifier(
            supportDir: tempDir,
            workspaceDir: tempDir,
          );
        }),
        clipboardFileReaderProvider.overrideWithValue(({
          required logTag,
          priority = ClipboardContentPriority.image,
          allowVibeFiles = false,
        }) async {
          priorities.add(priority);
          return clipboard.removeAt(0);
        }),
      ],
    );
    await tester.runAsync(() async {
      await _waitForInitialized(container);
    });
    (container.read(agentChatNotifierProvider.notifier)
            as _TestAgentChatNotifier)
        .setRouteReady(true);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          locale: Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(width: 360, height: 720, child: AgentChatPanel()),
          ),
        ),
      ),
    );
    final input = find.byKey(const ValueKey('agent-chat-input'));
    Future<void> pasteWithControlV() async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
    }

    await tester.tap(input);
    await tester.pump();
    await pasteWithControlV();

    expect(priorities, [ClipboardContentPriority.text]);
    expect(
      find.byKey(const ValueKey('agent-chat-attachment-strip')),
      findsOneWidget,
    );
    expect(tester.widget<TextField>(input).controller!.text, '[image1] ');

    await pasteWithControlV();

    expect(find.text('Unsupported image format: clip.bmp'), findsOneWidget);
    expect(tester.widget<TextField>(input).controller!.text, '[image1] ');
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('web access button reads the shared agent configuration', (
    tester,
  ) async {
    final tempDir = Directory.systemTemp.createTempSync(
      'agent_chat_panel_web_access_test_',
    );
    late ProviderContainer container;
    addTearDown(() {
      container.dispose();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });
    final storage = _MemoryLocalStorage({
      StorageKeys.agentSettingsJson: const AgentSettings(
        chat: AgentChatConfig(webAccessEnabled: true),
      ).encode(),
      StorageKeys.agentWebAccessConfigJson: const WebAccessConfig(
        enabled: true,
      ).encode(),
    });
    container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(storage),
        secureStorageServiceProvider.overrideWithValue(_MemorySecureStorage()),
        agentSettingsProvider.overrideWith(
          () => AgentSettingsNotifier(
            supportDirectory: tempDir,
            workspaceDirectory: tempDir,
            environment: const {},
          ),
        ),
        agentChatNotifierProvider.overrideWith(() {
          return _TestAgentChatNotifier(
            supportDir: tempDir,
            workspaceDir: tempDir,
          );
        }),
      ],
    );
    await tester.runAsync(() async {
      await _waitForInitialized(container);
      await waitForAgentSettings(container);
      await waitForProviderState(
        container,
        webAccessConfigProvider,
        (state) => state.initialized,
        '联网设置未完成初始化',
      );
    });
    (container.read(agentChatNotifierProvider.notifier)
            as _TestAgentChatNotifier)
        .setRouteReady(true);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          locale: Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(width: 360, height: 720, child: AgentChatPanel()),
          ),
        ),
      ),
    );

    const key = ValueKey('agent-chat-web-access-toggle');
    IconButton toggle() => tester.widget(find.byKey(key));
    expect(container.read(agentSettingsProvider).error, isEmpty);
    expect(toggle().onPressed, isNotNull);
    expect(toggle().isSelected, isTrue);
    expect(toggle().iconSize, 18);
    expect(
      toggle().style?.overlayColor?.resolve({WidgetState.hovered}),
      Colors.transparent,
    );
    expect(
      find.byKey(const ValueKey('agent-chat-session-controls')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('agent-chat-message-actions')),
      findsOneWidget,
    );
    expect(
      tester.getCenter(find.byKey(key)).dy,
      tester
          .getCenter(find.byKey(const ValueKey('agent-chat-permission-mode')))
          .dy,
    );
    expect(container.read(webAccessConfigProvider).config.enabled, isTrue);
    expect(tester.takeException(), isNull);

    final notifier =
        container.read(agentChatNotifierProvider.notifier)
            as _TestAgentChatNotifier;
    notifier.setRunningActivity(
      const AgentToolActivity(
        toolCallId: 'narrow-running',
        toolName: 'read',
        args: {},
      ),
    );
    await tester.pump();

    expect(find.byKey(const ValueKey('agent-chat-send')), findsOneWidget);
    expect(find.bySemanticsLabel('Stop'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'tool visuals align and image opens the shared metadata detail viewer',
    (tester) async {
      final tempDir = Directory.systemTemp.createTempSync(
        'agent_chat_panel_image_test_',
      );
      final imageFile = File(
        '${tempDir.path}${Platform.pathSeparator}result.png',
      )..writeAsBytesSync(base64Decode(_oneByOnePngBase64));
      late ProviderContainer container;
      addTearDown(() {
        container.dispose();
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });
      final storage = _MemoryLocalStorage();
      container = ProviderContainer(
        overrides: [
          localStorageServiceProvider.overrideWithValue(storage),
          shortcutConfigNotifierProvider.overrideWith(
            _TestShortcutConfigNotifier.new,
          ),
          agentChatNotifierProvider.overrideWith(() {
            return _TestAgentChatNotifier(
              supportDir: tempDir,
              workspaceDir: tempDir,
            );
          }),
        ],
      );
      await tester.runAsync(() async {
        await _waitForInitialized(container);
      });
      final notifier =
          container.read(agentChatNotifierProvider.notifier)
              as _TestAgentChatNotifier;
      notifier.setMessages([
        AssistantMessage(
          content: const [
            ToolCallContent(
              id: 'read-image',
              name: 'read',
              arguments: {'path': 'result.png'},
            ),
          ],
          stopReason: StopReason.toolUse,
        ),
        ToolResultMessage(
          toolCallId: 'read-image',
          toolName: 'read',
          content: const [ToolResultTextContent('Image read successfully')],
        ),
        AssistantMessage(
          content: const [
            ToolCallContent(
              id: 'display-image',
              name: 'display_images',
              arguments: {},
            ),
          ],
          stopReason: StopReason.toolUse,
        ),
        ToolResultMessage(
          toolCallId: 'display-image',
          toolName: 'display_images',
          content: const [ToolResultTextContent('Image displayed')],
          details: {
            'files': [imageFile.path],
          },
        ),
        AssistantMessage(
          content: const [
            ToolCallContent(
              id: 'search-next',
              name: 'web_search',
              arguments: {},
            ),
          ],
          stopReason: StopReason.toolUse,
        ),
        ToolResultMessage(
          toolCallId: 'search-next',
          toolName: 'web_search',
          content: const [ToolResultTextContent('Search completed')],
        ),
      ]);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            locale: Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SizedBox(width: 420, height: 720, child: AgentChatPanel()),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(md.MarkdownBody), findsNothing);
      expect(find.byType(CustomScrollView), findsOneWidget);
      expect(find.text('Worked'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('agent-tool-result-icon-read-image')),
        findsNothing,
        reason: 'a completed Turn starts collapsed',
      );

      await tester.tap(find.byKey(const ValueKey('agent-turn-work-header-0')));
      await tester.pump();

      expect(find.text('Parameters'), findsNothing);
      expect(find.textContaining('"path": "result.png"'), findsNothing);
      expect(
        find.byKey(const ValueKey('agent-turn-tool-result-read-image')),
        findsNothing,
        reason: 'the tool item is the second-level disclosure',
      );

      await tester.tap(
        find.byKey(const ValueKey('agent-turn-tool-item-read-image')),
      );
      await tester.pump();

      expect(find.text('Parameters'), findsOneWidget);
      final argumentsToggle = find.byKey(
        const ValueKey('agent-tool-arguments-toggle'),
      );
      await tester.ensureVisible(argumentsToggle);
      await tester.pumpAndSettle();
      await tester.tap(argumentsToggle);
      await tester.pump();
      expect(find.textContaining('"path": "result.png"'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('agent-tool-result-details-read-image')),
        findsNothing,
        reason: 'the result payload has its own collapsed disclosure',
      );
      await tester.tap(
        find.byKey(const ValueKey('agent-tool-result-read-image')),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('agent-tool-result-details-read-image')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('agent-tool-result-icon-read-image')),
        findsNothing,
        reason: 'a nested result does not repeat the tool status icon',
      );
      final resultColor = Theme.of(
        tester.element(find.byType(AgentChatPanel)),
      ).colorScheme.onSurfaceVariant;
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('agent-tool-result-read-image')),
          matching: find.textContaining('Image read successfully'),
        ),
        findsOneWidget,
      );

      notifier.setRunningActivity(
        const AgentToolActivity(
          toolCallId: 'generate-image',
          toolName: 'generate_image',
          args: {},
        ),
      );
      await tester.pump();
      final activity = find.byKey(
        const ValueKey('agent-tool-activity-generate-image'),
      );
      final activityIconSlot = find.byKey(
        const ValueKey('agent-tool-activity-icon-generate-image'),
      );
      expect(tester.getSize(activityIconSlot), const Size.square(18));
      final activityIcon = tester.widget<Icon>(
        find.descendant(of: activityIconSlot, matching: find.byType(Icon)),
      );
      expect(activityIcon.icon, Icons.auto_awesome_outlined);
      expect(activityIcon.color, resultColor);
      expect(find.text('Generate image'), findsOneWidget);

      expect(
        find.descendant(
          of: activity,
          matching: find.byType(CircularProgressIndicator),
        ),
        findsNothing,
      );
      await tester.pump();

      final image = find.byKey(ValueKey(imageFile.path));
      expect(image, findsOneWidget);
      final fileDrag = tester.widget<DraggableImageCard>(
        find.descendant(of: image, matching: find.byType(DraggableImageCard)),
      );
      expect(fileDrag.localData, {'source': 'agent_chat_internal'});
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(image));
      await tester.pump();
      // Wrappers may defer to the card's cursor; check the hit-tested result.
      expect(
        RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
        SystemMouseCursors.click,
      );
      expect(
        tester
            .widget<ImageCardHoverMotion>(
              find.descendant(
                of: image,
                matching: find.byType(ImageCardHoverMotion),
              ),
            )
            .hovered,
        isTrue,
      );

      await tester.tap(image, buttons: kSecondaryMouseButton);
      await tester.pump();
      for (final label in [
        'Send prompts only',
        'Send to Image2Image',
        'Send to Reverse Prompt',
        'Send to Krita',
        'Upscale',
      ]) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      for (final label in [
        'Send to Vibe Transfer',
        'Send to Precise Reference',
        'Save to Precise Ref Library',
        'Share to Discord',
      ]) {
        expect(find.text(label), findsNothing, reason: label);
      }
      await tester.tapAt(Offset.zero);
      await tester.pump();

      await tester.tap(image);
      await tester.pump();
      await tester.pump();

      final viewer = tester.widget<ImageDetailViewer>(
        find.byType(ImageDetailViewer),
      );
      expect(viewer.showMetadataPanel, isTrue);
      expect(viewer.showThumbnails, isFalse);
      expect(viewer.images, hasLength(1));
      final detail = viewer.images.single as FileImageDetailData;
      expect(detail.filePath, imageFile.path);
    },
  );

  testWidgets('latest user message actions expose copy and edit', (
    tester,
  ) async {
    final tempDir = Directory.systemTemp.createTempSync(
      'agent_chat_panel_message_actions_test_',
    );
    late ProviderContainer container;
    addTearDown(() {
      container.dispose();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });
    final storage = _MemoryLocalStorage();
    container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(storage),
        agentChatNotifierProvider.overrideWith(() {
          return _TestAgentChatNotifier(
            supportDir: tempDir,
            workspaceDir: tempDir,
          );
        }),
      ],
    );
    await tester.runAsync(() async {
      await _waitForInitialized(container);
    });
    final notifier =
        container.read(agentChatNotifierProvider.notifier)
            as _TestAgentChatNotifier;
    notifier.setRouteReady(true);
    final oldTimestamp = DateTime(2026, 8, 27, 14, 20).millisecondsSinceEpoch;
    final latestTimestamp = DateTime(
      2026,
      8,
      27,
      14,
      24,
    ).millisecondsSinceEpoch;
    notifier.setMessages([
      UserMessage.text('older', timestamp: oldTimestamp),
      AssistantMessage(
        content: const [AssistantTextContent('older response')],
        stopReason: StopReason.stop,
      ),
      UserMessage(
        timestamp: latestTimestamp,
        content: [
          const UserTextContent('first '),
          const UserImageContent(
            ImageContent(
              source: ImageSource.base64(
                mimeType: 'image/png',
                base64Data: _oneByOnePngBase64,
              ),
            ),
          ),
          const UserTextContent(' second'),
        ],
      ),
      AssistantMessage(
        content: const [AssistantTextContent('latest response')],
        stopReason: StopReason.stop,
      ),
    ]);

    String? copiedText;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copiedText =
            (call.arguments as Map<Object?, Object?>)['text'] as String?;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          locale: Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(width: 420, height: 720, child: AgentChatPanel()),
          ),
        ),
      ),
    );
    await tester.pump();

    final memoryDrag = tester.widget<DraggableMemoryImage>(
      find.byType(DraggableMemoryImage),
    );
    expect(memoryDrag.localData, {'source': 'agent_chat_internal'});
    expect(
      find.byKey(const ValueKey('agent-assistant-message-retry-3')),
      findsOneWidget,
    );
    final transcript = find.byKey(
      ValueKey(
        'agent-chat-thread-${container.read(agentChatNotifierProvider).activeSessionId}',
      ),
    );
    await tester.drag(transcript, const Offset(0, 300));
    await tester.pump();
    expect(
      tester
          .getSize(find.byKey(const ValueKey('agent-user-message-bubble-2')))
          .width,
      lessThan(300),
    );
    await tester.drag(transcript, const Offset(0, -300));
    await tester.pump();

    final latestMessage = find.byKey(const ValueKey('agent-user-message-2'));
    final actions = find.byKey(const ValueKey('agent-user-message-actions-2'));
    expect(tester.widget<AnimatedOpacity>(actions).opacity, 0);
    expect(
      find.byKey(const ValueKey('agent-user-message-edit-0')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('agent-user-message-edit-2')),
      findsOneWidget,
    );

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(latestMessage));
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.widget<AnimatedOpacity>(actions).opacity, 1);
    expect(find.text('14:24'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('agent-user-message-copy-2')));
    await tester.pump();
    expect(copiedText, 'first [image1] second');
    await tester.pump(const Duration(seconds: 4));

    expect(container.read(agentChatNotifierProvider).messages, hasLength(4));
  });

  testWidgets('jump to latest settles at the end of a long lazy transcript', (
    tester,
  ) async {
    final tempDir = Directory.systemTemp.createTempSync(
      'agent_chat_panel_long_transcript_test_',
    );
    late ProviderContainer container;
    addTearDown(() {
      container.dispose();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });
    container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(_MemoryLocalStorage()),
        agentChatNotifierProvider.overrideWith(() {
          return _TestAgentChatNotifier(
            supportDir: tempDir,
            workspaceDir: tempDir,
          );
        }),
      ],
    );
    await tester.runAsync(() async {
      await _waitForInitialized(container);
    });
    final notifier =
        container.read(agentChatNotifierProvider.notifier)
            as _TestAgentChatNotifier;
    notifier.setRouteReady(true);
    notifier.setMessages([
      for (var index = 0; index < 60; index++) ...[
        UserMessage.text('user $index'),
        AssistantMessage(
          content: [
            AssistantTextContent(
              index == 59
                  ? 'final transcript marker'
                  : 'response $index ${'details ' * (index % 4 + 1)}',
            ),
          ],
          stopReason: StopReason.stop,
        ),
      ],
    ]);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          locale: Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(width: 360, height: 720, child: AgentChatPanel()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('final transcript marker'), findsOneWidget);

    final transcript = find.byType(CustomScrollView);
    expect(transcript, findsOneWidget);
    await tester.drag(transcript, const Offset(0, 500));
    await tester.pumpAndSettle();
    final jumpButton = find.byKey(const ValueKey('agent-chat-jump-to-latest'));
    expect(jumpButton, findsOneWidget);

    await tester.tap(jumpButton);
    await tester.pumpAndSettle();
    expect(jumpButton, findsNothing);
    expect(find.text('final transcript marker'), findsOneWidget);
  });

  testWidgets('mobile panel stays usable at phone drawer width', (
    tester,
  ) async {
    final tempDir = Directory.systemTemp.createTempSync(
      'agent_chat_panel_mobile_test_',
    );
    late ProviderContainer container;
    addTearDown(() {
      container.dispose();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });
    final storage = _MemoryLocalStorage();
    container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(storage),
        agentChatNotifierProvider.overrideWith(() {
          return _TestAgentChatNotifier(
            supportDir: tempDir,
            workspaceDir: tempDir,
          );
        }),
      ],
    );
    await tester.runAsync(() async {
      await _waitForInitialized(container);
    });

    var closed = false;
    var settingsOpened = false;
    Widget buildPanel({
      required double width,
      required double height,
      EdgeInsets padding = EdgeInsets.zero,
      EdgeInsets viewInsets = EdgeInsets.zero,
      TextScaler textScaler = TextScaler.noScaling,
    }) {
      return UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: MediaQuery(
            data: MediaQueryData(
              size: Size(width, height),
              padding: padding,
              viewInsets: viewInsets,
              textScaler: textScaler,
            ),
            child: Scaffold(
              body: InteractionPolicyScope(
                initialPolicy: const InteractionPolicy(
                  modality: InteractionModality.touch,
                  touchAvailable: true,
                  precisePointerAvailable: false,
                ),
                child: SizedBox(
                  width: width,
                  height: height,
                  child: AgentChatPanel(
                    onClose: () => closed = true,
                    onOpenSettings: () => settingsOpened = true,
                    // Session picker scaling is covered by its own shared-widget
                    // tests; keep this regression focused on the composer.
                    headerWrapper: (child) => MediaQuery.withClampedTextScaling(
                      maxScaleFactor: 1.6,
                      child: child,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(
      buildPanel(
        width: 320,
        height: 640,
        padding: const EdgeInsets.only(top: 24, bottom: 28),
      ),
    );
    await tester.pump();
    expect(
      tester
          .getTopLeft(find.byKey(const ValueKey('agent-chat-compact-header')))
          .dy,
      greaterThanOrEqualTo(24),
    );

    for (final key in [
      'agent-chat-collapse',
      'agent-chat-new-session',
      'agent-chat-session-selector',
      'agent-chat-open-settings',
    ]) {
      final target = find.byKey(ValueKey(key));
      expect(target, findsOneWidget, reason: key);
      final size = tester.getSize(target);
      expect(size.height, greaterThanOrEqualTo(48), reason: '$key height');
    }
    expect(find.byKey(const ValueKey('agent-chat-input')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('agent-chat-open-settings')));
    expect(settingsOpened, isTrue);

    final notifier =
        container.read(agentChatNotifierProvider.notifier)
            as _TestAgentChatNotifier;
    notifier.setRouteReady(true);
    await tester.pump();
    final attachmentButton = find.byKey(
      const ValueKey('agent-chat-more-actions'),
    );
    expect(attachmentButton, findsOneWidget);
    expect(tester.getSize(attachmentButton), const Size.square(48));
    for (final key in [
      'agent-chat-input',
      'agent-chat-permission-mode',
      'agent-chat-web-access-toggle',
      'agent-chat-send',
    ]) {
      final target = find.byKey(ValueKey(key));
      expect(target, findsOneWidget, reason: key);
      final size = tester.getSize(target);
      expect(size.width, greaterThanOrEqualTo(44), reason: '$key width');
      expect(size.height, greaterThanOrEqualTo(44), reason: '$key height');
    }
    expect(
      tester.getSize(find.byKey(const ValueKey('agent-chat-context-target'))),
      const Size.square(48),
    );

    for (final width in const [320.0, 360.0, 412.0, 600.0]) {
      for (final scale in const [1.0, 1.6, 2.0]) {
        await tester.pumpWidget(
          buildPanel(
            width: width,
            height: 760,
            textScaler: TextScaler.linear(scale),
          ),
        );
        await tester.pump();
        expect(
          tester.takeException(),
          isNull,
          reason: 'composer overflow at width=$width, textScale=$scale',
        );
        expect(
          tester.getSize(attachmentButton),
          const Size.square(48),
          reason: 'attachment target at width=$width, textScale=$scale',
        );
        expect(
          tester
              .getSize(find.byKey(const ValueKey('agent-chat-send')))
              .shortestSide,
          greaterThanOrEqualTo(44),
        );
        final compactControls = find.byKey(
          const ValueKey('agent-chat-compact-controls'),
        );
        if (compactControls.evaluate().isNotEmpty) {
          expect(
            tester.getSize(compactControls).shortestSide,
            greaterThanOrEqualTo(44),
          );
        } else {
          for (final key in [
            'agent-chat-permission-mode',
            'agent-chat-web-access-toggle',
            'agent-chat-context-target',
          ]) {
            final size = tester.getSize(find.byKey(ValueKey(key)));
            expect(
              size.shortestSide,
              greaterThanOrEqualTo(44),
              reason: '$key target at width=$width, textScale=$scale',
            );
          }
        }
      }
    }

    await tester.pumpWidget(
      buildPanel(
        width: 320,
        height: 640,
        padding: const EdgeInsets.only(bottom: 24),
        viewInsets: const EdgeInsets.only(bottom: 280),
        textScaler: const TextScaler.linear(1.6),
      ),
    );
    await tester.pump();
    final composerBottom = tester
        .getBottomRight(
          find.byKey(const ValueKey('agent-chat-input-container')),
        )
        .dy;
    expect(composerBottom, lessThanOrEqualTo(640 - 280));
    expect(tester.takeException(), isNull);

    final inputFinder = find.byKey(const ValueKey('agent-chat-input'));
    await tester.tap(inputFinder);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'draft',
        selection: TextSelection.collapsed(offset: 5),
        composing: TextRange(start: 0, end: 5),
      ),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(tester.widget<TextField>(inputFinder).controller?.text, 'draft');

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'draft',
        selection: TextSelection.collapsed(offset: 5),
      ),
    );
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(tester.widget<TextField>(inputFinder).controller?.text, 'draft\n');

    await tester.pumpWidget(buildPanel(width: 320, height: 640));
    await tester.pump();
    notifier.setSessionTransitioning(true);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(
      tester.widget<TextField>(inputFinder).controller?.text,
      'draft\n',
      reason: 'a blocked send must not discard the draft',
    );
    notifier.setSessionTransitioning(false);
    await tester.pump();

    await tester.enterText(inputFinder, List.filled(20, 'line').join('\n'));
    await tester.pump();
    expect(
      tester.getSize(find.byKey(const ValueKey('agent-chat-input'))).height,
      lessThanOrEqualTo(176),
    );

    notifier.setError('Request failed');
    await tester.pump();
    final errorDismiss = find.byKey(const ValueKey('agent-chat-error-dismiss'));
    expect(errorDismiss, findsOneWidget);
    expect(tester.getSize(errorDismiss).width, greaterThanOrEqualTo(48));
    expect(tester.getSize(errorDismiss).height, greaterThanOrEqualTo(48));
    await tester.tap(errorDismiss);
    await tester.pump();
    expect(errorDismiss, findsNothing);

    await tester.enterText(inputFinder, 'queued draft');
    notifier.setRunningActivity(
      const AgentToolActivity(
        toolCallId: 'mobile-running',
        toolName: 'read',
        args: {},
      ),
    );
    notifier.setQueuedMessages(20);
    await tester.pumpWidget(buildPanel(width: 320, height: 640));
    await tester.pump();
    expect(find.byKey(const ValueKey('agent-chat-send')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('agent-chat-follow-up')),
      findsNothing,
      reason: 'queued actions stay inside the collapsed queue disclosure',
    );
    expect(
      tester
          .getSize(find.byKey(const ValueKey('agent-chat-send')))
          .shortestSide,
      greaterThanOrEqualTo(44),
      reason: 'agent-chat-send running target',
    );
    expect(find.bySemanticsLabel('Stop'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('agent-chat-queue')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      tester
          .getSize(find.byKey(const ValueKey('agent-chat-follow-up')))
          .shortestSide,
      greaterThanOrEqualTo(44),
    );
    expect(find.byTooltip('Steer current work'), findsWidgets);
    expect(find.bySemanticsLabel('Continue after current task'), findsWidgets);
    final layoutError = tester.takeException();
    expect(
      layoutError,
      isNull,
      reason:
          'header=${tester.getSize(find.byKey(const ValueKey('agent-chat-compact-header')))}, '
          'input=${tester.getSize(find.byKey(const ValueKey('agent-chat-input-container')))}',
    );

    for (final size in const [Size(640, 360), Size(800, 640)]) {
      await tester.pumpWidget(
        buildPanel(width: size.width, height: size.height),
      );
      await tester.pump();
      expect(
        tester.takeException(),
        isNull,
        reason: 'mobile Agent overflow at ${size.width}x${size.height}',
      );
      expect(find.byKey(const ValueKey('agent-chat-send')), findsOneWidget);
    }

    await tester.tap(find.byKey(const ValueKey('agent-chat-collapse')));
    await tester.pump();

    expect(closed, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'mobile generation switches the shared canvas between conversation and manual controls',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.physicalSize = const Size(360, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final tempDir = Directory.systemTemp.createTempSync(
        'agent_chat_generation_panel_test_',
      );
      late ProviderContainer container;
      addTearDown(() {
        container.dispose();
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });
      final storage = _MemoryLocalStorage();
      container = ProviderContainer(
        overrides: [
          studioLibraryProvider.overrideWith(
            (ref, target) async =>
                StudioLibrary(StudioLibrary.template, const []),
          ),
          autocompleteCacheDatabaseProvider.overrideWithValue(
            AutocompleteCacheDatabase(),
          ),
          zhDictionaryServiceProvider.overrideWith(
            () => ZhDictionaryNotifier(
              ZhDictionaryService(translations: TranslationDataSource()),
            ),
          ),
          localStorageServiceProvider.overrideWithValue(storage),
          agentChatNotifierProvider.overrideWith(() {
            return _TestAgentChatNotifier(
              supportDir: tempDir,
              workspaceDir: tempDir,
            );
          }),
        ],
      );
      await tester.runAsync(() async {
        await _waitForInitialized(container);
      });

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            locale: Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SizedBox(
                width: 360,
                height: 720,
                child: AgentQuestionNotifications(
                  child: MobileGenerationLayout(),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final entry = find.byKey(const ValueKey('generation-assistant-action'));
      final compactInput = find.byKey(const ValueKey('canvas-assistant-input'));
      expect(entry.hitTestable(), findsOneWidget);
      expect(tester.getSize(entry).shortestSide, greaterThanOrEqualTo(44));
      expect(compactInput, findsNothing);
      expect(find.byKey(const ValueKey('canvas-agent-menu')), findsNothing);
      expect(
        find.byKey(const ValueKey('studio-generate')).hitTestable(),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('generation-mobile-bottom-bar')),
        findsNothing,
      );

      var hapticCount = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'HapticFeedback.vibrate') hapticCount++;
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      expect(
        find.byKey(const ValueKey('generation-gesture-hint')),
        findsNothing,
      );
      final agentFeedback = find.byKey(
        const ValueKey('generation-agent-gesture-feedback'),
      );
      final promptFeedback = find.byKey(
        const ValueKey('generation-prompt-gesture-feedback'),
      );
      expect(tester.widget<AnimatedOpacity>(agentFeedback).opacity, 0);
      expect(tester.widget<AnimatedOpacity>(promptFeedback).opacity, 0);

      await tester.runAsync(() async {
        await tester.tap(entry);
        await _waitForGenerationTarget(container);
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));
      final conversation = find.byKey(
        const ValueKey('generation-agent-chat-panel'),
      );
      expect(conversation, findsOneWidget);
      expect(tester.getSize(conversation).height, lessThan(360));
      expect(
        tester.getBottomLeft(find.byType(ImagePreviewWidget)).dy,
        lessThanOrEqualTo(tester.getTopLeft(conversation).dy),
      );
      expect(find.byKey(const ValueKey('studio-generate')), findsNothing);
      expect(
        find.byKey(const ValueKey('generation-agent-drawer')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('agent-chat-mobile-header')),
        findsOneWidget,
      );
      final backToManual = find.byKey(
        const ValueKey('generation-manual-action'),
      );
      expect(entry, findsNothing);
      expect(backToManual.hitTestable(), findsOneWidget);
      expect(container.read(mobileShellOverlayNotifierProvider), isEmpty);

      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));

      expect(conversation.hitTestable(), findsNothing);
      expect(compactInput, findsNothing);
      expect(container.read(mobileShellOverlayNotifierProvider), isEmpty);
      await tester.tap(entry);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('generation-manual-action')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));
      expect(entry, findsOneWidget);
      expect(container.read(mobileShellOverlayNotifierProvider), isEmpty);

      final verticalShortcuts = find.byKey(
        const ValueKey('generation-vertical-shortcuts'),
      );
      expect(verticalShortcuts, findsOneWidget);
      Offset previewEdge() {
        final preview = tester
            .getRect(find.byType(ImagePreviewWidget))
            .intersect(tester.getRect(verticalShortcuts));
        expect(preview.height, greaterThan(0));
        return Offset(preview.left + 8, preview.center.dy);
      }

      await tester.timedDragFrom(
        previewEdge(),
        const Offset(140, 20),
        const Duration(milliseconds: 300),
      );
      await tester.pump();
      expect(entry, findsOneWidget);
      expect(find.byKey(const ValueKey('maximized-prompt')), findsNothing);

      await tester.timedDragFrom(
        previewEdge(),
        const Offset(0, -80),
        const Duration(milliseconds: 500),
      );
      await tester.pump(const Duration(milliseconds: 220));
      expect(entry, findsOneWidget);
      expect(hapticCount, 0);

      final reverseDrag = await tester.startGesture(previewEdge());
      await reverseDrag.moveBy(const Offset(0, -100));
      await tester.pump();
      expect(
        tester.widget<AnimatedOpacity>(agentFeedback).opacity,
        greaterThan(0),
      );
      expect(tester.widget<AnimatedOpacity>(promptFeedback).opacity, 0);
      await reverseDrag.moveBy(const Offset(0, 100));
      await reverseDrag.up();
      await tester.pump(const Duration(milliseconds: 220));
      expect(entry, findsOneWidget);
      expect(hapticCount, 1);

      final chat = container.read(agentChatNotifierProvider.notifier);
      await tester.runAsync(() async {
        expect(await chat.activateTarget(null), isTrue);
        await tester.timedDragFrom(
          previewEdge(),
          const Offset(0, -48),
          const Duration(milliseconds: 40),
        );
        await _waitForGenerationTarget(container);
      });
      await tester.pumpAndSettle();
      expect(conversation, findsOneWidget);
      expect(hapticCount, 2);
      expect(container.read(mobileShellOverlayNotifierProvider), isEmpty);

      final notifier =
          container.read(agentChatNotifierProvider.notifier)
              as _TestAgentChatNotifier;
      notifier.setRouteReady(true);
      await tester.pump();
      final chatInput = find.byKey(const ValueKey('agent-chat-input'));
      await tester.pump(const Duration(milliseconds: 240));
      await tester.tap(chatInput);
      await tester.pump();
      await tester.enterText(chatInput, '保留的会话草稿');
      final inputFocus = tester.widget<TextField>(chatInput).focusNode!;
      expect(inputFocus.hasFocus, isTrue);
      tester.view.viewInsets = const FakeViewPadding(bottom: 210);
      addTearDown(tester.view.resetViewInsets);
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pump();
      tester.view.resetViewInsets();
      await tester.pump();
      expect(inputFocus.hasFocus, isFalse);
      expect(container.read(mobileShellOverlayNotifierProvider), isEmpty);

      await tester.tap(chatInput);
      await tester.pump();
      await tester.tapAt(previewEdge());
      await tester.pump();
      expect(inputFocus.hasFocus, isFalse);
      expect(tester.widget<TextField>(chatInput).controller!.text, '保留的会话草稿');
      await tester.timedDrag(
        chatInput,
        const Offset(0, 120),
        const Duration(milliseconds: 500),
      );
      await tester.pump();
      expect(conversation, findsOneWidget);

      final beforeDrag = tester.getSize(conversation).height;
      final resizeHandle = find.byKey(
        const ValueKey('generation-agent-resize'),
      );
      await tester.timedDrag(
        resizeHandle,
        const Offset(0, 40),
        const Duration(milliseconds: 500),
      );
      await tester.pump(const Duration(milliseconds: 220));
      expect(backToManual, findsOneWidget);
      final reducedHeight = tester.getSize(conversation).height;
      expect(reducedHeight, lessThan(beforeDrag));
      await tester.timedDrag(
        resizeHandle,
        const Offset(0, -40),
        const Duration(milliseconds: 500),
      );
      await tester.pump();
      expect(tester.getSize(conversation).height, greaterThan(reducedHeight));
      await tester.timedDrag(
        resizeHandle,
        const Offset(0, 200),
        const Duration(milliseconds: 650),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('studio-generate')), findsOneWidget);

      await tester.timedDragFrom(
        previewEdge(),
        const Offset(0, -120),
        const Duration(milliseconds: 500),
      );
      await tester.pump(const Duration(milliseconds: 220));
      expect(conversation, findsOneWidget);
      final editable = tester.widget<EditableText>(
        find.descendant(of: chatInput, matching: find.byType(EditableText)),
      );
      expect(editable.controller.text, '保留的会话草稿');
      await tester.timedDrag(
        resizeHandle,
        const Offset(0, -120),
        const Duration(milliseconds: 600),
      );
      await tester.pump();
      notifier.setRunStatus(AgentChatRunStatus.running);
      await tester.pump();
      await tester.fling(resizeHandle, const Offset(0, 60), 1600);
      await tester.pump(const Duration(milliseconds: 220));
      expect(entry, findsOneWidget);
      expect(conversation.hitTestable(), findsNothing);
      expect(
        container.read(agentChatNotifierProvider).status,
        AgentChatRunStatus.running,
      );

      final runningIndicator = find.byKey(
        const ValueKey('agent-chat-entry-running'),
      );
      expect(runningIndicator, findsNothing);
      notifier.setQuestion(
        AgentUserQuestionRequest(
          toolCallId: 'question-status',
          questions: testQuestions(),
          expiresAt: DateTime.now().add(const Duration(minutes: 2)),
        ),
      );
      await tester.pump();
      expect(find.text('智能体有问题需要你回答，请打开对话查看。'), findsOneWidget);
      notifier.setRunStatus(AgentChatRunStatus.running);
      await tester.pump();
      expect(find.text('智能体有问题需要你回答，请打开对话查看。'), findsOneWidget);
      expect(runningIndicator, findsNothing);
      notifier.setQuestion(null);
      await tester.pump();
      expect(runningIndicator, findsNothing);
      notifier.setRunStatus(AgentChatRunStatus.idle);
      await tester.pump();
      expect(runningIndicator, findsNothing);
      expect(
        find.descendant(of: entry, matching: find.byIcon(Icons.tune_rounded)),
        findsOneWidget,
      );

      // 等提问通知退出，避免它遮挡提示词编辑器的顶部拖柄。
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(find.text('智能体有问题需要你回答，请打开对话查看。'), findsNothing);
      await tester.timedDragFrom(
        previewEdge(),
        const Offset(0, 120),
        const Duration(milliseconds: 500),
      );
      await tester.pump(const Duration(milliseconds: 220));
      final maximizedPrompt = find.byKey(const ValueKey('maximized-prompt'));
      expect(maximizedPrompt, findsOneWidget);
      expect(
        container.read(mobileShellOverlayNotifierProvider),
        contains(MobileShellOverlay.promptEditor),
      );
      // 空闲时全屏由共用编辑器占据，任务状态栏只在执行期间出现。
      expect(
        find.byKey(const ValueKey('generation-studio-panel')),
        findsOneWidget,
      );
      for (final key in [
        'generation-mobile-status-row',
        'generation-mobile-bottom-bar',
        'generation-add-current-to-queue',
        'canvas-shuffle',
      ]) {
        expect(find.byKey(ValueKey(key)), findsNothing);
      }

      await tester.timedDrag(
        find.byKey(const ValueKey('generation-studio-panel')),
        const Offset(0, -120),
        const Duration(milliseconds: 500),
      );
      await tester.pump();
      expect(maximizedPrompt, findsOneWidget);

      await tester.timedDrag(
        find.byKey(const ValueKey('generation-prompt-editor-drag-handle')),
        const Offset(0, -120),
        const Duration(milliseconds: 500),
      );
      await tester.pump(const Duration(milliseconds: 220));
      expect(maximizedPrompt, findsNothing);
      expect(container.read(mobileShellOverlayNotifierProvider), isEmpty);
      expect(hapticCount, greaterThanOrEqualTo(4));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'mobile shortcuts respect keyboard, reduce motion, landscape and text scale',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 500);
      addTearDown(tester.view.reset);
      final storage = _MemoryLocalStorage();
      final chat = _ReadyGestureChat();
      final container = ProviderContainer(
        overrides: [
          localStorageServiceProvider.overrideWithValue(storage),
          agentChatNotifierProvider.overrideWith(() => chat),
          studioLibraryProvider.overrideWith(
            (ref, target) async =>
                StudioLibrary(StudioLibrary.template, const []),
          ),
        ],
      );
      addTearDown(container.dispose);

      Widget app({required double keyboardInset}) {
        return UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: MediaQuery(
              data: MediaQueryData(
                size: const Size(800, 500),
                viewInsets: EdgeInsets.only(bottom: keyboardInset),
                disableAnimations: true,
                textScaler: const TextScaler.linear(1.5),
              ),
              child: const Scaffold(
                body: SizedBox(
                  width: 800,
                  height: 500,
                  child: MobileGenerationLayout(),
                ),
              ),
            ),
          ),
        );
      }

      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      addTearDown(() => tester.view.resetViewInsets());
      await tester.pumpWidget(app(keyboardInset: 280));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('generation-gesture-hint')),
        findsNothing,
      );
      final shortcuts = find.byKey(
        const ValueKey('generation-vertical-shortcuts'),
      );
      await tester.timedDrag(
        shortcuts,
        const Offset(0, -140),
        const Duration(milliseconds: 400),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('generation-agent-chat-panel')),
        findsNothing,
      );
      expect(chat.activeTarget, isNull);
      expect(chat.firstInitialization, isNull);

      tester.view.viewInsets = const FakeViewPadding();
      await tester.pumpWidget(app(keyboardInset: 0));
      await tester.pump();
      final feedback = tester.widget<AnimatedOpacity>(
        find.byKey(const ValueKey('generation-agent-gesture-feedback')),
      );
      expect(feedback.opacity, 0);
      expect(feedback.duration, Duration.zero);
      expect(
        find.ancestor(
          of: find.byKey(const ValueKey('studio-composer')),
          matching: find.byType(AnimatedSize),
        ),
        findsNothing,
      );

      final gestureArea = tester.getRect(shortcuts);
      final visiblePreview = tester
          .getRect(find.byType(ImagePreviewWidget))
          .intersect(gestureArea);
      expect(visiblePreview.height, greaterThan(0));
      await tester.timedDragFrom(
        Offset(visiblePreview.left + 8, visiblePreview.center.dy),
        const Offset(0, -120),
        const Duration(milliseconds: 400),
      );
      await tester.pump();
      expect(chat.activeTarget, 'generation');
      expect(chat.firstInitialization, SchedulerPhase.postFrameCallbacks);
      expect(
        find.byKey(const ValueKey('generation-agent-chat-panel')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 5));
    },
  );

  testWidgets('mobile layout paints press feedback above its opaque surfaces', (
    tester,
  ) async {
    final notifier = await _pumpInkProbe(
      tester,
      policy: const InteractionPolicy(
        modality: InteractionModality.touch,
        touchAvailable: true,
        precisePointerAvailable: false,
      ),
      child: const SizedBox(width: 360, height: 720, child: AgentChatPanel()),
    );
    notifier
      ..setRouteReady(true)
      ..setError('Request failed');
    await tester.pump();

    final viewport = find.byKey(const ValueKey('agent-chat-mobile-viewport'));
    final theme = Theme.of(tester.element(viewport));
    final dismiss = find.byKey(const ValueKey('agent-chat-error-dismiss'));
    final dismissPress = await pressAndHold(tester, dismiss);
    expectInkOnTop(
      tester,
      viewport,
      ink: theme.colorScheme.surfaceContainerHighest,
      below: theme.colorScheme.surface,
    );
    await dismissPress.cancel();
    await tester.pump(const Duration(milliseconds: 300));

    final composer = find.byKey(const ValueKey('agent-chat-composer-surface'));
    final attach = find.byKey(const ValueKey('agent-chat-more-actions'));
    final attachPress = await pressAndHold(tester, attach);
    expectInkOnTop(
      tester,
      composer,
      ink: theme.highlightColor,
      below: controlSurfaceColor(theme.colorScheme),
    );
    await attachPress.cancel();
    await tester.pump(const Duration(milliseconds: 300));
  });

  testWidgets(
    'desktop right panel paints agent hover feedback above its fill',
    (tester) async {
      final notifier = await _pumpInkProbe(
        tester,
        storage: {StorageKeys.rightPanelTab: 0},
        child: const SizedBox(
          width: 720,
          height: 800,
          child: RightPanel(
            allocation: GenerationRightPanelAllocation(
              width: 720,
              expanded: true,
              canExpand: true,
            ),
          ),
        ),
      );
      notifier.setError('Request failed');
      await tester.pump();

      final panel = find.byKey(const ValueKey('generation-right-panel'));
      final theme = Theme.of(tester.element(panel));
      await hoverOver(
        tester,
        find.byKey(const ValueKey('agent-chat-error-dismiss')),
      );
      expectInkOnTop(
        tester,
        panel,
        ink: theme.colorScheme.surfaceContainerHigh,
        below: theme.colorScheme.surface,
      );
    },
  );
}

Future<_TestAgentChatNotifier> _pumpInkProbe(
  WidgetTester tester, {
  required Widget child,
  InteractionPolicy? policy,
  Map<String, Object?> storage = const {},
}) async {
  final tempDir = Directory.systemTemp.createTempSync('agent_chat_ink_');
  final container = ProviderContainer(
    overrides: [
      localStorageServiceProvider.overrideWithValue(
        _MemoryLocalStorage(storage),
      ),
      agentChatNotifierProvider.overrideWith(
        () =>
            _TestAgentChatNotifier(supportDir: tempDir, workspaceDir: tempDir),
      ),
    ],
  );
  addTearDown(() {
    container.dispose();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });
  await tester.runAsync(() async {
    await _waitForInitialized(container);
  });
  addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: policy == null
                ? child
                : InteractionPolicyScope(initialPolicy: policy, child: child),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return container.read(agentChatNotifierProvider.notifier)
      as _TestAgentChatNotifier;
}

Future<void> _waitForInitialized(ProviderContainer container) =>
    waitForProviderState(
      container,
      agentChatNotifierProvider,
      (state) => state.initialized,
      'Agent 会话未完成初始化',
    );

Future<void> _waitForGenerationTarget(ProviderContainer container) =>
    waitForProviderState(
      container,
      agentChatNotifierProvider,
      (_) =>
          container.read(agentChatNotifierProvider.notifier).activeTarget ==
          'generation',
      '没有切换到生成会话',
    );

class _ReadyGestureChat extends AgentChatNotifier {
  String? _target;
  SchedulerPhase? firstInitialization;

  @override
  AgentChatState build() => const AgentChatState(initialized: true);

  void showTranscript(List<Message> messages, {AssistantMessage? streaming}) {
    state = state.copyWith(
      messages: messages,
      routeReady: true,
      streamingMessage: streaming,
      clearStreamingMessage: streaming == null,
    );
  }

  @override
  String? get activeTarget => _target;

  @override
  Future<void> ensureInitialized() async {
    firstInitialization ??= SchedulerBinding.instance.schedulerPhase;
  }

  @override
  Future<bool> activateTarget(String? target) async {
    _target = target;
    return true;
  }
}

class _TestAgentChatNotifier extends AgentChatNotifier {
  _TestAgentChatNotifier({
    required super.supportDir,
    required super.workspaceDir,
  }) : super(presetSkills: const []);

  void setSessionTransitioning(bool value) {
    state = state.copyWith(
      sessionTransitioning: value,
      sessionContentLoading: value,
    );
  }

  void setMessages(List<Message> messages) {
    state = state.copyWith(messages: messages);
  }

  @override
  Future<UserMessage?> rewindLastUserMessage() async {
    var targetIndex = -1;
    for (var index = state.messages.length - 1; index >= 0; index--) {
      if (state.messages[index] is UserMessage) {
        targetIndex = index;
        break;
      }
    }
    if (targetIndex < 0 || !canManageAgentChatSessions(state)) {
      return null;
    }
    final message = state.messages[targetIndex] as UserMessage;
    state = state.copyWith(messages: state.messages.sublist(0, targetIndex));
    return message;
  }

  void setRunningActivity(AgentToolActivity activity) {
    state = state.copyWith(
      status: AgentChatRunStatus.running,
      activities: [activity],
    );
  }

  void setQuestion(AgentUserQuestionRequest? value) {
    state = state.copyWith(
      questionRequest: value,
      clearQuestionRequest: value == null,
    );
  }

  void setRunStatus(AgentChatRunStatus value) {
    state = state.copyWith(status: value);
  }

  void setQueuedMessages(int count) {
    state = state.copyWith(
      queuedMessages: [
        for (var index = 0; index < count; index++)
          AgentQueuedMessage(
            kind: AgentQueuedMessageKind.steering,
            id: index,
            message: UserMessage.text('queued $index'),
          ),
      ],
    );
  }

  void setError(String value) {
    state = state.copyWith(error: value);
  }

  void setRouteReady(bool value) {
    state = state.copyWith(routeReady: value);
  }
}

class _MemoryLocalStorage extends LocalStorageService {
  _MemoryLocalStorage([Map<String, Object?> initial = const {}]) {
    _values.addAll(initial);
  }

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

class _TestShortcutConfigNotifier extends ShortcutConfigNotifier {
  @override
  Future<ShortcutConfig> build() async => ShortcutConfig.createDefault();
}

const _oneByOnePngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO6qv0YAAAAASUVORK5CYII=';
