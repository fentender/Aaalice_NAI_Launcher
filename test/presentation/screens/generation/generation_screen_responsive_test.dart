import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:nai_launcher/shared/core/autocomplete/fast_tag_service_provider.dart';
import 'package:nai_launcher/shared/core/autocomplete/tag_catalog_repository.dart';
import 'package:nai_launcher/shared/presentation/providers/generation/studio_catalog.dart';
import 'package:hive_ce_flutter/hive_ce_flutter.dart';
import 'package:nai_launcher/shared/core/autocomplete/autocomplete_settings.dart'
    as autocomplete;
import 'package:nai_launcher/shared/core/autocomplete/tag_translation_lookup.dart';
import 'package:nai_launcher/shared/core/constants/storage_keys.dart';
import 'package:nai_launcher/shared/core/agent/llm_types.dart';
import 'package:nai_launcher/shared/presentation/services/generation_history_storage_service.dart';
import 'package:nai_launcher/shared/presentation/providers/generation/studio_draft.dart';
import 'package:nai_launcher/shared/presentation/agent_chat/providers/agent_chat_notifier.dart';
import 'package:nai_launcher/shared/presentation/screens/generation/studio_editor.dart';
import 'package:nai_launcher/shared/core/platform/platform_capabilities.dart';
import 'package:nai_launcher/shared/core/shortcuts/shortcut_config.dart';
import 'package:nai_launcher/shared/core/storage/local_storage_service.dart';
import 'package:nai_launcher/shared/data/models/character/character_prompt.dart';
import 'package:nai_launcher/shared/data/datasources/remote/local_image_api.dart';
import 'package:nai_launcher/shared/data/models/image/image_params.dart'
    show ImageParams;
import 'package:nai_launcher/shared/data/models/user/user_subscription.dart';
import 'package:nai_launcher/shared/l10n/app_localizations.dart';
import 'package:nai_launcher/shared/presentation/adaptive/interaction_policy.dart';
import 'package:nai_launcher/shared/presentation/providers/character_prompt_provider.dart';
import 'package:nai_launcher/shared/presentation/providers/generation_layout_mode_provider.dart';
import 'package:nai_launcher/shared/presentation/providers/layout_state_provider.dart';
import 'package:nai_launcher/shared/presentation/providers/prompt_maximize_provider.dart';
import 'package:nai_launcher/shared/presentation/providers/shortcuts_provider.dart';
import 'package:nai_launcher/shared/presentation/providers/subscription_provider.dart';
import 'package:nai_launcher/shared/presentation/providers/generation/workflow_panel_reveal_provider.dart';
import 'package:nai_launcher/shared/presentation/providers/generation/image_workflow_models.dart';
import 'package:nai_launcher/shared/presentation/providers/generation/local_generation_controller.dart';
import 'package:nai_launcher/shared/presentation/providers/generation/local_workflow_draft.dart';
import 'package:nai_launcher/shared/presentation/providers/image_generation_provider.dart';
import 'package:nai_launcher/shared/presentation/screens/generation/desktop_layout.dart';
import 'package:nai_launcher/shared/presentation/screens/generation/generation_screen.dart';
import 'package:nai_launcher/shared/presentation/screens/generation/mobile_layout.dart';
import 'package:nai_launcher/shared/presentation/screens/generation/mobile_generation_workspace.dart';
import 'package:nai_launcher/shared/presentation/screens/generation/studio_dock.dart';
import 'package:nai_launcher/shared/presentation/screens/generation/model_showroom.dart';
import 'package:nai_launcher/shared/presentation/screens/generation/web_style_layout.dart';
import 'package:nai_launcher/shared/presentation/screens/generation/widgets/fixed_tags_sidebar.dart';
import 'package:nai_launcher/shared/presentation/screens/generation/widgets/image_preview.dart';
import 'package:nai_launcher/shared/presentation/screens/generation/widgets/resize_handle.dart';
import 'package:nai_launcher/shared/presentation/widgets/anlas/anlas_balance_chip.dart';
import 'package:nai_launcher/shared/presentation/widgets/anlas/opus_usage_chip.dart';
import 'package:nai_launcher/shared/presentation/widgets/character/mobile_character_manager_sheet.dart';

