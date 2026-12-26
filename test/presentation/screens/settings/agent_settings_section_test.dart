import 'dart:io';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:nai_launcher/features/agent/agent/skill_archive_service.dart';
import 'package:nai_launcher/features/agent/agent/llm_types.dart';
import 'package:nai_launcher/features/agent/agent/skill_catalog.dart';
import 'package:nai_launcher/features/agent/agent/agent_profile_service.dart';
import 'package:nai_launcher/features/agent/agent/harness/harness_types.dart';
import 'package:nai_launcher/core/constants/storage_keys.dart';
import 'package:nai_launcher/infrastructure/storage/local_storage_service.dart';
import 'package:nai_launcher/infrastructure/storage/secure_storage_service.dart';
import 'package:nai_launcher/features/agent/data/models/agent/agent_settings.dart';
import 'package:nai_launcher/features/agent/memory/agent_memory.dart';
import 'package:nai_launcher/features/agent/memory/agent_memory_store.dart';
import 'package:nai_launcher/features/agent/memory/agent_memory_toolbox.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';
import 'package:nai_launcher/features/agent/agent_settings/providers/agent_settings_provider.dart';
import 'package:nai_launcher/features/prompt/data/models/prompt_assistant/prompt_assistant_models.dart';
import 'package:nai_launcher/features/agent/screens/settings/sections/agent/agent_chat_placement_card.dart';
import 'package:nai_launcher/features/agent/screens/settings/sections/agent/agent_profile_actions.dart';
import 'package:nai_launcher/features/agent/screens/settings/sections/agent/skill_management_panel.dart';
import 'package:nai_launcher/features/agent/screens/settings/sections/agent_settings_section.dart';
import 'package:nai_launcher/features/settings/screens/settings/widgets/settings_card.dart';
import 'package:nai_launcher/features/settings/screens/settings/widgets/settings_page_layout.dart';

import '../../../helpers/fake_save_file_picker.dart';
import '../../../helpers/agent_provider_wait.dart';

class _MemoryLocalStorage extends LocalStorageService {
  final Map<String, Object?> _values = {};

  @override
  T? getSetting<T>(String key, {T? defaultValue}) =>
      (_values[key] as T?) ?? defaultValue;

  @override
  Future<void> setSetting<T>(String key, T value) async {
    _values[key] = value;
  }

  @override
  Future<void> setSettings(Map<String, Object?> values) async {
    _values.addAll(values);
  }

  @override
  Future<void> deleteSetting(String key) async {
    _values.remove(key);
  }
}

class _MemorySecureStorage extends SecureStorageService {
  @override
  Future<String?> getAgentWebAccessExaApiKey() async => null;

  @override
  Future<String?> getPromptAssistantApiKey(String providerId) async => null;
}

class _EmptySkillCatalogService extends SkillCatalogService {
  const _EmptySkillCatalogService();

  @override
  Future<SkillCatalogSnapshot> scan({
    required List<SkillRoot> roots,
    Map<String, bool> skillEnabledOverrides = const {},
  }) async => const SkillCatalogSnapshot();
}

class _ManySkillCatalogService extends SkillCatalogService {
  const _ManySkillCatalogService();

  @override
  Future<SkillCatalogSnapshot> scan({
    required List<SkillRoot> roots,
    Map<String, bool> skillEnabledOverrides = const {},
  }) async => SkillCatalogSnapshot(
    entries: [
      for (var index = 0; index < 100; index++)
        SkillCatalogEntry(
          id: 'skill-$index',
          skill: HarnessSkill(
            name: 'skill-$index',
            description: 'Skill $index',
            content: 'Instructions $index',
            filePath: 'skill-$index/SKILL.md',
          ),
          source: SkillSource.workspace,
          safePath: 'workspace:/.../skill-$index/SKILL.md',
          enabled: skillEnabledOverrides['skill-$index'] ?? true,
        ),
    ],
  );
}

class _SourcedSkillCatalogService extends SkillCatalogService {
  const _SourcedSkillCatalogService();

  @override
  Future<SkillCatalogSnapshot> scan({
    required List<SkillRoot> roots,
    Map<String, bool> skillEnabledOverrides = const {},
  }) async => SkillCatalogSnapshot(
    entries: [
      for (final source in SkillSource.values)
        SkillCatalogEntry(
          id: '${source.name}-skill',
          skill: HarnessSkill(
            name: '${source.name}-skill',
            description: '${source.name} description',
            content: '${source.name} instructions',
            filePath: '${source.name}/SKILL.md',
          ),
          source: source,
          safePath: '${source.name}:/.../SKILL.md',
          enabled:
              skillEnabledOverrides['${source.name}-skill'] ??
              source.defaultEnabled,
        ),
    ],
  );
}

void main() {
  testWidgets('智能体设置的窄屏记忆管理与工具共用实时数据', (tester) async {
    final temporary = Directory('tool/.tmp').absolute
      ..createSync(recursive: true);
    final root = temporary.createTempSync('memory-settings-');
    final store = AgentMemoryStore(root);
    const user = (scope: MemoryScope.user, key: '', label: '');
    final toolbox = AgentMemoryToolbox(
      store: store,
      current: () => true,
      activeOwners: () => [user],
      artworkContext: false,
    );
    final tools = {for (final tool in toolbox.tools()) tool.name: tool};
    final capture = Platform.environment['CAPTURE_AGENT_MEMORY'] == '1';
    final boundary = GlobalKey();
    await tester.binding.setSurfaceSize(const Size(320, 740));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
      await root.delete(recursive: true);
    });
    if (capture) {
      await tester.runAsync(() async {
        await (FontLoader(
          'MemoryCapture',
        )..addFont(rootBundle.load('fonts/LXGWZhenKaiGB-Regular.ttf'))).load();
        await (FontLoader(
          'MaterialIcons',
        )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
      });
    }

    Future<void> screenshot(String name) async {
      if (!capture) return;
      await tester.runAsync(() async {
        final render =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await render.toImage(pixelRatio: 2);
        try {
          final bytes = (await image.toByteData(
            format: ui.ImageByteFormat.png,
          ))!;
          final output = Directory('${temporary.path}/agent-memory-screenshots')
            ..createSync(recursive: true);
          File(
            '${output.path}/$name.png',
          ).writeAsBytesSync(bytes.buffer.asUint8List());
        } finally {
          image.dispose();
        }
      });
    }

    Map<String, dynamic> arguments(
      String topic,
      String content,
      String source,
    ) => {'topic': topic, 'content': content, 'source': source};

    final container = ProviderContainer(
      overrides: [
        agentMemoryStoreProvider.overrideWith((_) => store),
        localStorageServiceProvider.overrideWithValue(_MemoryLocalStorage()),
        secureStorageServiceProvider.overrideWithValue(_MemorySecureStorage()),
        agentSettingsProvider.overrideWith(
          () => AgentSettingsNotifier(
            supportDirectory: root,
            workspaceDirectory: root,
            environment: const {},
            skillCatalogService: const _EmptySkillCatalogService(),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.runAsync(() => waitForAgentSettings(container));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData(
            platform: TargetPlatform.android,
            fontFamily: capture ? 'MemoryCapture' : null,
          ),
          builder: (_, child) => RepaintBoundary(key: boundary, child: child),
          home: const Scaffold(
            body: SingleChildScrollView(child: AgentSettingsSection()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final entry = find.byKey(const ValueKey('agent-settings-memory'));
    expect(entry, findsOneWidget);
    await tester.ensureVisible(entry);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.text('还没有记忆'), findsOneWidget);
    await screenshot('01-empty');

    final saved = await tools['save_memory']!.execute('save', {
      ...arguments('人物照明', '人物照优先使用柔和的窗边自然光。', 'explicit'),
      'scope': 'user',
      'category': 'preference',
    });
    final old = saved.details as Map<String, dynamic>;
    expect(old['status'], 'saved');
    await tester.pumpAndSettle();
    expect(find.text('通用 · 偏好 · 用户要求'), findsOneWidget);
    await screenshot('02-list');

    final search = find.descendant(
      of: find.byType(SearchBar),
      matching: find.byType(TextField),
    );
    await tester.enterText(search, '没有的主题');
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的记忆'), findsOneWidget);
    await tester.enterText(search, '照明');
    await tester.pumpAndSettle();
    expect(find.text('人物照明'), findsOneWidget);

    await tester.tap(find.text('人物照明'));
    await tester.pumpAndSettle();
    final editor = find.byType(TextField).last;
    await tester.enterText(editor, '室内人物照优先使用柔光，保留肤质。');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await screenshot('03-edit');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('通用 · 偏好 · 用户编辑'), findsOneWidget);

    final stale = await tools['update_memory']!.execute('stale', {
      ...arguments('人物照明', '人物照优先使用柔和的窗边自然光。', 'learned'),
      'id': old['id'],
      'revision': old['revision'],
    });
    expect(stale.isError, isTrue);
    final read = await tools['read_memory']!.execute('read', {'id': old['id']});
    final receipt = ToolResultMessage(
      toolCallId: 'read',
      toolName: 'read_memory',
      content: read.content,
      details: read.details,
    );
    final live = toolbox.forModel(receipt) as ToolResultMessage;
    expect(live.text, contains('保留肤质'));
    await tester.tap(find.text('人物照明'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    await screenshot('04-delete-confirmation');
    expect(store.list(''), hasLength(1));
    await tester.tap(find.text('删除').last);
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的记忆'), findsOneWidget);
    final after = await tools['read_memory']!.execute('after-delete', {
      'id': old['id'],
    });
    expect(after.isError, isTrue);
    expect((toolbox.forModel(receipt) as ToolResultMessage).isError, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('智能体设置在手机、横屏和桌面宽度无布局溢出', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await tester.binding.setSurfaceSize(const Size(390, 820));
    final root = Directory('tool/.tmp/agent-settings-section-test')
      ..createSync(recursive: true);
    final storage = _MemoryLocalStorage();
    var openedIntegrations = false;
    await storage.setSetting(
      StorageKeys.promptAssistantConfigJson,
      PromptAssistantConfigState.defaults()
          .copyWith(
            providers: const [
              ProviderConfig(
                id: 'test-provider',
                name: 'Test Provider',
                baseUrl: 'https://example.test',
              ),
            ],
            models: const [
              ModelConfig(
                providerId: 'test-provider',
                name: 'test-chat-model',
                displayName: 'Test Chat Model',
                forTask: AssistantTaskType.chat,
              ),
            ],
          )
          .encode(),
    );
    // 在组件测试的时钟里创建设置对象，只有启动时的目录检查使用真实 I/O。
    final settings = AgentSettingsNotifier(
      supportDirectory: root,
      workspaceDirectory: root,
      environment: const {},
      skillCatalogService: const _EmptySkillCatalogService(),
    );
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(storage),
        secureStorageServiceProvider.overrideWithValue(_MemorySecureStorage()),
        agentSettingsProvider.overrideWith(() => settings),
      ],
    );

    try {
      await tester.runAsync(() => waitForAgentSettings(container));
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(3)),
              child: child!,
            ),
            home: Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: AgentSettingsSection(
                  onOpenIntegrations: () => openedIntegrations = true,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.byType(AgentSettingsSection), findsOneWidget);
      expect(find.byType(SettingsPageLayout), findsOneWidget);
      expect(find.byType(AgentChatPlacementCard), findsOneWidget);
      final pageLeft = tester.getTopLeft(find.byType(SettingsPageLayout)).dx;
      expect(tester.getTopLeft(find.byType(SettingsCard).first).dx, pageLeft);
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('settings-page-title'))).dx,
        pageLeft,
      );
      expect(find.text('导入配置'), findsOneWidget);
      expect(find.text('导出配置'), findsOneWidget);
      final panelSelector = find.byKey(
        const ValueKey('agent-settings-panel-selector'),
      );
      expect(panelSelector, findsOneWidget);
      expect(
        find.ancestor(of: panelSelector, matching: find.byType(SettingsCard)),
        findsOneWidget,
      );
      expect(find.byType(TabBar), findsNothing);
      expect(tester.widget<SegmentedButton<int>>(panelSelector).selected, {0});

      final textScaleControl = find.byKey(
        const ValueKey('agent-reading-text-scale'),
      );
      final densityControl = find.byKey(const ValueKey('agent-chat-density'));
      expect(textScaleControl, findsOneWidget);
      expect(densityControl, findsOneWidget);
      expect(
        tester.widget<SegmentedButton<double>>(textScaleControl).selected,
        {1.0},
      );
      expect(
        tester
            .widget<SegmentedButton<AgentChatDensity>>(densityControl)
            .selected,
        {AgentChatDensity.comfortable},
      );
      final l10n = AppLocalizations.of(tester.element(densityControl))!;
      for (final (control, label) in [
        (textScaleControl, '115%'),
        (densityControl, l10n.agentSettings_densityCompact),
      ]) {
        final option = find.descendant(of: control, matching: find.text(label));
        await tester.ensureVisible(option);
        await tester.pumpAndSettle();
        expect(option.hitTestable(), findsOneWidget, reason: label);
        await tester.tap(option);
        await tester.pumpAndSettle();
      }
      expect(
        container.read(agentSettingsProvider).settings.chat.readingTextScale,
        1.15,
      );
      expect(
        container.read(agentSettingsProvider).settings.chat.density,
        AgentChatDensity.compact,
      );
      expect(tester.takeException(), isNull);

      final fullAccess = find.text(l10n.agentSettings_permissionFull);
      await tester.ensureVisible(fullAccess);
      await tester.pumpAndSettle();
      await tester.tap(fullAccess);
      await tester.pumpAndSettle();
      expect(
        container.read(agentSettingsProvider).settings.chat.skipToolApprovals,
        isTrue,
      );
      final stored = storage.getSetting<String>(StorageKeys.agentSettingsJson)!;
      expect(AgentSettings.decode(stored).chat.skipToolApprovals, isTrue);
      expect(
        find.text(l10n.agentSettings_chatFullAccessDescription),
        findsOneWidget,
      );
      final ask = find.text(l10n.agentSettings_permissionAsk);
      await tester.ensureVisible(ask);
      await tester.pumpAndSettle();
      await tester.tap(ask);
      await tester.pumpAndSettle();
      expect(
        container.read(agentSettingsProvider).settings.chat.skipToolApprovals,
        isFalse,
      );

      final modelField = find.byKey(
        const ValueKey('agent-settings-model-field'),
      );
      await tester.ensureVisible(modelField);
      await tester.tap(modelField);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('agent-settings-model-search')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('agent-settings-model-results')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.tap(
        find.byKey(const ValueKey('agent-settings-model-header-close')),
      );
      await tester.pumpAndSettle();

      final manageProviders = find.byKey(
        const ValueKey('agent-settings-open-integrations'),
      );
      await tester.ensureVisible(manageProviders);
      await tester.tap(manageProviders);
      expect(openedIntegrations, isTrue);

      final skillsTab = find.descendant(
        of: panelSelector,
        matching: find.text('Skills'),
      );
      expect(skillsTab, findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.ensureVisible(skillsTab);
      await tester.tap(skillsTab);
      await tester.pumpAndSettle();
      expect(tester.widget<SegmentedButton<int>>(panelSelector).selected, {1});
      expect(find.text('已启用 0/0'), findsOneWidget);
      expect(find.text('没有匹配的 Skill'), findsOneWidget);
      final promptTab = find.descendant(
        of: panelSelector,
        matching: find.text('系统提示词'),
      );
      await tester.ensureVisible(promptTab);
      await tester.tap(promptTab);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('agent-custom-system-prompt')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('agent-system-prompt-mode')),
        findsOneWidget,
      );
      expect(find.text('补充要求'), findsOneWidget);
      expect(find.text('替换正文'), findsOneWidget);
      final promptMode = tester.widget<SegmentedButton<AgentSystemPromptMode>>(
        find.byKey(const ValueKey('agent-system-prompt-mode')),
      );
      expect(promptMode.selected, {AgentSystemPromptMode.append});
      final promptField = tester.widget<TextField>(
        find.byKey(const ValueKey('agent-custom-system-prompt')),
      );
      expect(promptField.controller!.text, isEmpty);
      expect(find.textContaining('无需填写占位符'), findsOneWidget);

      await tester.tap(find.text('替换正文'));
      await tester.pumpAndSettle();
      const builtInIntroduction = 'You are the assistant in TheWorld';
      expect(promptField.controller!.text, startsWith(builtInIntroduction));
      expect(
        promptField.controller!.text,
        isNot(contains('<aaalice_runtime_context>')),
      );
      expect(find.textContaining('用下方内容替换内置正文'), findsOneWidget);

      const custom = '请用中文回答，先给结论。';
      await tester.enterText(
        find.byKey(const ValueKey('agent-custom-system-prompt')),
        custom,
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('预览最终提示词'));
      await tester.tap(find.text('预览最终提示词'));
      await tester.pumpAndSettle();
      final preview = tester
          .widget<SelectableText>(
            find.byKey(const ValueKey('agent-system-prompt-preview')),
          )
          .data!;
      expect(preview, startsWith(custom));
      expect(preview, contains(root.path));
      expect(preview, contains('<aaalice_runtime_context>'));
      expect(preview, isNot(contains(builtInIntroduction)));
      await tester.ensureVisible(find.text('编辑'));
      await tester.tap(find.text('编辑'));
      await tester.pumpAndSettle();
      final savePrompt = find.byKey(const ValueKey('agent-system-prompt-save'));
      await tester.ensureVisible(savePrompt);
      await tester.tap(savePrompt);
      await tester.pumpAndSettle();
      final savedChat = container.read(agentSettingsProvider).settings.chat;
      expect(savedChat.customSystemPrompt, custom);
      expect(savedChat.systemPromptMode, AgentSystemPromptMode.override);

      await tester.ensureVisible(find.text('恢复默认'));
      await tester.tap(find.text('恢复默认'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<SegmentedButton<AgentSystemPromptMode>>(
              find.byKey(const ValueKey('agent-system-prompt-mode')),
            )
            .selected,
        {AgentSystemPromptMode.override},
      );
      await tester.ensureVisible(savePrompt);
      await tester.tap(savePrompt);
      await tester.pumpAndSettle();
      final restoredChat = container.read(agentSettingsProvider).settings.chat;
      expect(restoredChat.customSystemPrompt, startsWith(builtInIntroduction));
      expect(
        restoredChat.customSystemPrompt,
        isNot(contains('<aaalice_runtime_context>')),
      );
      expect(restoredChat.systemPromptMode, AgentSystemPromptMode.override);
      await Scrollable.ensureVisible(
        tester.element(find.text('补充要求')),
        alignment: 0.5,
      );
      await tester.tap(find.text('补充要求'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('agent-custom-system-prompt')),
        '补充的偏好',
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('恢复默认'));
      await tester.tap(find.text('恢复默认'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<SegmentedButton<AgentSystemPromptMode>>(
              find.byKey(const ValueKey('agent-system-prompt-mode')),
            )
            .selected,
        {AgentSystemPromptMode.append},
      );
      expect(find.textContaining('保留内置正文'), findsOneWidget);
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('agent-custom-system-prompt')),
            )
            .controller!
            .text,
        isEmpty,
      );
      expect(tester.takeException(), isNull);

      for (final size in const [
        Size(320, 720),
        Size(600, 800),
        Size(700, 430),
        Size(840, 700),
        Size(1180, 800),
        Size(1600, 900),
      ]) {
        await tester.binding.setSurfaceSize(size);
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(AgentSettingsSection), findsOneWidget);
        expect(
          find.byType(RadioListTile<AgentPermissionMode>),
          findsNWidgets(AgentPermissionMode.values.length),
          reason: '$size',
        );
        expect(tester.takeException(), isNull);
      }
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      debugDefaultTargetPlatformOverride = null;
      await tester.binding.setSurfaceSize(null);
      root.deleteSync(recursive: true);
    }
  });

  test('配置导入预览只认可启用服务商的真实 Chat 模型', () {
    final config = PromptAssistantConfigState.defaults().copyWith(
      providers: const [
        ProviderConfig(
          id: 'enabled',
          name: 'Enabled',
          baseUrl: 'https://enabled.example',
        ),
        ProviderConfig(
          id: 'disabled',
          name: 'Disabled',
          baseUrl: 'https://disabled.example',
          enabled: false,
        ),
      ],
      models: const [
        ModelConfig(
          providerId: 'enabled',
          name: 'chat-model',
          displayName: 'Chat',
          forTask: AssistantTaskType.chat,
        ),
        ModelConfig(
          providerId: 'enabled',
          name: 'llm-model',
          displayName: 'LLM',
          forTask: AssistantTaskType.llm,
        ),
        ModelConfig(
          providerId: 'enabled',
          name: 'default-model',
          displayName: 'Placeholder',
          forTask: AssistantTaskType.chat,
        ),
        ModelConfig(
          providerId: 'disabled',
          name: 'disabled-chat',
          displayName: 'Disabled Chat',
          forTask: AssistantTaskType.chat,
        ),
      ],
    );

    expect(availableAgentModelReferences(config), {'enabled/chat-model'});
  });

  testWidgets('Skills 大列表使用有界惰性视口', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 820));
    final root = Directory('tool/.tmp/agent-settings-skill-list-test')
      ..createSync(recursive: true);
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(_MemoryLocalStorage()),
        secureStorageServiceProvider.overrideWithValue(_MemorySecureStorage()),
        agentSettingsProvider.overrideWith(
          () => AgentSettingsNotifier(
            supportDirectory: root,
            workspaceDirectory: root,
            environment: const {},
            skillCatalogService: const _ManySkillCatalogService(),
          ),
        ),
      ],
    );
    try {
      await tester.runAsync(() => waitForAgentSettings(container));
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            locale: Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SingleChildScrollView(child: AgentSettingsSection()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final panelSelector = find.byKey(
        const ValueKey('agent-settings-panel-selector'),
      );
      final skillsTab = find.descendant(
        of: panelSelector,
        matching: find.text('Skills'),
      );
      await tester.ensureVisible(skillsTab);
      await tester.tap(skillsTab);
      await tester.pumpAndSettle();

      expect(find.text('已启用 100/100'), findsOneWidget);
      expect(find.byType(SwitchListTile), findsWidgets);
      expect(find.byType(SwitchListTile).evaluate().length, lessThan(100));
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await tester.binding.setSurfaceSize(null);
      root.deleteSync(recursive: true);
    }
  });

  testWidgets('Skills 清晰区分图片项目与用户来源及默认状态', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 820));
    final root = Directory('tool/.tmp/agent-settings-skill-source-test')
      ..createSync(recursive: true);
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(_MemoryLocalStorage()),
        secureStorageServiceProvider.overrideWithValue(_MemorySecureStorage()),
        agentSettingsProvider.overrideWith(
          () => AgentSettingsNotifier(
            supportDirectory: root,
            workspaceDirectory: root,
            environment: const {},
            skillCatalogService: const _SourcedSkillCatalogService(),
          ),
        ),
      ],
    );
    try {
      await tester.runAsync(() => waitForAgentSettings(container));
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            locale: Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SingleChildScrollView(child: SkillManagementPanel()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('当前图片项目'), findsOneWidget);
      expect(find.text('Pi 用户'), findsOneWidget);
      expect(find.text('用户全局'), findsOneWidget);
      expect(
        find.text('当前图片项目中的 Skill 会自动启用；Pi 用户与用户全局 Skill 仅在手动开启后使用。'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('agent-skill-workspace-skill')),
            )
            .value,
        isTrue,
      );
      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('agent-skill-piUser-skill')),
            )
            .value,
        isFalse,
      );
      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('agent-skill-commonUser-skill')),
            )
            .value,
        isFalse,
      );
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await tester.binding.setSurfaceSize(null);
      root.deleteSync(recursive: true);
    }
  });

  testWidgets('Skill 导出表单在紧凑与宽屏保持选择和有界呈现', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    final root = Directory('tool/.tmp/agent-skill-export-form-test')
      ..createSync(recursive: true);
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(_MemoryLocalStorage()),
        secureStorageServiceProvider.overrideWithValue(_MemorySecureStorage()),
        agentSettingsProvider.overrideWith(
          () => AgentSettingsNotifier(
            supportDirectory: root,
            workspaceDirectory: root,
            environment: const {},
            skillCatalogService: const _ManySkillCatalogService(),
          ),
        ),
      ],
    );

    Future<void> openExport() async {
      await tester.tap(find.byType(PopupMenuButton<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('导出所选 Skills'));
      await tester.pumpAndSettle();
    }

    Widget buildApp(Size size) => UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(size: size, textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: const Scaffold(
          body: SingleChildScrollView(child: SkillManagementPanel()),
        ),
      ),
    );

    try {
      await tester.runAsync(() => waitForAgentSettings(container));
      await tester.pumpWidget(buildApp(const Size(360, 640)));
      await tester.pumpAndSettle();

      await openExport();
      expect(
        find.byKey(const ValueKey('adaptive-bottom-sheet')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('skill-export-selection-list')),
        findsOneWidget,
      );
      var continueButton = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '继续导出'),
      );
      expect(continueButton.onPressed, isNull);
      await tester.tap(find.widgetWithText(CheckboxListTile, 'skill-0'));
      await tester.pump();
      continueButton = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '继续导出'),
      );
      expect(continueButton.onPressed, isNotNull);
      expect(
        tester
            .widget<CheckboxListTile>(
              find.widgetWithText(CheckboxListTile, 'skill-0'),
            )
            .value,
        isTrue,
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();

      await tester.binding.setSurfaceSize(const Size(1180, 760));
      await tester.pumpWidget(buildApp(const Size(1180, 760)));
      await tester.pumpAndSettle();
      await openExport();
      expect(
        find.byKey(const ValueKey('adaptive-centered-form')),
        findsOneWidget,
      );
      final panelRect = tester.getRect(
        find.byKey(const ValueKey('adaptive-centered-form')),
      );
      expect(panelRect.width, lessThanOrEqualTo(560));
      expect(panelRect.right, lessThanOrEqualTo(1180));
      expect(tester.takeException(), isNull);
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await tester.binding.setSurfaceSize(null);
      root.deleteSync(recursive: true);
    }
  });

  testWidgets('Skill 导入冲突表单在最坏文本与列表组合下可替换和取消', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    final root = Directory('tool/.tmp/agent-skill-import-form-test')
      ..createSync(recursive: true);
    final target = Directory('${root.path}/pi-user/skills');
    Directory('${target.path}/a-conflict').createSync(recursive: true);
    final archive = Archive();
    for (var index = 0; index < 30; index++) {
      final name = index == 0 ? 'a-conflict' : 'skill-import-$index';
      final manifest = Uint8List.fromList(
        ('---\nname: $name\n'
                'description: A deliberately long imported Skill description '
                'for adaptive conflict layout verification $index.\n---\n'
                'Instructions $index')
            .codeUnits,
      );
      archive.addFile(ArchiveFile('$name/SKILL.md', manifest.length, manifest));
    }
    final bytes = Uint8List.fromList(ZipEncoder().encode(archive)!);
    final preview = (await tester.runAsync(
      () => const SkillArchiveService().previewImport(
        bytes: bytes,
        targetDirectory: target,
      ),
    ))!;
    expect(preview.items, hasLength(30));
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(_MemoryLocalStorage()),
        secureStorageServiceProvider.overrideWithValue(_MemorySecureStorage()),
        agentSettingsProvider.overrideWith(
          () => AgentSettingsNotifier(
            supportDirectory: root,
            workspaceDirectory: root,
            environment: const {},
            skillCatalogService: const _EmptySkillCatalogService(),
          ),
        ),
      ],
    );

    try {
      await tester.runAsync(() => waitForAgentSettings(container));
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                size: const Size(360, 640),
                textScaler: const TextScaler.linear(3),
              ),
              child: child!,
            ),
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () =>
                      SkillImportConflictForm.show(context, preview),
                  child: const Text('打开冲突表单'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开冲突表单'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('adaptive-bottom-sheet')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('skill-import-conflict-list')),
        findsOneWidget,
      );
      expect(
        find.widgetWithText(CheckboxListTile, 'a-conflict'),
        findsOneWidget,
      );

      var installButton = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '安装'),
      );
      expect(installButton.onPressed, isNull);
      final conflictTile = find.widgetWithText(CheckboxListTile, 'a-conflict');
      await tester.ensureVisible(conflictTile);
      await tester.pumpAndSettle();
      await tester.tap(conflictTile);
      await tester.pump();
      installButton = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '安装'),
      );
      expect(installButton.onPressed, isNotNull);
      expect(
        tester
            .widget<CheckboxListTile>(
              find.widgetWithText(CheckboxListTile, 'a-conflict'),
            )
            .value,
        isTrue,
      );
      // 滚到全新技能：它不该带复选框，否则会读成“没勾就不装”。
      await tester.scrollUntilVisible(
        find.text('skill-import-1'),
        300,
        scrollable: find.descendant(
          of: find.byKey(const ValueKey('skill-import-conflict-list')),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.widgetWithText(CheckboxListTile, 'skill-import-1'),
        findsNothing,
      );
      expect(find.widgetWithText(ListTile, 'skill-import-1'), findsOneWidget);

      expect(tester.takeException(), isNull);
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();
      expect(target.listSync().single.path, endsWith('a-conflict'));
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await tester.binding.setSurfaceSize(null);
      root.deleteSync(recursive: true);
    }
  });

  testWidgets('全新 Skill 导入不呈现为禁用状态且可直接安装', (tester) async {
    final root = Directory('tool/.tmp/agent-skill-import-fresh-test')
      ..createSync(recursive: true);
    final target = Directory('${root.path}/pi-user/skills');
    final archive = Archive();
    for (final name in const ['alpha-skill', 'beta-skill']) {
      final manifest = Uint8List.fromList(
        ('---\nname: $name\ndescription: Fresh $name.\n---\nBody.').codeUnits,
      );
      archive.addFile(ArchiveFile('$name/SKILL.md', manifest.length, manifest));
    }
    final preview = (await tester.runAsync(
      () => const SkillArchiveService().previewImport(
        bytes: Uint8List.fromList(ZipEncoder().encode(archive)!),
        targetDirectory: target,
      ),
    ))!;
    expect(preview.items.every((item) => !item.conflicts), isTrue);

    try {
      for (final width in const [320.0, 600.0, 840.0, 1180.0, 1600.0]) {
        await tester.binding.setSurfaceSize(Size(width, 800));
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(3)),
              child: child!,
            ),
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  key: const ValueKey('open-fresh-form'),
                  onPressed: () =>
                      SkillImportConflictForm.show(context, preview),
                  child: const Text('打开导入表单'),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('open-fresh-form')));
        await tester.pumpAndSettle();

        expect(
          find.byType(CheckboxListTile),
          findsNothing,
          reason: '宽度 $width 全新导入不应出现复选框',
        );
        expect(
          tester
              .widget<FilledButton>(find.widgetWithText(FilledButton, '安装'))
              .onPressed,
          isNotNull,
          reason: '宽度 $width 全新导入应可直接安装',
        );
        expect(tester.takeException(), isNull, reason: '宽度 $width');

        await tester.tap(find.widgetWithText(TextButton, '取消'));
        await tester.pumpAndSettle();
      }
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.binding.setSurfaceSize(null);
      root.deleteSync(recursive: true);
    }
  });

  testWidgets('配置导入审阅器在极端尺寸保留滚动内容和应用取消操作', (tester) async {
    final profile = const AgentProfileService().exportProfile(
      const AgentSettings(),
    );
    useFakeFilePicker(
      _FakeFilePicker(
        FilePickerResult([
          PlatformFile(
            name: 'agent-profile.json',
            size: profile.length,
            bytes: Uint8List.fromList(profile.codeUnits),
          ),
        ]),
      ),
    );

    final root = Directory('tool/.tmp/agent-profile-dialog-test')
      ..createSync(recursive: true);
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(_MemoryLocalStorage()),
        secureStorageServiceProvider.overrideWithValue(_MemorySecureStorage()),
        agentSettingsProvider.overrideWith(
          () => AgentSettingsNotifier(
            supportDirectory: root,
            workspaceDirectory: root,
            environment: const {},
            skillCatalogService: const _EmptySkillCatalogService(),
          ),
        ),
      ],
    );

    try {
      await tester.runAsync(() => waitForAgentSettings(container));
      for (final scenario in <({Size size, double scale, String surface})>[
        (
          size: const Size(360, 480),
          scale: 1,
          surface: 'adaptive-bottom-sheet',
        ),
        (
          size: const Size(599.9, 700),
          scale: 1,
          surface: 'adaptive-bottom-sheet',
        ),
        (
          size: const Size(600, 500),
          scale: 2,
          surface: 'adaptive-centered-form',
        ),
        (
          size: const Size(839.9, 700),
          scale: 1,
          surface: 'adaptive-centered-form',
        ),
        (
          size: const Size(840, 500),
          scale: 2,
          surface: 'adaptive-centered-form',
        ),
        (
          size: const Size(1600, 900),
          scale: 1,
          surface: 'adaptive-centered-form',
        ),
      ]) {
        await tester.binding.setSurfaceSize(scenario.size);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              locale: const Locale('zh'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  size: scenario.size,
                  textScaler: TextScaler.linear(scenario.scale),
                ),
                child: child!,
              ),
              home: const Scaffold(body: AgentProfileActions()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final importButton = find.widgetWithText(OutlinedButton, '导入配置');
        expect(importButton.hitTestable(), findsOneWidget);
        await tester.tap(importButton);
        await tester.pumpAndSettle();

        expect(find.byKey(ValueKey(scenario.surface)), findsOneWidget);
        expect(
          find.byKey(const Key('agent-profile-import-review-list')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('agent-profile-import-actions-scroll')),
          findsOneWidget,
        );
        expect(find.widgetWithText(FilledButton, '应用').hitTestable(), findsOne);
        expect(find.widgetWithText(TextButton, '取消').hitTestable(), findsOne);
        expect(tester.takeException(), isNull);

        if (scenario.size.width == 1600) {
          await tester.tap(find.widgetWithText(FilledButton, '应用'));
        } else {
          await tester.tap(find.widgetWithText(TextButton, '取消'));
        }
        await tester.pumpAndSettle();
        expect(find.byKey(ValueKey(scenario.surface)), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await tester.binding.setSurfaceSize(null);
      root.deleteSync(recursive: true);
    }
  });
}

class _FakeFilePicker extends FilePicker {
  _FakeFilePicker(this.result);

  final FilePickerResult? result;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async => result;
}