import '../../../helpers/flutter_error_collector.dart';
import '../../../helpers/memory_local_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory hiveDirectory;

  setUpAll(() async {
    hiveDirectory = await Directory.systemTemp.createTemp('generation-screen-');
    Hive.init(hiveDirectory.path);
    // 内存后端：落盘写一旦从 widget test 的 FakeAsync 时钟发起就不会完成，会锁死 box
    await Hive.openBox<dynamic>(StorageKeys.settingsBox, bytes: Uint8List(0));
  });

  tearDownAll(() async {
    PlatformCapabilities.debugOverride = null;
    // 有界等待：box 被锁死时快速失败，不把整个测试分片拖到看门狗超时
    await Hive.close().timeout(const Duration(seconds: 10));
    await hiveDirectory.delete(recursive: true);
  });

  tearDown(() {
    PlatformCapabilities.debugOverride = null;
  });

  testWidgets('Studio 分类选词只改当前角色负面，取消不写入，替换保护分组、锁定和原文', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    FlutterSecureStorage.setMockInitialValues({
      'studio.localResources': jsonEncode({
        'restricted.3': ['lying'],
        'recent.3': ['lying'],
      }),
    });
    final history = _WorkStorage();
    final lookup = TagTranslationLookup.fromResolver((_) async => {});
    addTearDown(lookup.dispose);
    final container = ProviderContainer(
      overrides: [
        tagTranslationLookupProvider.overrideWithValue(lookup),
        tagCatalogRepositoryProvider.overrideWithValue(_EmptyCatalog()),
        studioCatalogProvider(3).overrideWith(
          (_) async => [
            for (final s in studioSections[3]) s.terms.keys.toList(),
          ],
        ),
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        generationHistoryStorageServiceProvider.overrideWithValue(history),
        localGenerationProvider.overrideWith(_CanvasComputer.new),
        agentChatNotifierProvider.overrideWith(_ReviewAgent.new),
      ],
    );
    addTearDown(container.dispose);
    final image = GeneratedImage(
      id: 'picker',
      width: 1,
      height: 1,
      bytes: base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      ),
    );
    final record = StudioDraft([
      'sitting',
      'walking',
      'waving',
      'sitting, standing, 1.2::smile, blush::, she is sitting here',
    ]);
    final draft = record.toggle(
      record.words.singleWhere((w) => w.label == 'standing'),
    );
    final work = StudioWork(image, null, record, draft);
    await _pumpGeneration(
      tester,
      container: container,
      locale: const Locale('zh'),
      home: StudioEditor(work: work, openChat: () {}),
    );
    Future<void> tap(Finder target) async {
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await tester.pumpAndSettle();
    await tap(find.text('动作表情'));
    await tap(find.text('角色 1'));
    final add = find.byKey(const ValueKey('studio-add-3'));
    await tap(add);
    expect(tester.testTextInput.isVisible, isFalse);
    expect(find.text('躺姿'), findsNothing);
    await tap(find.text('最近使用'));
    expect(find.text('lying'), findsNothing);
    await tap(find.byTooltip('显示受限词'));
    await tap(find.text('躺姿'));
    await tap(find.byTooltip('显示受限词'));
    expect(find.text('躺姿'), findsNothing);
    expect(find.text('确定 · 追加 (0)'), findsOneWidget);
    await tap(find.text('分类库'));
    final input = find.byType(TextField);
    await tester.enterText(input, '挥手');
    await tester.pumpAndSettle();
    expect(find.text('waving'), findsOneWidget);
    await tester.enterText(input, 'looking_at_viewer');
    await tester.pumpAndSettle();
    expect(find.text('看向观众'), findsOneWidget);
    await tester.enterText(input, '');
    await tester.pumpAndSettle();
    await tap(find.text('跪姿'));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('kneeling'), findsNothing);
    await tap(add);
    await tap(find.text('手部动作'));
    await tap(find.text('挥手'));
    await tap(find.text('确定 · 追加 (1)'));
    expect(history.data, isEmpty);
    expect(find.text('waving'), findsWidgets);
    await tap(add);
    await tap(find.text('替换本组'));
    await tap(find.text('跪姿'));
    await tap(find.text('确定 · 替换 (1)'));
    expect(history.data, isEmpty);
    await tap(find.text('更新作品草稿'));
    final saved = StudioDraft.decode(history.data[image.id]!);
    expect(saved.fields, [
      'sitting',
      'walking',
      'waving',
      'standing, 1.2::smile, blush::, she is sitting here, kneeling',
    ]);
    expect(saved.locks, draft.locks);
    await tap(find.text('动作表情'));
    await tap(find.byKey(const ValueKey('studio-add-0')));
    await tap(find.text('最近使用'));
    expect(find.text('kneeling'), findsOneWidget);
    expect(find.text('lying'), findsNothing);
  });

  testWidgets('Studio 中英标签查词不改变锁定、纠错和保存的带权原文', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(340, 780);
    addTearDown(tester.view.reset);
    final history = _WorkStorage();
    final lookup = TagTranslationLookup.fromResolver(
      (keys) async => {if (keys.contains('red_jacket')) 'red_jacket': '红色夹克'},
    );
    addTearDown(lookup.dispose);
    final container = ProviderContainer(
      overrides: [
        tagTranslationLookupProvider.overrideWithValue(lookup),
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        generationHistoryStorageServiceProvider.overrideWithValue(history),
        localGenerationProvider.overrideWith(_CanvasComputer.new),
        agentChatNotifierProvider.overrideWith(_ReviewAgent.new),
      ],
    );
    addTearDown(container.dispose);
    final image = GeneratedImage(
      id: 'bilingual',
      width: 1,
      height: 1,
      bytes: base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      ),
    );
    const longTag =
        'oversized embroidered double-breasted lightweight denim jacket';
    final record = StudioDraft(['1.2::red_jacket::', 'red jacket, $longTag']);
    final draft = record.toggle(record.words.first);
    final work = StudioWork(image, null, record, draft);
    await _pumpGeneration(
      tester,
      container: container,
      locale: const Locale('zh'),
      home: Scaffold(
        body: Builder(
          builder: (ctx) => Column(
            children: [
              for (final check in [false, true])
                TextButton(
                  onPressed: () => Navigator.push(
                    ctx,
                    MaterialPageRoute<void>(
                      builder: (_) => StudioEditor(
                        work: work,
                        checking: check,
                        openChat: () {},
                      ),
                    ),
                  ),
                  child: Text(check ? 'check' : 'edit'),
                ),
            ],
          ),
        ),
      ),
    );
    Future<void> tap(Finder target) async {
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await tap(find.text('edit'));
    expect(find.text('红色夹克'), findsWidgets);
    await tap(find.text('服装'));
    expect(find.text('红色夹克'), findsNWidgets(2));
    expect(find.text('暂无译文'), findsOneWidget);
    expect(
      tester.getSize(find.text(longTag)).height,
      greaterThan(tester.getSize(find.text('red jacket')).height),
    );
    await container
        .read(autocomplete.autocompleteSettingsProvider.notifier)
        .setShowTranslations(false);
    await tester.pumpAndSettle();
    expect(find.text('红色夹克'), findsNothing);
    await container
        .read(autocomplete.autocompleteSettingsProvider.notifier)
        .setShowTranslations(true);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tap(find.text('原文'));
    expect(find.text('红色夹克'), findsNothing);
    expect(find.text(record.fields.first), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tap(find.text('check'));
    expect(find.text('红色夹克'), findsNWidgets(2));
    await tap(find.byKey(ValueKey('keep-${record.issues.single.id}-0')));
    await tap(find.text('确认修改草稿'));
    final result = StudioDraft.decode(history.data[image.id]!);
    expect(result.fields, [record.fields.first, longTag]);
    expect(result.locked(result.words.first), isTrue);
    expect(result.encoded, isNot(contains('红色夹克')));
  });

  testWidgets('Studio 作品检查按作用域双向纠错，保留锁定标签和全局草稿', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(430, 1050);
    addTearDown(tester.view.reset);
    final history = _WorkStorage();
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(
          MemoryLocalStorage()..values[StorageKeys.lastPrompt] = 'denim jacket',
        ),
        generationHistoryStorageServiceProvider.overrideWithValue(history),
        localGenerationProvider.overrideWith(_CanvasComputer.new),
        agentChatNotifierProvider.overrideWith(_ReviewAgent.new),
      ],
    );
    addTearDown(container.dispose);
    final image = GeneratedImage(
      id: 'one',
      width: 1,
      height: 1,
      bytes: base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      ),
    );
    final record = StudioDraft([
      'red jacket, snow',
      'red_jacket, snow',
      '1.2::snow, boots::, A traveler walks home.',
      '',
    ]);
    final draft = record.toggle(record.words.first);
    await _pumpGeneration(
      tester,
      container: container,
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => StudioEditor(
                  work: StudioWork(image, null, record, draft),
                  checking: true,
                  openChat: () {},
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    Future<void> tap(Finder target) async {
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    final global = container.read(generationParamsNotifierProvider);
    await tap(find.text('open'));
    expect(find.text('Both'), findsNWidgets(2));
    await tap(find.text('Ask AI'));
    final chat =
        container.read(agentChatNotifierProvider.notifier) as _ReviewAgent;
    final request = chat.stateForTest.composerText;
    expect(request, contains('"locked":true'));
    expect(request, contains('1.2::snow, boots::'));
    expect(request, isNot(contains('denim jacket')));
    final nonce = RegExp(r'([a-f0-9-]+)\|class').firstMatch(request)!.group(1);
    final char = draft.words.where((w) => w.field == 2).toList();
    chat.reply(
      '$nonce|edit|0.0|locked replacement\n$nonce|edit|${char.first.id}|rain\n$nonce|edit|${char[1].id}|shoes\n$nonce|pair|${char.first.id}|${char[1].id}|possible',
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('locked replacement'), findsNothing);
    expect(find.textContaining('AI suggestion'), findsOneWidget);
    await tap(find.byKey(ValueKey('edit-${char.first.id}')));
    expect(
      tester
          .widget<InkWell>(find.byKey(const ValueKey('keep-0.0:1.0-2')))
          .onTap,
      isNull,
    );
    await tap(find.byKey(const ValueKey('keep-0.0:1.0-0')));
    await tap(find.byKey(const ValueKey('keep-0.12:1.12-2')));
    expect(history.data, isEmpty);
    await tap(find.text('Apply to draft'));
    final saved = StudioDraft.decode(history.data['one']!);
    expect(saved.fields.map((s) => s.trim()), [
      'red jacket',
      'snow',
      '1.2::rain, boots::, A traveler walks home.',
      '',
    ]);
    expect(saved.locked(saved.words.first), isTrue);
    expect(container.read(generationParamsNotifierProvider), global);
    expect(record.fields.first, 'red jacket, snow');
  });

  testWidgets('未登录仍从画布主按钮提交电脑模型和正负提示词', (tester) async {
    PlatformCapabilities.debugOverride = PlatformCapabilities.forPlatform(
      TargetPlatform.android,
    );
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 760);
    addTearDown(tester.view.reset);
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(
          MemoryLocalStorage()..values[StorageKeys.lastPrompt] = 'blue lake',
        ),
        localGenerationProvider.overrideWith(_CanvasComputer.new),
        shortcutConfigNotifierProvider.overrideWith(
          _FakeShortcutConfigNotifier.new,
        ),
      ],
    );
    addTearDown(container.dispose);
    await _pumpMobileWorkspace(
      tester,
      container: container,
      scale: 1,
      inset: 0,
    );
    container
        .read(generationParamsNotifierProvider.notifier)
        .updateNegativePrompt('letters');
    await tester.pump();
    final computer = container.read(localGenerationProvider) as _CanvasComputer;
    expect(find.byType(AnlasBalanceChip), findsNothing);
    await tester.tap(
      find.byKey(const ValueKey('studio-generate')).hitTestable(),
    );
    await tester.pump();
    expect(computer.request?.workflow, 'illustration');
    expect(computer.request?.inputs, {
      'text_1': 'blue lake',
      'text_2': 'letters',
    });
    expect(computer.request?.outputs, ['result']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 500));
  });

  for (final scale in [1.0, 3.0]) {
    for (final (size, inset) in const [
      (Size(800, 360), 0.0),
      (Size(640, 360), 0.0),
      (Size(800, 360), 200.0),
      (Size(360, 760), 0.0),
    ]) {
      testWidgets('mobile prompt and preview at $size, ${scale}x, IME $inset', (
        tester,
      ) async {
        PlatformCapabilities.debugOverride = PlatformCapabilities.forPlatform(
          TargetPlatform.android,
        );
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = inset == 0 ? size : const Size(360, 760);
        tester.view.viewInsets = FakeViewPadding(bottom: inset);
        addTearDown(tester.view.reset);
        final storage = MemoryLocalStorage()
          ..values[StorageKeys.lastPrompt] = 'landscape'
          ..values[StorageKeys.mobileGenerationGestureHintCompleted] = true;
        final container = ProviderContainer(
          overrides: [
            localStorageServiceProvider.overrideWithValue(storage),
            shortcutConfigNotifierProvider.overrideWith(
              _FakeShortcutConfigNotifier.new,
            ),
          ],
        );
        addTearDown(container.dispose);
        try {
          await _pumpMobileWorkspace(
            tester,
            container: container,
            scale: scale,
            inset: inset,
          );
          await tester.pump(const Duration(milliseconds: 100));
          final controller = tester
              .widget<MobileGenerationWorkspace>(
                find.byType(MobileGenerationWorkspace),
              )
              .controller;
          if (inset != 0) {
            controller.openPromptEditor();
            await tester.pumpAndSettle();
            expect(
              find.byKey(const ValueKey('maximized-prompt')),
              findsOneWidget,
            );
            tester.view.physicalSize = size;
            controller.closePromptEditor();
            await tester.pumpAndSettle();
            expect(tester.view.viewInsets.bottom, inset);
          }
          expect(tester.takeException(), isNull);
          final viewport = tester.getRect(
            find.byKey(const ValueKey('generation-workspace')),
          );
          final launcher = find.byKey(
            const ValueKey('generation-collapsed-prompt-launcher'),
          );
          final preview = find.byType(ImagePreviewWidget, skipOffstage: false);
          final entry = tester.getRect(launcher);
          if (entry.height <= viewport.height) {
            expect(entry.top, greaterThanOrEqualTo(viewport.top - 0.01));
            expect(entry.bottom, lessThanOrEqualTo(viewport.bottom + 0.01));
            expect(launcher.hitTestable(), findsOneWidget);
          }
          // 从概览点击区外起手，才能检验工作区会把快捷手势让给滚动。
          final start = Offset(viewport.left + 6, viewport.center.dy);
          if (size.height == 360) {
            await _scrollBetweenPromptAndPreview(
              tester,
              viewport: viewport,
              start: start,
              launcher: launcher,
              preview: preview,
              expectWorkspaceOpen: () {
                expect(controller.agentFullScreen, isFalse);
                expect(container.read(promptMaximizeNotifierProvider), isFalse);
              },
            );
          } else {
            final dock = tester.getRect(find.byType(StudioDock));
            expect(tester.getTopLeft(preview).dy, closeTo(viewport.top, 0.01));
            expect(
              tester.getBottomLeft(preview).dy,
              closeTo(dock.top - 8, 0.01),
            );
            expect(dock.bottom, closeTo(viewport.bottom - 12, 0.01));
            await tester.tap(launcher);
            expect(container.read(promptMaximizeNotifierProvider), isTrue);
            controller.closePromptEditor();
            await tester.dragFrom(start, const Offset(0, -120));
            expect(controller.agentFullScreen, isTrue);
            controller.closeAgentChat();
            await tester.dragFrom(start, const Offset(0, 120));
          }
          expect(container.read(promptMaximizeNotifierProvider), isTrue);
          controller.closePromptEditor();
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 500));
        }
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('generation composition follows local width under touch input', (
    tester,
  ) async {
    final flutterErrors = FlutterErrorCollector.install(tester);
    addTearDown(flutterErrors.restoreAndAssertNoErrors);
    PlatformCapabilities.debugOverride = PlatformCapabilities.forPlatform(
      TargetPlatform.android,
    );

    for (final width in [360.0, 700.0, 840.0, 899.0, 999.0]) {
      await tester.binding.setSurfaceSize(Size(width, 760));
      await _pumpGeneration(tester);
      await tester.pump(const Duration(milliseconds: 100));

      final usesExpandedComposition = width >= 840;
      final expandedLayouts = find.byWidgetPredicate(
        (widget) =>
            widget is DesktopGenerationLayout ||
            widget is WebStyleGenerationLayout,
      );
      expect(
        expandedLayouts,
        usesExpandedComposition ? findsOneWidget : findsNothing,
      );
      expect(
        find.byType(MobileGenerationLayout),
        usesExpandedComposition ? findsNothing : findsOneWidget,
      );
      if (!usesExpandedComposition) {
        expect(find.byType(ModelSwitcher), findsOneWidget);
      }
      flutterErrors.expectNoErrors(reason: 'width=$width');
    }

    await tester.binding.setSurfaceSize(null);
  });

  testWidgets(
    'expanded precise-pointer layout starts at 840 without overflow',
    (tester) async {
      final flutterErrors = FlutterErrorCollector.install(tester);
      addTearDown(flutterErrors.restoreAndAssertNoErrors);
      PlatformCapabilities.debugOverride = PlatformCapabilities.forPlatform(
        TargetPlatform.windows,
      );
      const pointerPolicy = InteractionPolicy(
        modality: InteractionModality.pointer,
        touchAvailable: false,
        precisePointerAvailable: true,
      );

      for (final width in [840.0, 899.0, 999.0, 1180.0, 1600.0]) {
        await tester.binding.setSurfaceSize(Size(width, 800));
        await _pumpGeneration(tester, interactionPolicy: pointerPolicy);
        await tester.pump(const Duration(milliseconds: 100));

        expect(
          find.byWidgetPredicate(
            (widget) =>
                widget is DesktopGenerationLayout ||
                widget is WebStyleGenerationLayout,
          ),
          findsOneWidget,
        );
        expect(find.byType(MobileGenerationLayout), findsNothing);
        final workspaceHeaderCount =
            find
                .byKey(const ValueKey('classic-generation-workspace-header'))
                .evaluate()
                .length +
            find
                .byKey(const ValueKey('web-generation-workspace-header'))
                .evaluate()
                .length;
        expect(workspaceHeaderCount, 1);
        expect(find.text('Canvas'), findsOneWidget);
        expect(find.byIcon(Icons.brush_outlined), findsOneWidget);
        flutterErrors.expectNoErrors(reason: 'width=$width');
      }

      await tester.binding.setSurfaceSize(null);
    },
  );

  // 触屏呈现下拖拽手柄放宽到命中区尺寸，预留宽度必须随之变化，否则固定词槽位溢出并压住左侧手柄。
  testWidgets(
    'expanded touch layout reserves touch-sized handles around fixed tags',
    (tester) async {
      final flutterErrors = FlutterErrorCollector.install(tester);
      addTearDown(flutterErrors.restoreAndAssertNoErrors);
      PlatformCapabilities.debugOverride = PlatformCapabilities.forPlatform(
        TargetPlatform.windows,
      );
      const touchPolicy = InteractionPolicy(
        modality: InteractionModality.touch,
        touchAvailable: true,
        precisePointerAvailable: true,
      );

      for (final width in [840.0, 1180.0, 1600.0]) {
        final container = ProviderContainer(
          overrides: [
            shortcutConfigNotifierProvider.overrideWith(
              _FakeShortcutConfigNotifier.new,
            ),
            layoutStateNotifierProvider.overrideWith(
              _ExpandedFixedTagsLayoutNotifier.new,
            ),
          ],
        );
        addTearDown(container.dispose);
        await tester.binding.setSurfaceSize(Size(width, 800));
        await _pumpGeneration(
          tester,
          container: container,
          interactionPolicy: touchPolicy,
        );
        await tester.pump(const Duration(milliseconds: 100));

        flutterErrors.expectNoErrors(reason: 'width=$width');
        final sidebar = tester.getRect(find.byType(FixedTagsSidebar));
        for (final handle in tester.widgetList(find.byType(ResizeHandle))) {
          final rect = tester.getRect(find.byWidget(handle));
          expect(
            rect.right <= sidebar.left + 0.01 ||
                rect.left >= sidebar.right - 0.01,
            isTrue,
            reason: 'width=$width handle $rect overlaps sidebar $sidebar',
          );
        }

        await tester.pumpWidget(const SizedBox.shrink());
        // 容器在测试结束前不释放，提示词计数的 400ms 防抖必须先走完。
        await tester.pump(const Duration(milliseconds: 500));
      }

      await tester.binding.setSurfaceSize(null);
    },
  );

  testWidgets('手机上请求呈现工作流面板时打开参数抽屉', (tester) async {
    PlatformCapabilities.debugOverride = PlatformCapabilities.forPlatform(
      TargetPlatform.android,
    );
    await tester.binding.setSurfaceSize(const Size(360, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pumpGeneration(tester);
    await tester.pump(const Duration(milliseconds: 100));
    final drawer = find.byKey(const ValueKey('generation-parameters-drawer'));
    expect(drawer, findsNothing);

    ProviderScope.containerOf(
      tester.element(find.byType(GenerationScreen)),
    ).read(workflowPanelRevealProvider.notifier).request();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(drawer, findsOneWidget);
  });

  for (final size in const [
    Size(320, 640),
    Size(360, 760),
    Size(686, 1143),
    Size(839, 760),
    Size(800, 360),
  ]) {
    for (final scale in [1.0, 3.0]) {
      testWidgets(
        '手机全屏提示词可管理已有角色 ${size.width.toInt()}×${size.height.toInt()} ${scale}x',
        (tester) async {
          PlatformCapabilities.debugOverride = PlatformCapabilities.forPlatform(
            TargetPlatform.android,
          );
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = size;
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.view.resetPhysicalSize);
          final container = ProviderContainer(
            overrides: [
              localStorageServiceProvider.overrideWith(
                (ref) => _PromptStateTestStorage(),
              ),
              shortcutConfigNotifierProvider.overrideWith(
                _FakeShortcutConfigNotifier.new,
              ),
              characterPromptNotifierProvider.overrideWith(
                _SingleCharacterNotifier.new,
              ),
            ],
          );
          addTearDown(container.dispose);
          try {
            await _pumpGeneration(
              tester,
              container: container,
              textScaler: TextScaler.linear(scale),
            );
            await tester.pump(const Duration(milliseconds: 100));
            expect(tester.takeException(), isNull);
            expect(find.byType(MobileGenerationLayout), findsOneWidget);
            await _openMobilePromptEditor(tester);
            final characters = find.byKey(
              const ValueKey('generation_prompt_mobile_character_action'),
            );
            expect(characters, findsOneWidget);
            if (size == const Size(800, 360)) {
              final workbench = find.byKey(
                const ValueKey('generation_prompt_mobile_workbench'),
              );
              final editor = find.byKey(
                const ValueKey('generation_prompt_positive_input'),
              );
              expect(
                tester.getSize(editor).height,
                greaterThanOrEqualTo(tester.getSize(workbench).height),
              );
            }
            await tester.ensureVisible(characters);
            await tester.pump();
            expect(characters.hitTestable(), findsOneWidget);
            await tester.tap(characters);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 400));
            final manager = find.byType(MobileCharacterManagerSheet);
            expect(manager, findsOneWidget);
            expect(
              find.descendant(of: manager, matching: find.text('Ada')),
              findsOneWidget,
            );
            expect(tester.takeException(), isNull);
          } finally {
            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump(const Duration(milliseconds: 500));
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  for (final mode in GenerationLayoutMode.values) {
    testWidgets('${mode.name} 布局输入框失焦后焦点回到生成页快捷键锚点', (tester) async {
      PlatformCapabilities.debugOverride = PlatformCapabilities.forPlatform(
        TargetPlatform.windows,
      );
      final container = ProviderContainer(
        overrides: [
          localStorageServiceProvider.overrideWith(
            (ref) => _PromptStateTestStorage(),
          ),
          shortcutConfigNotifierProvider.overrideWith(
            _FakeShortcutConfigNotifier.new,
          ),
          generationLayoutModeNotifierProvider.overrideWith(
            () => _FixedLayoutModeNotifier(mode),
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.binding.setSurfaceSize(const Size(1600, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await _pumpGeneration(
        tester,
        container: container,
        interactionPolicy: const InteractionPolicy(
          modality: InteractionModality.pointer,
          touchAvailable: false,
          precisePointerAvailable: true,
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      const anchorLabel = 'ShortcutAwareWidget(generation)';
      expect(FocusManager.instance.primaryFocus?.debugLabel, anchorLabel);

      final fieldFocus = tester
          .widget<EditableText>(find.byType(EditableText).first)
          .focusNode;
      fieldFocus.requestFocus();
      await tester.pump();
      // 与桌面端点输入框外部的处理一致
      fieldFocus.unfocus();
      await tester.pump();

      expect(FocusManager.instance.primaryFocus?.debugLabel, anchorLabel);

      // 提示词 token 计数的 400ms 防抖
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 150));
    });
  }

  testWidgets('layout state survives the 840 precise-pointer boundary', (
    tester,
  ) async {
    final flutterErrors = FlutterErrorCollector.install(tester);
    addTearDown(flutterErrors.restoreAndAssertNoErrors);
    PlatformCapabilities.debugOverride = PlatformCapabilities.forPlatform(
      TargetPlatform.windows,
    );
    const pointerPolicy = InteractionPolicy(
      modality: InteractionModality.pointer,
      touchAvailable: false,
      precisePointerAvailable: true,
    );
    final container = ProviderContainer(
      overrides: [
        shortcutConfigNotifierProvider.overrideWith(
          _FakeShortcutConfigNotifier.new,
        ),
        layoutStateNotifierProvider.overrideWith(
          _ExpandedFixedTagsLayoutNotifier.new,
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.binding.setSurfaceSize(const Size(839, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pumpGeneration(
      tester,
      container: container,
      interactionPolicy: pointerPolicy,
    );
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(MobileGenerationLayout), findsOneWidget);
    expect(
      find.byKey(const Key('generation-fixed-tags-overlay')),
      findsOneWidget,
    );

    await tester.binding.setSurfaceSize(const Size(840, 760));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(MobileGenerationLayout), findsNothing);
    expect(
      container.read(layoutStateNotifierProvider).fixedTagsSidebarExpanded,
      isTrue,
    );

    await tester.binding.setSurfaceSize(const Size(839, 760));
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      find.byKey(const Key('generation-fixed-tags-overlay')),
      findsOneWidget,
    );
    // Token 计数有 400ms 防抖（prompt_token_counter_provider.dart）。这条用例的
    // container 由 addTearDown 释放，晚于框架的挂起计时器检查，先走完计时器。
    await tester.pump(const Duration(milliseconds: 400));
    flutterErrors.expectNoErrors(reason: '839↔840 boundary transition');
  });

  testWidgets('prompt editing state survives the 839 to 840 layout switch', (
    tester,
  ) async {
    PlatformCapabilities.debugOverride = PlatformCapabilities.forPlatform(
      TargetPlatform.windows,
    );
    const pointerPolicy = InteractionPolicy(
      modality: InteractionModality.pointer,
      touchAvailable: false,
      precisePointerAvailable: true,
    );
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWith(
          (ref) => _PromptStateTestStorage(),
        ),
        shortcutConfigNotifierProvider.overrideWith(
          _FakeShortcutConfigNotifier.new,
        ),
      ],
    );
    await tester.binding.setSurfaceSize(const Size(839, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pumpGeneration(
      tester,
      container: container,
      interactionPolicy: pointerPolicy,
    );
    await tester.pump(const Duration(milliseconds: 100));

    final positiveMode = find.byKey(
      const ValueKey('generation_prompt_compact_positive_mode'),
    );
    final negativeMode = find.byKey(
      const ValueKey('generation_prompt_compact_negative_mode'),
    );
    expect(positiveMode, findsOneWidget);
    expect(negativeMode, findsOneWidget);
    await tester.tap(negativeMode);
    await tester.pump();
    expect(
      find.byKey(const ValueKey('generation_prompt_negative_input')),
      findsOneWidget,
    );
    await tester.tap(positiveMode);
    await tester.pump();

    final mobileEditor = find.descendant(
      of: find.byKey(const ValueKey('generation_prompt_positive_input')),
      matching: find.byType(EditableText),
    );
    expect(mobileEditor, findsOneWidget);
    final before = tester.widget<EditableText>(mobileEditor);
    await tester.tap(mobileEditor);
    await tester.pump();
    expect(before.focusNode.hasFocus, isTrue);
    final focusedEditingValue = before.controller.value;

    await tester.binding.setSurfaceSize(const Size(840, 700));
    await tester.pump();

    final desktopEditor = find.descendant(
      of: find.byKey(const ValueKey('generation_prompt_positive_input')),
      matching: find.byType(EditableText),
    );
    expect(desktopEditor, findsOneWidget);
    final after = tester.widget<EditableText>(desktopEditor);
    expect(identical(after.controller, before.controller), isTrue);
    expect(after.controller.value, focusedEditingValue);
    expect(identical(after.focusNode, before.focusNode), isTrue);
    expect(after.focusNode.hasFocus, isTrue);
    after.focusNode.unfocus();
    tester.testTextInput.hide();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
    await tester.pump(const Duration(milliseconds: 250));
  });

  testWidgets(
    '320-wide 3x compact layout keeps focused prompt and actions above IME',
    (tester) async {
      final flutterErrors = FlutterErrorCollector.install(tester);
      addTearDown(flutterErrors.restoreAndAssertNoErrors);
      PlatformCapabilities.debugOverride = PlatformCapabilities.forPlatform(
        TargetPlatform.android,
      );
      const size = Size(320, 760);
      const safePadding = EdgeInsets.only(top: 24, bottom: 16);
      const keyboardInset = 300.0;
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final container = ProviderContainer(
        overrides: [
          localStorageServiceProvider.overrideWith(
            (ref) => _PromptStateTestStorage(),
          ),
          shortcutConfigNotifierProvider.overrideWith(
            _FakeShortcutConfigNotifier.new,
          ),
        ],
      );

      await _pumpGeneration(
        tester,
        container: container,
        textScaler: const TextScaler.linear(3),
        padding: safePadding,
        viewPadding: safePadding,
        viewInsets: const EdgeInsets.only(bottom: keyboardInset),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(MobileGenerationLayout), findsOneWidget);
      final launcher = find.byKey(
        const ValueKey('generation-collapsed-prompt-launcher'),
      );
      expect(launcher.hitTestable(), findsOneWidget);
      await tester.tap(launcher);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      final promptInput = find.descendant(
        of: find.byKey(
          const ValueKey('generation_prompt_positive_input'),
          skipOffstage: false,
        ),
        matching: find.byType(EditableText, skipOffstage: false),
      );
      expect(promptInput, findsOneWidget);
      await tester.ensureVisible(promptInput);
      await tester.pump();
      await tester.tap(promptInput);
      await tester.pump();
      expect(
        tester.widget<EditableText>(promptInput).focusNode.hasFocus,
        isTrue,
      );

      final usableRect = Rect.fromLTRB(
        0,
        safePadding.top,
        size.width,
        size.height - keyboardInset,
      );
      final promptSurface = find.byKey(
        const ValueKey('generation_prompt_compact_surface'),
      );
      final closeAction = find.byKey(
        const ValueKey('generation-prompt-editor-close'),
      );
      for (final criticalControl in [promptSurface, closeAction]) {
        final controlRect = tester.getRect(criticalControl);
        expect(
          controlRect.left >= usableRect.left &&
              controlRect.top >= usableRect.top &&
              controlRect.right <= usableRect.right &&
              controlRect.bottom <= usableRect.bottom,
          isTrue,
          reason: '$criticalControl should remain inside the usable viewport',
        );
      }
      expect(closeAction.hitTestable(), findsOneWidget);
      flutterErrors.expectNoErrors(
        reason: '320 width with 3x text, SafeArea, and IME',
      );

      await tester.tap(closeAction);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await tester.pump(const Duration(milliseconds: 200));
    },
  );

  testWidgets(
    'mobile balance group keeps the extra usage chip intact at 320 and 3x',
    (tester) async {
      final flutterErrors = FlutterErrorCollector.install(tester);
      addTearDown(flutterErrors.restoreAndAssertNoErrors);
      PlatformCapabilities.debugOverride = PlatformCapabilities.forPlatform(
        TargetPlatform.android,
      );
      addTearDown(() => tester.binding.setSurfaceSize(null));

      for (final scenario in const [
        (width: 320.0, textScale: 1.0),
        (width: 320.0, textScale: 3.0),
        (width: 600.0, textScale: 3.0),
      ]) {
        final reason =
            'width=${scenario.width}, textScale=${scenario.textScale}';
        final container = ProviderContainer(
          overrides: [
            shortcutConfigNotifierProvider.overrideWith(
              _FakeShortcutConfigNotifier.new,
            ),
            subscriptionNotifierProvider.overrideWith(
              _ExtraUsageSubscriptionNotifier.new,
            ),
          ],
        );
        addTearDown(container.dispose);
        await tester.binding.setSurfaceSize(Size(scenario.width, 760));
        await _pumpGeneration(
          tester,
          container: container,
          textScaler: TextScaler.linear(scenario.textScale),
        );
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.byType(MobileGenerationLayout), findsOneWidget);
        flutterErrors.expectNoErrors(reason: reason);
        await tester.tap(find.byKey(const ValueKey('studio-tools')));
        await tester.pumpAndSettle();
        final barRect = tester
            .getRect(find.byKey(const ValueKey('studio-tools-content')))
            .inflate(0.01);
        final groupRect = tester
            .getRect(
              find.byKey(const ValueKey('generation-mobile-balance-group')),
            )
            .inflate(0.01);
        for (final part in [
          find.byType(OpusUsageChip),
          find.byType(AnlasBalanceChip),
          find.text('+200%'),
        ]) {
          final rect = tester.getRect(part);
          expect(
            groupRect.contains(rect.topLeft) &&
                groupRect.contains(rect.bottomRight) &&
                barRect.contains(rect.topLeft) &&
                barRect.contains(rect.bottomRight),
            isTrue,
            reason: '$reason clipped $part at $rect',
          );
        }
        expect(find.text('45%'), findsOneWidget, reason: reason);
        expect(
          find.text('+200%').hitTestable(),
          findsOneWidget,
          reason: reason,
        );
        expect(
          find
              .byKey(const ValueKey('generation-add-current-to-queue'))
              .hitTestable(),
          findsOneWidget,
          reason: reason,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        // 容器在测试结束前不释放，提示词计数的 400ms 防抖必须先走完。
        await tester.pump(const Duration(milliseconds: 500));
      }
    },
  );

  testWidgets('fixed-tags state survives overlay to side-panel transition', (
    tester,
  ) async {
    final flutterErrors = FlutterErrorCollector.install(tester);
    addTearDown(flutterErrors.restoreAndAssertNoErrors);
    PlatformCapabilities.debugOverride = PlatformCapabilities.forPlatform(
      TargetPlatform.android,
    );
    final container = ProviderContainer(
      overrides: [
        shortcutConfigNotifierProvider.overrideWith(
          _FakeShortcutConfigNotifier.new,
        ),
        layoutStateNotifierProvider.overrideWith(
          _ExpandedFixedTagsLayoutNotifier.new,
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.binding.setSurfaceSize(const Size(700, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pumpGeneration(tester, container: container);
    await tester.pump(const Duration(milliseconds: 100));

    expect(
      find.byKey(const Key('generation-fixed-tags-overlay')),
      findsOneWidget,
    );
    expect(find.byType(FixedTagsSidebar), findsOneWidget);

    await tester.binding.setSurfaceSize(const Size(900, 760));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));

    expect(
      find.byKey(const Key('generation-fixed-tags-overlay')),
      findsNothing,
    );
    expect(find.byType(FixedTagsSidebar), findsOneWidget);
    expect(
      container.read(layoutStateNotifierProvider).fixedTagsSidebarExpanded,
      isTrue,
    );
    flutterErrors.expectNoErrors(
      reason: 'fixed-tags overlay to side-panel transition',
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 150));
  });
}

Future<void> _pumpMobileWorkspace(
  WidgetTester tester, {
  required ProviderContainer container,
  required double scale,
  required double inset,
}) => _pumpGeneration(
  tester,
  container: container,
  textScaler: TextScaler.linear(scale),
  interactionPolicy: InteractionPolicy.touchFirst,
  padding: EdgeInsets.only(top: 24, bottom: inset == 0 ? 24 : 0),
  viewPadding: const EdgeInsets.only(top: 24, bottom: 24),
  viewInsets: EdgeInsets.only(bottom: inset),
  home: Scaffold(
    body: const SafeArea(
      bottom: false,
      child: Column(
        children: [
          // 为壳层状态条预留空间，使短横屏工作区与实测的 60.2 dp 一致。
          SizedBox(height: 27.8),
          Expanded(child: GenerationScreen()),
        ],
      ),
    ),
    bottomNavigationBar: inset == 0
        ? SafeArea(top: false, child: SizedBox(height: scale == 1 ? 64 : 84))
        : null,
  ),
);

Future<void> _scrollBetweenPromptAndPreview(
  WidgetTester tester, {
  required Rect viewport,
  required Offset start,
  required Finder launcher,
  required Finder preview,
  required VoidCallback expectWorkspaceOpen,
}) async {
  expect(tester.getRect(launcher).intersect(viewport).height, greaterThan(0));
  expect(tester.getSize(preview).height, greaterThan(96));
  final initialPreviewTop = tester.getTopLeft(preview).dy;
  await tester.dragFrom(start, const Offset(0, 420));
  await tester.pumpAndSettle();
  expectWorkspaceOpen();
  final previewRect = tester.getRect(preview);
  expect(previewRect.top, greaterThan(initialPreviewTop));
  expect(previewRect.top, closeTo(viewport.top, 0.01));
  final visiblePreview = previewRect.intersect(viewport);
  expect(visiblePreview.height, closeTo(viewport.height, 0.01));
  final hitPoint = Alignment(0, visiblePreview.height / previewRect.height - 1);
  expect(preview.hitTestable(at: hitPoint), findsOneWidget);
  await tester.dragFrom(start, const Offset(0, -420));
  await tester.pumpAndSettle();
  expectWorkspaceOpen();
  final reachableEntry = tester.getRect(launcher).intersect(viewport);
  await tester.tapAt(reachableEntry.center);
}

Future<void> _pumpGeneration(
  WidgetTester tester, {
  Locale locale = const Locale('en'),
  ProviderContainer? container,
  TextScaler textScaler = TextScaler.noScaling,
  EdgeInsets padding = EdgeInsets.zero,
  EdgeInsets viewPadding = EdgeInsets.zero,
  EdgeInsets viewInsets = EdgeInsets.zero,
  InteractionPolicy? interactionPolicy,
  Widget home = const Scaffold(body: GenerationScreen()),
}) {
  final app = MaterialApp(
    locale: locale,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        disableAnimations: true,
        textScaler: textScaler,
        padding: padding,
        viewPadding: viewPadding,
        viewInsets: viewInsets,
      ),
      child: child!,
    ),
    home: InteractionPolicyScope(initialPolicy: interactionPolicy, child: home),
  );
  if (container != null) {
    return tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: app),
    );
  }
  return tester.pumpWidget(
    ProviderScope(
      overrides: [
        shortcutConfigNotifierProvider.overrideWith(
          _FakeShortcutConfigNotifier.new,
        ),
      ],
      child: app,
    ),
  );
}

class _ExpandedFixedTagsLayoutNotifier extends LayoutStateNotifier {
  @override
  LayoutState build() => const LayoutState(fixedTagsSidebarExpanded: true);
}

class _EmptyCatalog extends TagCatalogRepository {
  @override
  Future<Map<String, TagCatalogRecord>> recordsByCanonicalTag(
    Iterable<String> canonicalTags,
  ) async => {};
}

class _WorkStorage extends GenerationHistoryStorageService {
  final data = <String, String>{};
  @override
  Future<void> saveDraft(String id, String encoded) async {
    data[id] = encoded;
  }

  @override
  Future<String?> readDraft(String id) async => data[id];
}

class _ReviewAgent extends AgentChatNotifier {
  @override
  AgentChatState build() =>
      const AgentChatState(initialized: true, routeReady: true);
  @override
  Future<void> ensureInitialized() async {}
  AgentChatState get stateForTest => state;
  void reply(String text) {
    state = AgentChatState(
      initialized: true,
      routeReady: true,
      messages: [
        AssistantMessage(
          content: [AssistantTextContent(text)],
          stopReason: StopReason.stop,
        ),
      ],
    );
  }
}

class _CanvasComputer extends LocalGenerationController {
  _CanvasComputer(super.ref);

  @override
  String get selection => 'illustrious';

  final _model = LocalImageModel.fromJson({
    'id': 'illustration',
    'name': 'Illustration',
    'description': '',
    'canvas': {
      'model': 'illustrious',
      'name': 'Illustrious',
      'operation': 'txt2img',
      'bindings': {'prompt': 'text_1', 'negative_prompt': 'text_2'},
    },
    'inputs': [
      {'id': 'text_1', 'name': 'Prompt', 'type': 'text', 'required': true},
      {'id': 'text_2', 'name': 'Negative', 'type': 'text', 'required': false},
    ],
    'outputs': [
      {'id': 'result', 'name': 'Image', 'type': 'image', 'default': true},
    ],
  });

  LocalWorkflowRequest? request;

  @override
  bool get usesComputer => true;

  @override
  bool get connected => true;

  @override
  Future<void> restore() async {}

  @override
  List<LocalImageModel> canvasWorkflows(String operation) =>
      operation == 'txt2img' ? [_model] : [];

  @override
  Future<void> generateCanvas(
    ImageWorkflowState workflow,
    ImageParams params,
  ) async {
    request = prepareCanvas(workflow, params);
  }
}

class _FixedLayoutModeNotifier extends GenerationLayoutModeNotifier {
  _FixedLayoutModeNotifier(this.mode);

  final GenerationLayoutMode mode;

  @override
  GenerationLayoutMode build() => mode;
}

class _SingleCharacterNotifier extends CharacterPromptNotifier {
  @override
  CharacterPromptConfig build() => const CharacterPromptConfig(
    characters: [CharacterPrompt(id: 'ada', name: 'Ada', prompt: 'blue hair')],
  );
}

class _ExtraUsageSubscriptionNotifier extends SubscriptionNotifier {
  @override
  SubscriptionState build() => const SubscriptionState.loaded(
    UserSubscription(
      tier: 3,
      active: true,
      trainingStepsLeft: TrainingStepsInfo(fixedTrainingStepsLeft: 7384),
      usage: OpusUsageInfo(percent: 45, purchasedPercent: 200),
    ),
  );
}

class _FakeShortcutConfigNotifier extends ShortcutConfigNotifier {
  @override
  Future<ShortcutConfig> build() async => ShortcutConfig.createDefault();
}

class _PromptStateTestStorage extends LocalStorageService {
  bool _maximized = false;

  @override
  bool getPromptMaximized() => _maximized;

  @override
  Future<void> setPromptMaximized(bool maximized) async {
    _maximized = maximized;
  }
}

Future<void> _openMobilePromptEditor(WidgetTester tester) async {
  final overview = find.byKey(
    const ValueKey('generation-collapsed-prompt-launcher'),
  );
  final entry = overview.evaluate().isNotEmpty
      ? overview
      : find.descendant(
          of: find.byKey(const ValueKey('generation_prompt_compact_scroll')),
          matching: find.byIcon(Icons.fullscreen),
        );
  await tester.ensureVisible(entry);
  expect(entry.hitTestable(), findsOneWidget);
  await tester.tap(entry);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
  expect(tester.takeException(), isNull);
}
