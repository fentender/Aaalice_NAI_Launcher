import 'dart:async';

import 'package:nai_launcher/features/prompt/autocomplete/autocomplete_providers.dart'
    show autocompleteCacheDatabaseProvider;
import 'package:nai_launcher/features/prompt/autocomplete/autocomplete_cache_database.dart';
import 'package:nai_launcher/features/prompt/autocomplete/zh_dictionary_service.dart';
import 'package:nai_launcher/features/prompt/database/datasources/translation_data_source.dart';
import 'package:nai_launcher/features/creation/agent_chat/services/creation_command.dart';
import 'package:nai_launcher/features/creation/application/canvas_prompt_state.dart';
import 'package:nai_launcher/features/creation/presentation/generation_summary.dart';
import 'package:nai_launcher/features/queue/providers/replication_queue_provider.dart';
import '../../../helpers/queue_execution_harness.dart'
    show memoryQueueStorageOverrides, DisabledNotificationSettingsNotifier;
import '../../../helpers/memory_queue_blob_store.dart';
import 'package:nai_launcher/features/queue/storage/replication_queue_blob_store_provider.dart';
import 'package:nai_launcher/features/settings/providers/notification_settings_provider.dart';
import 'package:nai_launcher/features/artwork/artwork_repository.dart';
import 'package:nai_launcher/features/artwork/creation_store.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:nai_launcher/features/generation/providers/generation/preview_selection_provider.dart';
import 'package:nai_launcher/features/creation/application/image_workflow_controller.dart';
import 'package:nai_launcher/features/settings/shortcuts/default_shortcuts.dart';
import 'package:nai_launcher/features/settings/widgets/shortcuts/shortcut_aware_widget.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:nai_launcher/features/prompt/autocomplete/fast_tag_service_provider.dart';
import 'package:nai_launcher/features/prompt/autocomplete/tag_catalog_repository.dart';
import 'package:nai_launcher/features/prompt/application/studio_library.dart';
import 'package:hive_ce_flutter/hive_ce_flutter.dart';
import 'package:nai_launcher/features/prompt/autocomplete/autocomplete_settings.dart'
    as autocomplete;
import 'package:nai_launcher/features/prompt/autocomplete/tag_translation_lookup.dart';
import 'package:nai_launcher/core/constants/storage_keys.dart';
import 'package:nai_launcher/features/agent/agent/llm_types.dart';
import '../../../helpers/artwork_chat_capture.dart';
import 'package:nai_launcher/features/library/services/generation_history_storage_service.dart';
import 'package:nai_launcher/features/library/storage/generation_history_box_storage.dart';
import 'package:nai_launcher/features/artwork/screens/generation/creation_home.dart';
import 'package:nai_launcher/features/library/data/models/gallery/nai_image_metadata.dart';
import 'package:nai_launcher/features/library/providers/generation/generated_image_metadata_provider.dart';
import 'package:nai_launcher/features/artwork/screens/generation/studio_button.dart';
import 'package:nai_launcher/features/generation/presentation/providers/image_card_selection_provider.dart';
import 'package:nai_launcher/features/generation/screens/generation/widgets/history_panel.dart';
import 'package:nai_launcher/features/generation/screens/generation/widgets/creation_action_row.dart';
import 'package:nai_launcher/features/prompt/domain/studio_draft.dart';
import 'package:nai_launcher/features/agent/agent_chat/providers/agent_chat_notifier.dart';
import 'package:nai_launcher/features/artwork/screens/generation/studio_editor.dart';
import 'package:nai_launcher/features/artwork/screens/generation/artwork_viewport.dart';
import 'package:nai_launcher/infrastructure/platform/platform_capabilities.dart';
import 'package:nai_launcher/features/settings/shortcuts/shortcut_config.dart';
import 'package:nai_launcher/infrastructure/storage/local_storage_service.dart';
import 'package:nai_launcher/infrastructure/gateway/local_image_api.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';
import 'package:nai_launcher/design_system/layouts/interaction_policy.dart';
import 'package:nai_launcher/features/generation/providers/generation_layout_mode_provider.dart';
import 'package:nai_launcher/shared/providers/layout_state_provider.dart';
import 'package:nai_launcher/features/prompt/providers/prompt_maximize_provider.dart';
import 'package:nai_launcher/features/settings/providers/shortcuts_provider.dart';
import 'package:nai_launcher/features/generation/providers/generation/workflow_panel_reveal_provider.dart';
import 'package:nai_launcher/app/composition/workflows/image_workflow_launcher.dart';
import 'package:nai_launcher/features/library/widgets/image_card/selectable_image_card.dart';
import 'package:nai_launcher/features/generation/providers/generation/local_generation_controller.dart';
import 'package:nai_launcher/features/generation/providers/generation/local_workflow_draft.dart';
import 'package:nai_launcher/features/generation/providers/image_generation_provider.dart';
import 'package:nai_launcher/features/generation/screens/generation/desktop_layout.dart';
import 'package:nai_launcher/features/generation/screens/generation/generation_screen.dart';
import 'package:nai_launcher/features/generation/screens/generation/mobile_layout.dart';
import 'package:nai_launcher/features/generation/screens/generation/mobile_generation_workspace.dart';
import 'package:nai_launcher/features/artwork/screens/generation/studio_dock.dart';
import 'package:nai_launcher/features/artwork/screens/generation/condition_editor.dart';
import 'package:nai_launcher/features/artwork/screens/generation/lora_picker.dart';
import 'package:nai_launcher/infrastructure/gateway/local_composition.dart';
import 'package:nai_launcher/features/model_catalog/screens/model_showroom.dart';
import 'package:nai_launcher/features/generation/screens/generation/web_style_layout.dart';
import 'package:nai_launcher/features/prompt/screens/generation/widgets/fixed_tags_sidebar.dart';
import 'package:nai_launcher/features/prompt/widgets/prompt/unified/unified_prompt_input.dart';
import 'package:nai_launcher/features/generation/screens/generation/widgets/image_preview.dart';
import 'package:nai_launcher/features/generation/screens/generation/widgets/resize_handle.dart';

import '../../../helpers/flutter_error_collector.dart';
import '../../../helpers/memory_local_storage.dart';
import '../../../helpers/approve_agent_tool.dart';
import '../../../helpers/image_generation_test_environment.dart'
    show FixtureComputerConnection;

final _testLibrary = studioLibraryProvider.overrideWith(
  (ref, target) async => StudioLibrary(StudioLibrary.template, [
    const StudioGroup('pose', '动作表情', [
      StudioSectionTerms('姿势', ['sitting', 'standing', 'kneeling', 'lying']),
      StudioSectionTerms('手部动作', ['waving']),
      StudioSectionTerms('视线', ['looking at viewer']),
    ]),
    const StudioGroup('clothes', '服装', [
      StudioSectionTerms('上衣', [
        'red jacket',
        'oversized embroidered double-breasted lightweight denim jacket',
      ]),
    ]),
  ]),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory hiveDirectory;

  setUpAll(() async {
    hiveDirectory = await Directory.systemTemp.createTemp('generation-screen-');
    Hive.init(hiveDirectory.path);
    // 内存后端：落盘写一旦从 widget test 的 FakeAsync 时钟发起就不会完成，会锁死 box
    await Hive.openBox<dynamic>(StorageKeys.settingsBox, bytes: Uint8List(0));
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
    PlatformCapabilities.debugOverride = null;
    // 有界等待：box 被锁死时快速失败，不把整个测试分片拖到看门狗超时
    await Hive.close().timeout(const Duration(seconds: 10));
    await hiveDirectory.delete(recursive: true);
  });

  tearDown(() {
    PlatformCapabilities.debugOverride = null;
  });

  Future<void> openConditions(
    WidgetTester tester,
    LocalConditions initial,
    ValueChanged<LocalConditions?> save,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 720);
    addTearDown(tester.view.reset);
    const range = {'min': 0.05, 'max': 1.5, 'default': 0.7};
    final model = LocalImageModel.fromJson({
      'id': 'illustration',
      'name': 'Illustration',
      'description': '',
      'canvas': {
        'model': 'm',
        'name': 'M',
        'operation': 'txt2img',
        'bindings': {},
      },
      'inputs': [
        {
          'id': 'post_upscale',
          'type': 'choice',
          'name': '生成后放大',
          'default': '不放大（原尺寸）',
          'choices': ['不放大（原尺寸）', 'super-resolution'],
        },
      ],
      'outputs': [],
      'composition': {
        'revision': 'v1',
        'family': 'sdxl',
        'references': {
          'max_count': 2,
          'roles': [
            {
              'id': 'style',
              'name': '画风',
              ...range,
              'max_count': 2,
              'agent': true,
            },
            {
              'id': 'shape',
              'name': '轮廓',
              ...range,
              'max_count': 1,
              'agent': true,
            },
          ],
        },
        'loras': {
          'max_count': 2,
          'items': [
            {
              'id': 'detail',
              'name': '细节',
              ...range,
              'clip': true,
              'agent': true,
            },
            {
              'id': 'outline',
              'name': '线稿',
              ...range,
              'clip': false,
              'agent': true,
            },
          ],
        },
      },
    });
    final upscaler = LocalImageModel.fromJson({
      'id': 'super-resolution:upscale',
      'model_id': 'super-resolution',
      'operation': 'upscale',
      'name': '通用超分',
      'description': '',
      'canvas': {
        'model': 'super-resolution',
        'name': '通用超分',
        'operation': 'upscale',
        'bindings': {'image': 'image'},
      },
      'inputs': [
        {'id': 'scale', 'type': 'number', 'name': '放大倍率', 'default': 2},
      ],
      'outputs': [],
      'composition': {
        'revision': 'up-v1',
        'family': '',
        'references': {'max_count': 0, 'roles': []},
        'loras': {'max_count': 0, 'items': []},
      },
    });
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async => save(
                  await editConditions(context, model, [
                    model,
                    upscaler,
                  ], initial),
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
  }

  testWidgets('宽度 320 且放大字号时，LoRA 搜索可清除并重新选择', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 720);
    addTearDown(tester.view.reset);
    final options = [
      for (final (id, name) in [('detail', 'Detail'), ('outline', 'Outline')])
        LocalConditionOption({'id': id, 'name': name}),
    ];
    LocalConditionOption? selected;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(2.5)),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async =>
                  selected = await pickLora(context, options),
              child: const Text('LoRA'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('LoRA'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), ' OUTLINE ');
    await tester.pumpAndSettle();
    expect(find.text('Outline'), findsOneWidget);
    expect(find.text('Detail'), findsNothing);
    await tester.tap(find.byTooltip('Clear'));
    await tester.pumpAndSettle();
    expect(find.text('Detail'), findsOneWidget);
    await tester.tap(find.text('Detail'));
    await tester.pumpAndSettle();
    expect(selected?.id, 'detail');
    expect(tester.takeException(), isNull);
  });

  testWidgets('冻结摘要保留引用和 LoRA 顺序，隐藏媒体和提示词', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 720);
    addTearDown(tester.view.reset);
    final inputs = <String, Object?>{
      'positive_text': 'frozen-prompt',
      'image': {'media': 0},
      'batch_size': 3,
      'steps': 18,
    };
    final data = GenerationSummaryData.fromSnapshot({
      'target': 'current_canvas',
      'computer': 'workstation-a',
      'model_id': 'selected-model',
      'operation': 'txt2img',
      'workflow': 'illustration',
      'operation_revision': 'operation-r2',
      'definition_revision': 'definition-r4',
      'promptField': 'positive_text',
      'inputs': inputs,
      'outputs': ['image'],
      'locked_changes': {'batch_size': 3},
      'conditions': {
        'references': [
          {
            'id': 'a',
            'role': 'shape',
            'strength': 0.6,
            'image': {'media': 1},
          },
          {'id': 'b', 'role': 'style', 'strength': 0.4},
        ],
        'loras': [
          {'id': 'outline-first', 'strength_model': 0.7},
          {'id': 'detail-last', 'strength_model': 0.5, 'strength_clip': 0.25},
        ],
        'upscaler': 'super-resolution',
        'upscale_inputs': {'scale': 2.0},
      },
    });
    inputs['steps'] = 99;
    expect(data.conditions.references.map((r) => r.image), [null, null]);
    expect(data.conditions.loras.map((lora) => lora.id), [
      'outline-first',
      'detail-last',
    ]);
    expect(data.batchSize, 3);
    expect(data.parameters.keys, ['batch_size', 'steps']);
    expect(data.parameters['steps'], '18');
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(2.5)),
          child: child!,
        ),
        home: Scaffold(
          body: SingleChildScrollView(child: GenerationSummary(data: data)),
        ),
      ),
    );
    final l = AppLocalizations.of(
      tester.element(find.byType(GenerationSummary)),
    )!;
    for (final text in [
      'shape',
      'style',
      '0.25',
      'current_canvas',
      'selected-model',
      l.studio_labels.split(',').first,
      '${l.studio_locked} · batch_size',
      'super-resolution',
      'workstation-a',
      'steps · 18',
    ]) {
      expect(find.textContaining(text, findRichText: true), findsOneWidget);
    }
    for (final hidden in [
      'frozen-prompt',
      'operation-r2',
      'definition-r4',
      l.currentVersion,
    ]) {
      expect(find.textContaining(hidden, findRichText: true), findsNothing);
    }
    expect(tester.takeException(), isNull);
  });

  test('历史字符串张数保留在原字段，不影响回执摘要', () {
    final data = GenerationSummaryData.fromReceipt(
      LocalGenerationReceipt.fromJson({
        'workflow': 'legacy',
        'inputs': {'batch_size': '2', 'steps': 20},
        'output_names': {'image': 'Image'},
      }),
    );
    expect(data.batchSize, isNull);
    expect(data.parameters['batch_size'], '2');
    expect(data.outputs, ['image']);
  });

  testWidgets('320dp 重排后编号按显示顺序更新，强度和用途跟随参考图', (tester) async {
    final bytes = img.encodePng(img.Image(width: 16, height: 16));
    final initial = LocalConditions(
      references: [
        LocalReference('a', 'style', 0.7, bytes),
        LocalReference('b', 'shape', 0.6, bytes),
      ],
    );
    LocalConditions? saved;
    await openConditions(tester, initial, (value) => saved = value);
    expect(find.text('图 1'), findsOneWidget);
    expect(find.text('图 2'), findsOneWidget);
    final first = find.byKey(const ValueKey('a'));
    final move = find.descendant(of: first, matching: find.byTooltip('下移'));
    await tester.ensureVisible(move);
    await tester.tap(move);
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: first, matching: find.text('图 2')),
      findsOneWidget,
    );
    await tester.tap(find.text('应用'));
    await tester.pumpAndSettle();
    expect(saved!.references.map((r) => (r.id, r.role, r.strength)), [
      ('b', 'shape', 0.6),
      ('a', 'style', 0.7),
    ]);
  });

  testWidgets('恢复放大默认值时显示倍率和提交值同步恢复', (tester) async {
    const initial = LocalConditions(
      upscaler: 'super-resolution',
      upscaleInputs: {'scale': 1.5},
    );
    LocalConditions? saved;
    await openConditions(tester, initial, (value) => saved = value);
    final field = find.descendant(
      of: find.widgetWithText(TextFormField, '放大倍率'),
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(field).controller.text, '1.5');
    final reset = find.text('恢复放大默认值');
    await tester.ensureVisible(reset);
    await tester.tap(reset);
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(field).controller.text, '2');
    await tester.tap(find.text('应用'));
    await tester.pumpAndSettle();
    expect(saved!.upscaleInputs, isEmpty);
  });

  testWidgets('320dp 组合表单保留缺图草稿，校验并应用 LoRA 顺序和文本强度', (tester) async {
    const initial = LocalConditions(
      references: [LocalReference('stable', 'style', 0.6, null)],
      loras: [LocalLora('detail', 0.6, 0.8), LocalLora('outline', 0.7, null)],
    );
    LocalConditions? saved;
    await openConditions(tester, initial, (value) => saved = value);
    expect(find.textContaining('请重新选择参考图'), findsOneWidget);
    final detail = find.byKey(const ValueKey('detail'));
    final editClip = find
        .descendant(of: detail, matching: find.byType(TextFormField))
        .last;
    await tester.ensureVisible(editClip);
    await tester.enterText(editClip, '-');
    await tester.pumpAndSettle();
    final apply = find.widgetWithText(FilledButton, '应用');
    expect(tester.widget<FilledButton>(apply).onPressed, isNull);
    await tester.enterText(editClip, '0.25');
    final move = find.descendant(of: detail, matching: find.byTooltip('下移'));
    await tester.ensureVisible(move);
    await tester.tap(move);
    await tester.pumpAndSettle();
    await tester.tap(find.text('应用'));
    await tester.pumpAndSettle();
    expect(saved!.references.single.id, 'stable');
    expect(saved!.references.single.role, 'style');
    expect(saved!.loras.map((item) => item.id), ['outline', 'detail']);
    expect(saved!.loras.last.clip, 0.25);
    expect(tester.takeException(), isNull);
  });

  testWidgets('320dp 画布三档沿用比例和数量，画布与作品分别入参，迟到回执保持编辑', (tester) async {
    FlutterSecureStorage.setMockInitialValues({
      'studio.localResources': jsonEncode({
        'restricted.3': ['hidden'],
      }),
    });
    PlatformCapabilities.debugOverride = PlatformCapabilities.forPlatform(
      TargetPlatform.android,
    );
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 720);
    addTearDown(tester.view.reset);
    final lookup = TagTranslationLookup.fromResolver((_) async => {});
    addTearDown(lookup.dispose);
    final history = _WorkStorage();
    final container = ProviderContainer(
      overrides: [
        tagTranslationLookupProvider.overrideWithValue(lookup),
        autocompleteCacheDatabaseProvider.overrideWithValue(
          AutocompleteCacheDatabase(),
        ),
        zhDictionaryServiceProvider.overrideWith(
          () => ZhDictionaryNotifier(
            ZhDictionaryService(translations: TranslationDataSource()),
          ),
        ),
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        generationHistoryStorageServiceProvider.overrideWithValue(history),
        localGenerationProvider.overrideWith(_ModeComputer.new),
        ..._dispatchStorage(),
        imageGenerationNotifierProvider.overrideWith(_PreviewImages.new),
        agentChatNotifierProvider.overrideWith(_ModeAgent.new),
        shortcutConfigNotifierProvider.overrideWith(
          _FakeShortcutConfigNotifier.new,
        ),
        tagCatalogRepositoryProvider.overrideWithValue(_EmptyCatalog()),
      ],
    );
    addTearDown(container.dispose);
    final pc = container.read(localGenerationProvider) as _ModeComputer;
    final agent =
        container.read(agentChatNotifierProvider.notifier) as _ModeAgent;
    final editor = container.read(generationParamsNotifierProvider.notifier);
    editor.updatePrompt('black coat');
    const systemBar = EdgeInsets.only(bottom: 24);
    await _pumpGeneration(
      tester,
      container: container,
      padding: systemBar,
      viewPadding: systemBar,
      locale: const Locale('zh'),
      interactionPolicy: InteractionPolicy.touchFirst,
    );
    await tester.pumpAndSettle();
    Future<void> tap(Finder f) async {
      if (f.hitTestable().evaluate().isEmpty) await tester.ensureVisible(f);
      await tester.pumpAndSettle();
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    LocalWorkflowRequest queued() => pc.canvas.prepareCanvas(
      container.read(imageWorkflowControllerProvider),
      container.read(generationParamsNotifierProvider),
    );
    final preview = tester.getRect(find.byType(ImagePreviewWidget));
    final mode = find.byKey(const ValueKey('creation-mode'));
    final ratio = find.byKey(const ValueKey('creation-ratio'));
    final count = find.byKey(const ValueKey('creation-count'));
    final generate = find.byKey(const ValueKey('studio-generate'));
    final images = find.byKey(const ValueKey('canvas-quick-images'));
    final more = find.byTooltip('更多操作');
    expect(find.text('1024×1024'), findsNothing);
    expect(tester.getTopLeft(ratio).dy, greaterThanOrEqualTo(preview.bottom));
    expect(tester.getCenter(ratio).dy, closeTo(tester.getCenter(images).dy, 1));
    expect(
      tester.getTopLeft(count).dy,
      greaterThan(tester.getBottomLeft(ratio).dy),
    );
    expect(tester.getCenter(count).dy, closeTo(tester.getCenter(mode).dy, 1));
    expect(
      tester.getCenter(count).dy,
      closeTo(tester.getCenter(generate).dy, 1),
    );
    expect(more.hitTestable(), findsOneWidget);
    expect(find.byKey(const ValueKey('creation-precision')), findsNothing);
    expect(find.text('入库'), findsNothing);
    Future<void> choose(Finder button, String value) async {
      await tap(button);
      await tap(
        find
            .descendant(
              of: find.byType(ListTile),
              matching: find.textContaining(value),
            )
            .first,
      );
    }

    await tap(ratio);
    for (final label in ['1:1', '3:4', '9:16', '16:9']) {
      expect(find.textContaining('$label '), findsOneWidget);
    }
    expect(find.textContaining('1024×1024'), findsOneWidget);
    expect(tester.getRect(find.byType(ImagePreviewWidget)), preview);
    await tap(find.textContaining('3:4 '));
    Future<void> setCount(int n) async {
      await tap(count);
      await tap(
        find.descendant(
          of: find.byType(CreationActionRow),
          matching: find.text('$n'),
        ),
      );
    }

    await tap(count);
    final picker = find.descendant(
      of: find.byType(CreationActionRow),
      matching: find.byType(ListView),
    );
    await tester.drag(picker, const Offset(-360, 0));
    await tester.pumpAndSettle();
    await tap(find.descendant(of: picker, matching: find.text('10')));
    expect(
      find.descendant(of: count, matching: find.text('10')),
      findsOneWidget,
    );
    expect(queued().inputs['batch_size'], isNot(10));
    await setCount(2);
    await tester.longPress(count);
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: count, matching: find.byIcon(Icons.lock_outline)),
      findsOneWidget,
    );
    await tester.longPress(count);
    await tester.pumpAndSettle();
    for (final (title, width, height, tier) in const [
      ('快速', 672, 896, 'fast'),
      ('日常', 888, 1184, 'daily'),
      ('精细', 1008, 1344, 'fine'),
    ]) {
      await choose(mode, title);
      await tap(ratio);
      expect(find.textContaining('$width×$height'), findsOneWidget);
      // 已打开的浮层接收再次点击锚点的事件。
      await tester.tapAt(tester.getCenter(ratio));
      await tester.pumpAndSettle();
      expect(find.textContaining('$width×$height'), findsNothing);

      final input = queued().inputs;
      expect(
        [
          input['width'],
          input['height'],
          input['creation_mode'],
          input['batch_size'],
          input['prompt'],
        ],
        [width, height, tier, 2, 'black coat'],
      );
    }
    final queuedBefore = queued();
    final snapshot = pc.prepareQueuedCanvas(
      container.read(imageWorkflowControllerProvider),
      container.read(generationParamsNotifierProvider),
    );
    expect(
      find.descendant(of: count, matching: find.text('2')),
      findsOneWidget,
    );
    expect(find.text('生成'), findsOneWidget);
    await choose(ratio, '9:16 ');
    expect(queued().inputs['height'], 1536);
    await choose(ratio, '3:4 ');
    await tap(ratio);
    await tester.ensureVisible(find.textContaining('4:3 '));
    await tester.pumpAndSettle();
    expect(find.textContaining('4:3 ').hitTestable(), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tap(more);
    await tap(find.text('精调'));
    final widthField = find.byKey(const ValueKey('creation-field-width'));
    final selectedSize = find.byKey(const ValueKey('creation-size-1008x1344'));
    bool isSelectedSize() =>
        tester
            .widget<TextButton>(selectedSize)
            .style!
            .backgroundColor
            ?.resolve({}) !=
        null;
    expect(isSelectedSize(), isTrue);
    expect(find.textContaining('Δ 8'), findsNothing);
    expect(find.byKey(const ValueKey('creation-size-1152x1152')), findsNothing);
    expect(widthField, findsNothing);
    await tap(find.byKey(const ValueKey('creation-size-888x1184')));
    expect(isSelectedSize(), isFalse);
    await tap(selectedSize);
    await tap(find.text('自定义尺寸'));
    await tester.enterText(widthField, '1001');
    await tester.pumpAndSettle();
    expect(isSelectedSize(), isFalse);
    expect(find.textContaining('Δ 8'), findsOneWidget);
    expect(find.text('≈ 1000×1344'), findsOneWidget);
    await tap(find.text('≈ 1000×1344'));
    expect(find.text('1000'), findsOneWidget);
    await tap(find.text('恢复默认'));
    expect(selectedSize, findsNothing);
    expect(find.text('1024×1024'), findsOneWidget);
    await tap(find.text('恢复推荐'));
    expect(find.text('1152×1152'), findsOneWidget);
    await tap(find.text('取消'));
    expect(queued().inputs, queuedBefore.inputs);
    await tester.longPress(count);
    await tester.longPress(ratio);
    await tester.pumpAndSettle();
    expect(pc.canvas.canvasLocks, containsAll(['batch_size', 'ratio']));
    await tap(find.byKey(const ValueKey('generation-assistant-action')));
    for (final key in ['favorite', 'export', 'edit', 'more']) {
      expect(
        find.byKey(ValueKey('creation-image-$key')).hitTestable(),
        findsOneWidget,
      );
    }
    expect(find.byType(ModelSwitcher).hitTestable(), findsOneWidget);
    expect(
      find.byKey(const ValueKey('generation-batch-second')).hitTestable(),
      findsOneWidget,
    );
    final header = find.byKey(const ValueKey('agent-chat-mobile-header'));
    await tap(find.byKey(const ValueKey('generation-history-drawer-action')));
    expect(find.byType(HistoryPanel), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(header.hitTestable(), findsOneWidget);
    await tap(more);
    expect(find.byKey(const ValueKey('generation-auto-save')), findsOneWidget);
    await tap(find.text('精调'));
    expect(
      find.byKey(const ValueKey('generation-parameters-drawer')),
      findsOneWidget,
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(header.hitTestable(), findsOneWidget);
    final viewer = find.byType(InteractiveViewer);
    final imageMore = find.byKey(const ValueKey('creation-image-more'));
    await tap(viewer);
    expect(imageMore.hitTestable(), findsNothing);
    await tap(viewer);
    await tester.drag(viewer, const Offset(-130, 0));
    await tester.pumpAndSettle();
    expect(container.read(generationPreviewSelectionProvider), 'second');
    expect(
      tester
          .widget<CanvasImageActions>(find.byType(CanvasImageActions))
          .image
          .id,
      'second',
    );
    await tap(imageMore);
    expect(find.text('图片详情'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.drag(viewer, const Offset(130, 0));
    await tester.pumpAndSettle();
    expect(container.read(generationPreviewSelectionProvider), 'first');
    final prompt = find.byKey(const ValueKey('agent-chat-input'));
    const pending = '把外套换成白色';
    await tester.enterText(prompt, pending);
    await tester.pumpAndSettle();
    expect(agent.command, isNull);
    FocusManager.instance.primaryFocus?.unfocus();
    await tap(find.byKey(const ValueKey('generation-manual-action')));
    await tap(find.byKey(const ValueKey('studio-generate')));
    expect(pc.request?.inputs, queuedBefore.inputs);
    expect(agent.command, isNull);
    expect(find.text('尚未发送的内容不会用于这次生成。'), findsOneWidget);
    // 等待草稿提示退出，避免它遮住顶部模式切换按钮。
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    await tap(find.byKey(const ValueKey('generation-assistant-action')));
    expect(tester.widget<TextField>(prompt).controller!.text, pending);
    pc.request = null;
    await tap(find.byKey(const ValueKey('agent-chat-send')));
    final command = agent.command!;
    expect(command.instruction, pending);
    final tool = command.tools().first;
    expect((await tool.execute('lock', {'batch_size': 1})).isError, isTrue);
    expect((await tool.execute('mode', {'mode': 'fast'})).isError, isFalse);
    await tester.pumpAndSettle();
    expect(queued().inputs['creation_mode'], 'fast');
    expect(queued().inputs['batch_size'], 2);
    expect(queuedBefore.inputs['creation_mode'], 'fine');
    expect(snapshot['computer']['inputs'], queuedBefore.inputs);
    expect(pc.request, isNull);
    const editCount = {
      'batch_size': 3,
      'explicit_locked': ['batch_size'],
    };
    expect((await tool.execute('forged', editCount)).isError, isTrue);
    expect(queued().inputs['batch_size'], 2);
    final lockedSize = [queued().inputs['width'], queued().inputs['height']];
    expect(
      (await executeApprovedAgentTool(
        tool,
        'count',
        editCount,
        onApproval: (approval) {
          expect(approval.args['locked_changes'], {'batch_size': 3});
          expect((approval.args['inputs'] as Map)['batch_size'], 3);
          expect(approval.args['definition_revision'], isNotEmpty);
        },
      )).isError,
      isFalse,
    );
    await tester.pumpAndSettle();
    expect(pc.canvas.canvasLocks, containsAll(['batch_size', 'ratio']));
    expect(queued().inputs['batch_size'], 3);
    expect(
      (await tool.execute('other-lock', {
        'ratio': '9:16',
        'explicit_locked': ['batch_size'],
      })).isError,
      isTrue,
    );
    expect([queued().inputs['width'], queued().inputs['height']], lockedSize);
    await tap(find.byKey(const ValueKey('generation-manual-action')));
    await tester.longPress(count);
    await tester.longPress(ratio);
    await tester.pumpAndSettle();
    await setCount(4);
    await setCount(1);
    await choose(mode, '日常');
    expect(command.available, isFalse);
    final selected = queued();
    final record = StudioDraft(['black coat', '']);
    final image = GeneratedImage(
      id: 'parent',
      bytes: img.encodePng(img.Image(width: 72, height: 96)),
      width: 72,
      height: 96,
      computerReceipt: LocalGenerationReceipt.fromJson({
        'workflow': pc.model.id,
        'canvas': pc.model.canvas!.toJson(),
        'inputs': selected.inputs,
        'output_names': {'result': 'image'},
        'seed': 55,
      }),
    );
    final work = StudioWork(image, null, record, record);
    await _pumpGeneration(
      tester,
      container: container,
      locale: const Locale('zh'),
      padding: systemBar,
      viewPadding: systemBar,
      home: StudioEditor(work: work, openChat: () {}),
    );
    await tester.pumpAndSettle();
    await choose(mode, '精细');

    await tap(find.text('生成'));
    final confirmation = find.byType(AlertDialog);
    final confirmGeneration = find.descendant(
      of: confirmation,
      matching: find.widgetWithText(FilledButton, '生成'),
    );
    final summary = find.descendant(
      of: confirmation,
      matching: find.byType(GenerationSummary),
    );
    expect(summary, findsOneWidget);
    expect(
      find.descendant(
        of: summary,
        matching: find.textContaining('Illustrious', findRichText: true),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: summary,
        matching: find.text('文生图', findRichText: true),
      ),
      findsOneWidget,
    );
    await tap(confirmGeneration);
    expect(find.byType(StudioEditor), findsOneWidget);
    expect(pc.versions, 1);
    expect(pc.request!.version?.model, pc.model.canvas!.model);
    expect(pc.request!.version?.operation, pc.model.canvas!.operation);
    expect(pc.request!.inputs['creation_mode'], 'fine');
    final emptySubmission = pc.origin!;
    await tap(find.byKey(const ValueKey('creation-precision')));
    await tap(find.text('沿用原图'));
    await tap(find.text('固定种子'));
    final seed = find.byKey(const ValueKey('creation-field-seed'));
    await tester.enterText(seed, '712');
    await tester.pumpAndSettle();
    await tap(find.text('每次随机'));
    expect(seed, findsNothing);
    expect(find.byKey(const ValueKey('creation-field-steps')), findsNothing);
    await tap(find.text('确定'));
    expect(work.version(work.draft, pc).parameters!.adjusted, isFalse);
    await setCount(2);
    await tester.longPress(count);
    await tester.pumpAndSettle();
    final store = history.creations;
    await store.append(
      image.id,
      emptySubmission.project!,
      emptySubmission.revision!,
      [GeneratedImage(id: 'early', bytes: image.bytes, width: 72, height: 96)],
    );
    expect(store.find(image.id)!.current, image.id);
    final before = store.find(image.id)!;
    final manual = before.revision;
    expect(find.byKey(const ValueKey('studio-instruction')), findsNothing);
    expect(find.text('放大'), findsOneWidget);
    await tap(find.byKey(const ValueKey('generation-assistant-action')));
    expect(
      find.byKey(const ValueKey('generation-agent-resize')),
      findsOneWidget,
    );
    expect(header.hitTestable(), findsOneWidget);
    expect(
      find.byKey(const ValueKey('studio-model')).hitTestable(),
      findsOneWidget,
    );
    await tap(more);
    expect(find.text('版本记录'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ArtworkViewport>(
            find.descendant(of: viewer, matching: find.byType(ArtworkViewport)),
          )
          .image
          .id,
      'parent',
    );
    for (final key in ['favorite', 'export', 'edit', 'more']) {
      expect(
        find.byKey(ValueKey('creation-image-$key')).hitTestable(),
        findsOneWidget,
      );
    }
    await tap(imageMore);
    expect(find.text('仅保存到 App'), findsOneWidget);
    expect(find.text('收藏'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('studio-generate')), findsNothing);
    expect(find.text('放大'), findsNothing);
    expect(find.text('重绘'), findsNothing);
    expect(find.text('版本'), findsNothing);
    expect(find.byIcon(Icons.favorite_border), findsOneWidget);
    expect(agent.activeTarget, 'artwork:parent');
    await tester.enterText(prompt, pending);
    await tester.pumpAndSettle();
    await tap(find.byKey(const ValueKey('creation-image-edit')));
    expect(find.byType(StudioEditor), findsOneWidget);
    expect(find.text('放大'), findsOneWidget);
    expect(find.byIcon(Icons.favorite_border), findsOneWidget);
    expect(find.byKey(const ValueKey('creation-image-export')), findsOneWidget);
    expect(agent.command, same(command));
    await tap(find.text('生成'));
    await tap(confirmGeneration);
    expect(pc.versions, 2);
    expect(pc.request!.inputs['prompt'], 'black coat');
    expect(pc.request!.inputs['creation_mode'], 'fine');
    expect(pc.request!.inputs.values, isNot(contains(pending)));
    expect(agent.command, same(command));
    await tap(find.byKey(const ValueKey('generation-assistant-action')));
    expect(tester.widget<TextField>(prompt).controller!.text, pending);
    await agent.activateTarget('generation');
    await tester.pumpAndSettle();
    agent.allowSwitch = false;
    await tap(find.byKey(const ValueKey('agent-chat-send')));
    expect(agent.activeTarget, 'generation');
    expect(agent.command, same(command));
    expect(agent.sentText, isNull);
    expect(tester.widget<TextField>(prompt).controller!.text, pending);
    agent.allowSwitch = true;
    await tester.pump(const Duration(seconds: 3));
    await tap(find.byKey(const ValueKey('agent-chat-send')));
    expect(agent.activeTarget, 'artwork:parent');
    final change = agent.command!;
    expect(agent.sentText, pending);
    expect(change, isNot(same(command)));
    final commands = change.tools();
    final tags = commands.singleWhere(
      (tool) => tool.name == 'edit_creation_tags',
    );
    expect(
      (await tags.execute('hidden', {
        'action': 'add',
        'text': 'hidden',
      })).isError,
      isTrue,
    );
    expect(
      (await commands[1].execute('hidden', {'positive': 'hidden'})).isError,
      isTrue,
    );
    final promptResult = await commands[1].execute('coat', {
      'positive': 'white coat',
    });
    expect(
      promptResult.isError,
      isFalse,
      reason: promptResult.details.toString(),
    );
    await tester.pumpAndSettle();
    expect(
      (await commands.first.execute('cfg', {
        'values': {'cfg': 6.1},
      })).isError,
      isTrue,
    );
    await tester.pumpAndSettle();
    await store.append(image.id, before.token, manual, [
      GeneratedImage(id: 'late1', bytes: image.bytes, width: 72, height: 96),
    ]);
    expect(store.find(image.id)!.current, image.id);
    expect(commands.last.parameters['properties'], contains('plans'));
    expect((await commands.last.execute('submit', {})).isError, isFalse);
    await tester.pumpAndSettle();
    expect((await commands.last.execute('retry', {})).isError, isTrue);
    expect(pc.versions, 3);
    final request = pc.request!.inputs;
    expect(
      [
        request['prompt'],
        request['creation_mode'],
        request['cfg'],
        request['width'],
        request['height'],
        request['batch_size'],
      ],
      ['white coat', 'fine', null, 1008, 1344, 2],
    );
    expect(queued().inputs, selected.inputs);
    final reopened = await container
        .read(artworkRepositoryProvider)
        .load(image);
    expect(reopened.draft.fields.first, 'white coat');
    final config = reopened.version(reopened.draft, pc).parameters!;
    expect(config.mode, 'fine');
    expect(config.locks, contains('batch_size'));
    expect(config.values, isNot(contains('steps')));
    expect(config.values, isNot(contains('cfg')));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('放大'), findsOneWidget);
    await choose(mode, '快速');
    await store.append(image.id, pc.origin!.project!, pc.origin!.revision!, [
      GeneratedImage(id: 'late2', bytes: image.bytes, width: 72, height: 96),
    ]);
    expect(store.find(image.id)!.current, image.id);
    expect(work.version(work.draft, pc).parameters!.mode, 'fast');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('智能体画布双指放大后横拖只平移，不翻页', (tester) async {
    const picture = ValueKey('zoom-picture');
    final steps = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: CanvasImageViewport(
          key: const ValueKey('photo'),
          actions: null,
          onStep: steps.add,
          child: const ColoredBox(key: picture, color: Colors.black),
        ),
      ),
    );
    final image = find.byKey(picture);
    final original = tester.getRect(image);
    final center = original.center;
    final a = await tester.startGesture(
      center - const Offset(40, 0),
      pointer: 1,
    );
    final b = await tester.startGesture(
      center + const Offset(40, 0),
      pointer: 2,
    );
    for (var i = 0; i < 4; i++) {
      await a.moveBy(const Offset(-20, 0));
      await b.moveBy(const Offset(20, 0));
      await tester.pump();
    }
    await a.up();
    await b.up();
    await tester.pumpAndSettle();
    final enlarged = tester.getRect(image);
    expect(enlarged.width, greaterThan(original.width));
    await tester.dragFrom(center, const Offset(-120, 0));
    await tester.pumpAndSettle();
    expect(tester.getRect(image).left, lessThan(enlarged.left));
    expect(steps, isEmpty);
  });

  testWidgets('智能体横滑切换同组作品，保留对话草稿并向新版本发送', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 760);
    addTearDown(tester.view.reset);
    final history = _WorkStorage();
    final container = ProviderContainer(
      overrides: [
        _testLibrary,
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        generationHistoryStorageServiceProvider.overrideWithValue(history),
        localGenerationProvider.overrideWith(_ModeComputer.new),
        agentChatNotifierProvider.overrideWith(_ModeAgent.new),
        shortcutConfigNotifierProvider.overrideWith(
          _FakeShortcutConfigNotifier.new,
        ),
      ],
    );
    addTearDown(container.dispose);
    GeneratedImage make(String id) => GeneratedImage(
      id: id,
      bytes: img.encodePng(img.Image(width: 32, height: 32)),
      width: 32,
      height: 32,
      metadata: NaiImageMetadata(prompt: id),
    );
    final store = history.creations;
    await store.addProjects([make('root')]);
    final root = store.find('root')!;
    await store.append('root', root.token, root.revision, [
      make('left'),
      make('right'),
    ]);
    final work = await container
        .read(artworkRepositoryProvider)
        .load(await store.image('right'));
    await _pumpGeneration(
      tester,
      container: container,
      home: StudioEditor(work: work, openChat: () {}),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('generation-assistant-action')));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('agent-chat-input'));
    await tester.enterText(field, '换成白色');
    await tester.pumpAndSettle();
    await tester.drag(find.byType(InteractiveViewer), const Offset(145, 0));
    await tester.pumpAndSettle();
    expect(store.find('root')!.current, 'left');
    expect(
      tester.widget<ArtworkViewport>(find.byType(ArtworkViewport)).image.id,
      'left',
    );
    expect(tester.widget<TextField>(field).controller!.text, '换成白色');
    await tester.tap(find.byKey(const ValueKey('agent-chat-send')));
    await tester.pumpAndSettle();
    final agent =
        container.read(agentChatNotifierProvider.notifier) as _ModeAgent;
    expect(agent.activeTarget, 'artwork:left');
    expect(agent.sentText, '换成白色');
  });

  testWidgets('创作批选、自动保存失败重试和重开，保留 B 和生成配置', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 720);
    addTearDown(tester.view.reset);
    final history = _WorkStorage();
    final container = ProviderContainer(
      overrides: [
        _testLibrary,
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        generationHistoryStorageServiceProvider.overrideWithValue(history),
        localGenerationProvider.overrideWith(_CanvasComputer.new),
        agentChatNotifierProvider.overrideWith(_ReviewAgent.new),
        shortcutConfigNotifierProvider.overrideWith(
          _FakeShortcutConfigNotifier.new,
        ),
      ],
    );
    addTearDown(container.dispose);
    GeneratedImage make(String id) => GeneratedImage(
      id: id,
      bytes: img.encodePng(img.Image(width: 16, height: 16)),
      width: 16,
      height: 16,
      metadata: NaiImageMetadata(prompt: id),
    );
    await container
        .read(autocomplete.autocompleteSettingsProvider.notifier)
        .dismissZhInstallPrompt();
    final a = make('A'), b = make('B');
    final generation = container.read(imageGenerationNotifierProvider.notifier);
    generation.state = generation.state.copyWith(
      history: [a, b],
      displayImages: [b],
    );
    container.read(generationPreviewSelectionProvider.notifier).select('B');
    final settings = container.read(generationParamsNotifierProvider);
    await _pumpGeneration(
      tester,
      container: container,
      locale: const Locale('zh'),
      home: const Scaffold(body: HistoryPanel()),
    );
    container.read(generationImageCardSelectionProvider.notifier)
      ..enterAndSelect('A')
      ..enterAndSelect('B');
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey('history-batch-action-addToCreation')),
    );
    await tester.pumpAndSettle();
    expect(
      history.creations.entries.map((e) => e.id),
      unorderedEquals(['A', 'B']),
    );
    expect(history.data, isEmpty);
    for (final width in [1600, 1180, 840, 600, 320]) {
      tester.view.physicalSize = Size(width.toDouble(), 720);
      await _pumpGeneration(
        tester,
        container: container,
        locale: const Locale('zh'),
        textScaler: const TextScaler.linear(3),
        home: const CreationHome(),
      );
      await tester.pumpAndSettle();
      expect(find.text('待编辑'), findsNothing);
      expect(find.text('继续创作'), findsOneWidget);
      expect(find.text('新建创作'), findsOneWidget);
      expect(find.textContaining('从素材库'), findsNothing);
      expect(tester.widget<AppBar>(find.byType(AppBar)).actions, hasLength(1));
      expect(tester.takeException(), isNull);
    }
    final newCard = find.ancestor(
      of: find.text('新建创作'),
      matching: find.byType(InkWell),
    );
    await tester.tapAt(
      tester.getRect(newCard).centerRight - const Offset(16, 0),
    );
    await tester.pumpAndSettle();
    expect(find.text('素材库'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('素材库'), findsNothing);
    expect(history.data, isEmpty);
    final target = find.byKey(const ValueKey('creation-A'));
    await tester.scrollUntilVisible(
      target,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(history.data, isEmpty);
    await tester.tap(find.byKey(const ValueKey('studio-prompts')));
    await tester.pumpAndSettle();
    await _openOriginalText(tester, '原文');
    history.box.fail = true;
    final editor = find.descendant(
      of: find.byKey(const ValueKey('studio-work-body')),
      matching: find.byType(EditableText),
    );
    await tester.scrollUntilVisible(
      editor,
      120,
      scrollable: _studioScroll(
        find.byKey(const ValueKey('studio-work-body')),
        Axis.vertical,
      ).first,
    );
    await tester.showKeyboard(editor);
    final editingState = tester.state<EditableTextState>(editor);
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    await tester.pump();
    expect(tester.state<EditableTextState>(editor), same(editingState));
    expect(tester.widget<EditableText>(editor).focusNode.hasFocus, isTrue);
    tester.testTextInput.enterText('snow, cat');
    await tester.pump();
    expect(tester.widget<EditableText>(editor).controller.text, 'snow, cat');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    final retry = find.byKey(const ValueKey('creation-retry'));
    expect(retry, findsOneWidget);
    expect(retry.hitTestable(), findsOneWidget);
    expect(history.data, isEmpty);
    expect(find.text('snow, cat'), findsOneWidget);
    history.box.fail = false;
    await tester.tap(retry);
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(retry, findsNothing);
    await tester.ensureVisible(find.text('负向'));
    await tester.pumpAndSettle();
    expect(find.text('负向').hitTestable(), findsOneWidget);
    await tester.tap(find.text('负向'));
    await tester.pumpAndSettle();
    final back = find.byType(BackButton);
    expect(back.hitTestable(), findsOneWidget);
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(find.text('已自动保存'), findsOneWidget);
    expect(back.hitTestable(), findsOneWidget);
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(history.creations.find('B')!.revision, 0);
    expect(history.data.keys, ['A']);
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: target, matching: find.textContaining('修改提示词')),
      findsNothing,
    );
    await tester.tap(target);
    await tester.pumpAndSettle();
    expect(history.creations.find('A')!.revision, greaterThan(0));
    expect((await history.creations.progress('A'))!.field, 1);
    if (find.byKey(const ValueKey('studio-prompts')).evaluate().isNotEmpty) {
      await tester.tap(find.byKey(const ValueKey('studio-prompts')));
      await tester.pumpAndSettle();
    }
    await _openOriginalText(tester, '原文');
    await tester.ensureVisible(find.text('正向'));
    await tester.pumpAndSettle();
    expect(find.text('正向').hitTestable(), findsOneWidget);
    await tester.tap(find.text('正向'));
    await tester.pumpAndSettle();
    expect(find.text('snow, cat'), findsOneWidget);
    expect(container.read(generationParamsNotifierProvider), settings);
    expect(container.read(generationPreviewSelectionProvider), 'B');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('Studio 分类选词只改通用负面，保留角色，取消不写入，替换保护分组、锁定和原文', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    FlutterSecureStorage.setMockInitialValues({
      'studio.localResources': jsonEncode({
        'restricted.${jsonEncode([StudioLibrary.template.id, 'pose'])}': [
          'lying',
        ],
        'recent.${jsonEncode([StudioLibrary.template.id, 'pose'])}': ['lying'],
      }),
    });
    final history = _WorkStorage();
    final lookup = TagTranslationLookup.fromResolver((_) async => {});
    addTearDown(lookup.dispose);
    final container = ProviderContainer(
      overrides: [
        tagTranslationLookupProvider.overrideWithValue(lookup),
        tagCatalogRepositoryProvider.overrideWithValue(_EmptyCatalog()),
        _testLibrary,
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
      'sitting, standing, 1.2::smile, blush::, she is sitting here',
      'waving',
      'walking',
    ]);
    final draft = record.toggle(
      record.words.singleWhere((w) => w.label == 'standing'),
    );
    final work = StudioWork(
      image,
      null,
      record,
      draft,
      progress: CreationProgress(draft.encoded, field: 3),
    );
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
    await tap(find.byKey(const ValueKey('studio-prompts')));
    await tap(find.text('分类'));
    await tap(find.byKey(const ValueKey('studio-chinese')));
    // 旧作品保存的是角色负向位置，重开只选通用负向，保留两个角色字段。
    expect(find.text('standing'), findsOneWidget);
    expect(find.text('walking'), findsNothing);
    await tap(find.text('sitting'));
    final inline = find.byKey(const ValueKey('studio-inline-input'));
    await tester.enterText(inline, 'kneeling');
    await tap(find.text('取消'));
    expect(find.text('sitting'), findsOneWidget);
    expect(history.data, isEmpty);
    await tap(find.text('动作表情'));
    expect(find.text('角色 1'), findsNothing);
    final add = find.byKey(const ValueKey('studio-add-1'));
    await tap(add);
    expect(tester.testTextInput.isVisible, isFalse);
    expect(find.text('躺姿'), findsNothing);
    await tap(find.text('最近'));
    expect(find.text('lying'), findsNothing);
    await tap(find.byTooltip('显示受限词'));
    await tap(find.text('躺姿'));
    await tap(find.byTooltip('显示受限词'));
    expect(find.text('躺姿'), findsNothing);
    expect(find.text('确定'), findsOneWidget);
    await tap(find.text('分类'));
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
    await tap(find.text('确定'));
    expect(history.data, isEmpty);
    expect(find.text('waving'), findsWidgets);
    await tap(find.byTooltip('替换本组').last);
    await tap(find.text('跪姿'));
    await tap(find.text('确定'));
    expect(history.data, isEmpty);
    await tap(find.text('更新作品草稿'));
    final saved = StudioDraft.decode(history.data[image.id]!);
    expect(saved.fields, [
      'sitting',
      'standing, 1.2::smile, blush::, she is sitting here, kneeling',
      'waving',
      'walking',
    ]);
    expect(saved.locks, draft.locks);
    await tap(find.text('动作表情'));
    await tap(find.byKey(const ValueKey('studio-add-0')));
    await tap(find.text('最近'));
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
        _testLibrary,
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
    await tap(find.byKey(const ValueKey('studio-prompts')));
    await tap(find.text('分类'));
    await tester.ensureVisible(find.text('服装'));
    await tester.pumpAndSettle();
    expect(find.text('红色夹克 1.2'), findsOneWidget);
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
    expect(find.text('Keep both'), findsNWidgets(2));
    await tap(find.text('Ask AI'));
    final chat =
        container.read(agentChatNotifierProvider.notifier) as _ReviewAgent;
    final request = chat.stateForTest.composerText;
    expect(request, contains('"locked":true'));
    expect(request, contains('1.2::snow, boots::'));
    expect(request, isNot(contains('denim jacket')));
    final nonce = RegExp(r'([a-f0-9-]+)\|pair').firstMatch(request)!.group(1);
    final char = draft.words.where((w) => w.field == 2).toList();
    chat.reply(
      '$nonce|edit|0.0|locked replacement\n$nonce|edit|${char.first.id}|rain\n$nonce|edit|${char[1].id}|shoes\n$nonce|pair|${char.first.id}|${char[1].id}|possible',
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('locked replacement'), findsNothing);
    await tap(find.text('Suggestions 2'));
    expect(find.text('Suggestions'), findsOneWidget);
    await tap(find.byKey(ValueKey('edit-${char.first.id}')));
    await tap(find.text('Conflicts 3'));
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

  testWidgets('素材原图打开专用放大和增强页，返回保留来源和画布配置', (tester) async {
    final container = ProviderContainer(
      overrides: [
        generationHistoryStorageServiceProvider.overrideWithValue(
          _WorkStorage(),
        ),
        generatedImageMetadataProvider.overrideWith((ref, image) async => null),
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        localGenerationProvider.overrideWith(_CanvasComputer.new),
      ],
    );
    addTearDown(container.dispose);
    late WidgetRef source;
    await _pumpGeneration(
      tester,
      container: container,
      home: Consumer(
        builder: (context, ref, _) {
          source = ref;
          return const Text('source');
        },
      ),
    );
    final bytes = img.encodePng(img.Image(width: 128, height: 64));
    for (final open in [
      ImageWorkflowLauncher.openUpscale,
      ImageWorkflowLauncher.openEnhance,
    ]) {
      final closed = open(source, bytes);
      await tester.pumpAndSettle();
      expect(find.textContaining('128 × 64'), findsOneWidget);
      expect(find.text('source'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await closed;
      expect(find.text('source'), findsOneWidget);
      expect(container.read(workflowPanelRevealProvider), 0);
    }
  });

  for (final mode in [...GenerationLayoutMode.values, null]) {
    testWidgets('${mode?.name ?? "Android"} 放大预览中的第二张或历史作品，倍率与提交尺寸一致', (
      tester,
    ) async {
      final mobile = mode == null;
      PlatformCapabilities.debugOverride = PlatformCapabilities.forPlatform(
        mobile ? TargetPlatform.android : TargetPlatform.windows,
      );
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = mobile
          ? const Size(360, 760)
          : const Size(1600, 900);
      addTearDown(tester.view.reset);
      final container = ProviderContainer(
        overrides: [
          generationHistoryStorageServiceProvider.overrideWithValue(
            _WorkStorage(),
          ),
          generatedImageMetadataProvider.overrideWith(
            (ref, image) async => null,
          ),
          localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
          localGenerationProvider.overrideWith(_CanvasComputer.new),
          imageGenerationNotifierProvider.overrideWith(_PreviewImages.new),
          shortcutConfigNotifierProvider.overrideWith(
            _FakeShortcutConfigNotifier.new,
          ),
          if (mode != null)
            generationLayoutModeNotifierProvider.overrideWith(
              () => _FixedLayoutModeNotifier(mode),
            ),
        ],
      );
      addTearDown(container.dispose);
      if (mobile) {
        await _pumpMobileWorkspace(
          tester,
          container: container,
          scale: 1,
          inset: 0,
        );
      } else {
        await _pumpGeneration(
          tester,
          container: container,
          interactionPolicy: const InteractionPolicy(
            modality: InteractionModality.pointer,
            touchAvailable: false,
            precisePointerAvailable: true,
          ),
        );
      }
      final images = container.read(imageGenerationNotifierProvider);
      final selected = mobile || mode == GenerationLayoutMode.values.last
          ? images.history.last
          : images.displayImages.last;
      if (mobile) {
        await tester.tap(find.byKey(const ValueKey('generation-batch-second')));
        await tester.pumpAndSettle();
      }
      await tester.tap(
        find
            .byWidgetPredicate(
              (widget) =>
                  widget is SelectableImageCard &&
                  widget.imageIdentity == 'second',
            )
            .hitTestable()
            .first,
      );
      await tester.pumpAndSettle();
      final immersive = find.byKey(const ValueKey('creation-immersive'));
      if (selected == images.history.last) {
        await tester.drag(immersive, const Offset(-1000, 0));
        await tester.pumpAndSettle();
      }
      await tester.tap(immersive);
      await tester.pumpAndSettle();
      expect(container.read(generationPreviewSelectionProvider), selected.id);
      if (mobile) {
        await tester.tap(find.byKey(const ValueKey('creation-image-more')));
        await tester.pumpAndSettle();
        final upscale = find.byIcon(Icons.zoom_out_map_rounded);
        await tester.scrollUntilVisible(
          upscale,
          150,
          scrollable: find
              .descendant(
                of: find.byType(ListView).last,
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        await tester.tap(upscale.hitTestable());
      } else {
        tester
            .widgetList<PageShortcuts>(find.byType(PageShortcuts))
            .firstWhere(
              (widget) =>
                  widget.shortcuts.containsKey(ShortcutIds.upscaleImage),
            )
            .shortcuts[ShortcutIds.upscaleImage]!();
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final params = container.read(generationParamsNotifierProvider);
      expect(params.sourceImage, isNull);
      expect(
        container.read(imageWorkflowControllerProvider).isUpscale,
        isFalse,
      );
      expect(
        find.text('${selected.width} × 64 → ${selected.width * 2} × 128'),
        findsOneWidget,
      );
      await tester.tap(find.text('2×').last);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, '3×'));
      await tester.pumpAndSettle();
      expect(
        find.text('${selected.width} × 64 → ${selected.width * 3} × 192'),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(StudioButton, 'Upscale'));
      await tester.pumpAndSettle();
      final pc = container.read(localGenerationProvider) as _CanvasComputer;
      expect(pc.request!.version?.model, 'anime');
      expect(pc.request!.version?.operation, 'upscale');
      expect(pc.request!.inputs, {'original': selected.bytes, 'scale': 3});
      expect(
        images.history.last,
        same(container.read(imageGenerationNotifierProvider).history.last),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 500));
    });
  }

  testWidgets('未登录仍从画布主按钮提交电脑模型和正负提示词', (tester) async {
    PlatformCapabilities.debugOverride = PlatformCapabilities.forPlatform(
      TargetPlatform.android,
    );
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 760);
    addTearDown(tester.view.reset);
    final container = ProviderContainer(
      overrides: [
        _testLibrary,
        localStorageServiceProvider.overrideWithValue(
          MemoryLocalStorage()..values[StorageKeys.lastPrompt] = 'blue lake',
        ),
        localGenerationProvider.overrideWith(_CanvasComputer.new),
        ..._dispatchStorage(),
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
    await _openMobilePromptEditor(tester);
    await _openOriginalText(tester, 'Original text');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    final edit = container
        .read(canvasPromptProvider.notifier)
        .applyAgentEdit(positive: 'blue lake, white jacket');
    expect(edit.ok, isTrue);
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.text(lookupAppLocalizations(const Locale('en')).studio_protected),
      findsNothing,
    );
    await _openMobilePromptEditor(tester);
    expect(find.text('blue lake, white jacket'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    final computer = container.read(localGenerationProvider) as _CanvasComputer;
    await tester.tap(
      find.byKey(const ValueKey('studio-generate')).hitTestable(),
    );
    await tester.pump();
    expect(computer.request?.version?.model, 'illustrious');
    expect(computer.request?.version?.operation, 'txt2img');
    expect(computer.request?.inputs, {
      'text_1': 'blue lake, white jacket',
      'text_2': 'letters',
    });
    expect(computer.request?.outputs, ['result']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('更新的 LoRA 用名称说明如何处理，阻止旧权重提交，停用后可生成', (tester) async {
    PlatformCapabilities.debugOverride = PlatformCapabilities.forPlatform(
      TargetPlatform.android,
    );
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 820);
    addTearDown(tester.view.reset);
    FlutterSecureStorage.setMockInitialValues({});
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(
          MemoryLocalStorage()..values[StorageKeys.lastPrompt] = 'blue lake',
        ),
        localGenerationProvider.overrideWith(_UpdatedLoraComputer.new),
        ..._dispatchStorage(),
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
    final computer = container.read(localGenerationProvider) as _CanvasComputer;
    await computer.canvas.editConditions(
      const LocalConditions(
        loras: [
          LocalLora('local-private-id', .7, null, resourceVersion: 'old'),
        ],
      ),
    );
    await tester.pumpAndSettle();
    const message = 'Watercolor has changed. Select it again or turn it off.';
    final generate = find
        .byKey(const ValueKey('studio-generate'))
        .hitTestable();
    expect(find.text(message), findsOneWidget);
    await tester.tap(generate);
    await tester.pump(const Duration(milliseconds: 250));
    expect(computer.request, isNull);
    expect(find.text(message), findsNWidgets(2));
    expect(find.textContaining('local-private-id'), findsNothing);
    await tester.pumpAndSettle(const Duration(seconds: 4));

    await tester.tap(find.text('LoRA · 1').hitTestable());
    await tester.pumpAndSettle();
    final row = find.widgetWithText(SwitchListTile, 'Watercolor');
    expect(
      find.descendant(of: row, matching: find.text(message)),
      findsOneWidget,
    );
    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Confirm').last);
    await tester.pumpAndSettle();
    expect(find.text(message), findsNothing);
    await tester.tap(generate);
    await tester.pump();
    expect(computer.request!.conditions.loras, isEmpty);
    expect(computer.canvas.selectedLoras.single.enabled, isFalse);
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
            _testLibrary,
            localStorageServiceProvider.overrideWithValue(storage),
            agentChatNotifierProvider.overrideWith(_ReviewAgent.new),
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
          if (launcher.evaluate().isNotEmpty &&
              tester.getSize(launcher).height <= viewport.height) {
            final entry = tester.getRect(launcher);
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
                expect(controller.agentMode, isFalse);
                expect(container.read(promptMaximizeNotifierProvider), isFalse);
              },
            );
          } else {
            final dock = tester.getRect(find.byType(StudioDock));
            expect(
              find.byKey(const ValueKey('canvas-assistant-input')),
              findsNothing,
            );
            final shortcuts = tester.getRect(launcher);
            expect(
              tester.getTopLeft(preview).dy,
              closeTo(viewport.top, 0.01),
              reason:
                  'preview=${tester.getRect(preview)} viewport=$viewport dock=$dock '
                  'shortcuts=$shortcuts',
            );
            expect(
              tester.getBottomLeft(preview).dy,
              closeTo(dock.top - 8, 0.01),
            );
            expect(dock.bottom, closeTo(viewport.bottom - 12, 0.01));
            await _openMobilePromptEditor(tester);
            expect(container.read(promptMaximizeNotifierProvider), isTrue);
            controller.closePromptEditor();
            await tester.pumpAndSettle();
            await tester.dragFrom(start, const Offset(0, -120));
            await tester.pumpAndSettle();
            expect(controller.agentMode, isTrue);
            controller.closeAgentChat();
            await tester.pumpAndSettle();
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
        '手机全屏提示词仅切换通用方向并保留已有角色 ${size.width.toInt()}×${size.height.toInt()} ${scale}x',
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
              _testLibrary,
              localStorageServiceProvider.overrideWith(
                (ref) => _PromptStateTestStorage(),
              ),
              shortcutConfigNotifierProvider.overrideWith(
                _FakeShortcutConfigNotifier.new,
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
            expect(characters, findsNothing);
            if (size == const Size(800, 360)) {
              final workbench = find.byKey(
                const ValueKey('generation_prompt_mobile_workbench'),
              );
              final editor = find.byKey(
                const ValueKey('generation-studio-panel'),
              );
              expect(
                tester.getSize(editor).height,
                greaterThanOrEqualTo(tester.getSize(workbench).height),
              );
            }
            final labels = AppLocalizations.of(
              tester.element(find.byType(GenerationScreen)),
            )!;
            final negative = find.text(labels.studio_negative);
            await tester.ensureVisible(negative);
            await tester.pumpAndSettle();
            await tester.tap(negative);
            await tester.pumpAndSettle();
            final direction = find
                .ancestor(of: negative, matching: find.byType(Semantics))
                .evaluate()
                .map((e) => e.widget as Semantics);
            expect(direction.any((s) => s.properties.selected == true), isTrue);
            expect(find.text('Ada'), findsNothing);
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

      final prompt = find.descendant(
        of: find.byKey(const ValueKey('generation_prompt_positive_input')),
        matching: find.byType(EditableText),
      );
      await tester.tap(prompt);
      await tester.pump();
      final fieldFocus = tester.widget<EditableText>(prompt).focusNode;
      expect(fieldFocus.hasFocus, isTrue);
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
        _testLibrary,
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

    await tester.tap(
      find.byKey(const ValueKey('generation-collapsed-prompt-launcher')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Original text'));
    await tester.pumpAndSettle();
    final panel = find.byKey(const ValueKey('generation-studio-panel'));
    final mobileEditor = find.descendant(
      of: panel,
      matching: find.byType(EditableText),
    );
    await tester.tap(
      find.descendant(of: panel, matching: find.text('Negative')),
    );
    await tester.pumpAndSettle();
    final negative = tester.widget<EditableText>(mobileEditor);
    await tester.tap(
      find.descendant(of: panel, matching: find.text('Positive')),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<EditableText>(mobileEditor).controller,
      isNot(negative.controller),
    );
    await tester.ensureVisible(mobileEditor);
    await tester.pumpAndSettle();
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
    final desktopInput = tester.widget<UnifiedPromptInput>(
      find.byKey(const ValueKey('generation_prompt_positive_input')),
    );
    expect(identical(desktopInput.controller, before.controller), isTrue);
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
    '320-wide 3x layout keeps the focused prompt above IME and restores actions when it closes',
    (tester) async {
      final flutterErrors = FlutterErrorCollector.install(tester);
      addTearDown(flutterErrors.restoreAndAssertNoErrors);
      PlatformCapabilities.debugOverride = PlatformCapabilities.forPlatform(
        TargetPlatform.android,
      );
      const size = Size(320, 760);
      const safePadding = EdgeInsets.only(top: 24, bottom: 16);
      const keyboardInset = 300.0;
      tester.view.viewInsets = FakeViewPadding(
        bottom: keyboardInset * tester.view.devicePixelRatio,
      );
      addTearDown(tester.view.resetViewInsets);
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final container = ProviderContainer(
        overrides: [
          _testLibrary,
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

      await _openOriginalText(tester, 'Original text');
      final promptInput = find.descendant(
        of: find.byKey(const ValueKey('generation-studio-panel')),
        matching: find.byType(EditableText),
      );
      final studioScroll = _studioScroll(
        find.byKey(const ValueKey('generation-studio-panel')),
        Axis.vertical,
      ).first;
      await tester.scrollUntilVisible(
        promptInput,
        180,
        scrollable: studioScroll,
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
        const ValueKey('generation-studio-panel'),
      );
      final closeAction = find.byKey(
        const ValueKey('generation-prompt-editor-close'),
      );
      final panelRect = tester.getRect(promptSurface);
      expect(panelRect.intersect(usableRect), panelRect);
      expect(closeAction, findsNothing);
      tester.widget<EditableText>(promptInput).focusNode.unfocus();
      tester.view.resetViewInsets();
      await _pumpGeneration(
        tester,
        container: container,
        textScaler: const TextScaler.linear(3),
        padding: safePadding,
        viewPadding: safePadding,
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        closeAction,
        -180,
        scrollable: studioScroll,
      );
      await tester.pumpAndSettle();
      final closeRect = tester.getRect(closeAction);
      final restoredViewport = Offset.zero & size;
      expect(closeRect.intersect(restoredViewport), closeRect);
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
    await tester.pump(const Duration(milliseconds: 500));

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
  EdgeInsets? viewInsets,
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
  _WorkStorage() : this._(_WorkBox());
  _WorkStorage._(this.box) : super(boxStorage: box);
  final _WorkBox box;
  Map<String, String> get data => {
    for (final entry in box.values.entries)
      if (entry.key.startsWith('creation_progress_'))
        entry.key.substring('creation_progress_'.length):
            (entry.value as Map)['prompt'] as String,
  };
}

class _WorkBox extends GenerationHistoryBoxStorage {
  final values = <String, Object?>{};
  bool fail = false;
  @override
  bool get isOpen => true;
  @override
  List<String> keysWithPrefix(String prefix) =>
      values.keys.where((k) => k.startsWith(prefix)).toList();
  @override
  Future<void> putAll(Map<String, Object?> entries) async {
    if (fail) throw const FileSystemException('disk full');
    values.addAll(entries);
  }

  @override
  Future<Object?> read(String key) async => values[key];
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

class _PreviewImages extends ImageGenerationNotifier {
  @override
  ImageGenerationState build() {
    GeneratedImage image(String id, int width) => GeneratedImage(
      id: id,
      bytes: img.encodePng(img.Image(width: width, height: 64)),
      width: width,
      height: 64,
    );
    final current = [image('first', 64), image('second', 96)];
    return ImageGenerationState(
      currentImages: current,
      displayImages: current,
      history: [...current, image('history', 128)],
    );
  }
}

class _ModeAgent extends _ReviewAgent with ArtworkChatCapture {
  @override
  AgentChatState build() => const AgentChatState(
    initialized: true,
    routeReady: true,
    activeSessionId: 'canvas-session',
  );

  String? _target = 'generation';
  bool allowSwitch = true;

  @override
  String? get activeTarget => _target;

  @override
  Future<bool> activateTarget(String? target) async {
    if (!allowSwitch) return false;
    _target = target;
    state = state.copyWith();
    return true;
  }

  @override
  Future<bool> sendCreation(CreationCommand value) async {
    command = value;
    return true;
  }

  @override
  Future<bool> sendCanvasComposerContent(
    CreationCommand value,
    List<UserContent> content, {
    required bool Function() current,
    required Future<void> Function() onAccepted,
  }) async {
    if (!current()) return false;
    command = value;
    await onAccepted();
    return true;
  }
}

List<Override> _dispatchStorage() => [
  ...memoryQueueStorageOverrides(),
  notificationSettingsNotifierProvider.overrideWith(
    DisabledNotificationSettingsNotifier.new,
  ),
  replicationQueueBlobStoreProvider.overrideWithValue(memoryQueueBlobStore()),
];

class _ModeComputer extends _CanvasComputer {
  _ModeComputer(super.ref);
  @override
  Future<void> confirmPublishedWorkflow(
    ComputerWorkflowTarget workflow, {
    bool agent = false,
    LocalConditions conditions = const LocalConditions(),
  }) async => checkWorkflow(workflow);
  final model = _workflowModel();
  @override
  String get target => 'fixture';
  @override
  List<LocalImageModel> get models => [model];
  @override
  Map<String, String> get canvasChoices => {'illustrious': 'Illustrious'};
  int versions = 0;
  LocalImageOrigin? origin;
  @override
  Future<GenerationOutcome> submitPrepared(
    PreparedComputerGeneration prepared, {
    GenerationTask? task,
    bool agent = false,
    bool Function()? stillCurrent,
    String? owner,
    ComputerSettlement? settle,
    ({int count, double interval})? statusRetry,
  }) async {
    if (stillCurrent?.call() != false &&
        prepared.source == GenerationSource.artwork) {
      origin = prepared.origin;
      versions++;
    }
    return super.submitPrepared(
      prepared,
      task: task,
      agent: agent,
      stillCurrent: stillCurrent,
      owner: owner,
      settle: settle,
      statusRetry: statusRetry,
    );
  }
}

LocalImageModel _workflowModel() {
  Map<String, Object> tier(
    List<int> square,
    List<int> portrait,
    List<int> tall,
  ) => {
    'sizes': {
      '1:1': square,
      '3:4': portrait,
      '9:16': tall,
      '16:9': tall.reversed.toList(),
      '4:3': portrait.reversed.toList(),
    },
  };
  return LocalImageModel.fromJson({
    'id': 'illustration',
    'name': 'Illustrious',
    'description': '',
    'canvas': {
      'model': 'illustrious',
      'name': 'Illustrious',
      'operation': 'txt2img',
      'bindings': {'prompt': 'prompt', 'negative_prompt': 'negative_prompt'},
    },
    'creation_modes': {
      'fast': tier([768, 768], [672, 896], [576, 1024]),
      'daily': tier([1024, 1024], [888, 1184], [792, 1408]),
      'fine': tier([1152, 1152], [1008, 1344], [864, 1536]),
    },
    'inputs': [
      for (final id in ['prompt', 'negative_prompt'])
        {
          'id': id,
          'type': 'text',
          'name': id,
          'required': id == 'prompt',
          'agent': true,
        },
      for (final id in ['width', 'height'])
        {
          'id': id,
          'type': 'integer',
          'name': id,
          'min': 256,
          'max': 2048,
          'step': 8,
          'default': 1024,
          'required': false,
          'agent': true,
        },
      {
        'id': 'batch_size',
        'type': 'integer',
        'name': 'count',
        'min': 1,
        'max': 4,
        'default': 1,
        'required': false,
        'agent': true,
      },
      {
        'id': 'seed',
        'name': '种子',
        'type': 'integer',
        'default': -1,
        'min': -1,
        'max': 9223372036854775807,
        'random_seed': true,
        'display': 'advanced',
        'required': false,
        'agent': true,
      },
      {
        'id': 'creation_mode',
        'type': 'choice',
        'name': '创作档位',
        'choices': ['fast', 'daily', 'fine'],
        'default': 'daily',
        'required': false,
        'agent': true,
      },
    ],
    'outputs': [
      {'id': 'result', 'type': 'image', 'name': 'Image', 'default': true},
    ],
    'composition': {
      'revision': 'v1',
      'family': 'sdxl',
      'references': {'max_count': 0, 'roles': []},
      'loras': {'max_count': 0, 'items': []},
    },
  });
}

class _UpdatedLoraComputer extends _CanvasComputer {
  _UpdatedLoraComputer(super.ref);

  late final _updatedModel = LocalImageModel.fromJson({
    ..._model.toJson(),
    'composition': {
      ..._model.composition!.toJson(),
      'loras': {
        'max_count': 1,
        'items': [
          {
            'id': 'local-private-id',
            'name': 'Watercolor',
            'min': 0.05,
            'max': 1.5,
            'default': 0.7,
            'resource_version': 'new',
          },
        ],
      },
    },
  });

  @override
  List<LocalImageModel> get models => [_updatedModel, _upscale];
}

class _CanvasComputer extends LocalGenerationController
    with FixtureComputerConnection {
  _CanvasComputer(super.ref) {
    scheduleMicrotask(() {
      unawaited(canvas.selectCanvas('illustrious'));
    });
  }

  @override
  Future<void> persistCanvasSelection(String selection) async {}

  final _model = LocalImageModel.fromJson({
    'id': 'illustrious:txt2img',
    'model_id': 'illustrious',
    'operation': 'txt2img',
    'name': 'Illustrious',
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
    'composition': {
      'revision': 'v1',
      'family': 'sdxl',
      'references': {'max_count': 0, 'roles': []},
      'loras': {'max_count': 0, 'items': []},
    },
  });

  final _upscale = LocalImageModel.fromJson({
    'id': 'anime:upscale',
    'model_id': 'anime',
    'operation': 'upscale',
    'name': 'Anime',
    'description': '',
    'canvas': {
      'model': 'anime',
      'name': 'Anime',
      'operation': 'upscale',
      'bindings': {'image': 'original'},
    },
    'inputs': [
      {
        'id': 'original',
        'name': 'Image',
        'type': 'image',
        'required': true,
        'agent': true,
      },
      {
        'id': 'scale',
        'type': 'number',
        'name': 'Scale',
        'description': '',
        'required': false,
        'default': 2,
        'min': 2,
        'max': 4,
        'step': 1,
        'agent': true,
      },
    ],
    'outputs': [
      {'id': 'result', 'name': 'Image', 'type': 'image', 'default': true},
    ],
    'composition': {
      'revision': 'up-v1',
      'family': '',
      'references': {'max_count': 0, 'roles': []},
      'loras': {'max_count': 0, 'items': []},
    },
  });

  LocalWorkflowRequest? request;

  @override
  bool get connected => true;

  @override
  Future<void> restore() async {}

  @override
  List<LocalImageModel> get models => [_model, _upscale];

  @override
  String get target => 'fixture';

  @override
  Future<GenerationOutcome> submitPrepared(
    PreparedComputerGeneration prepared, {
    GenerationTask? task,
    bool agent = false,
    bool Function()? stillCurrent,
    String? owner,
    ComputerSettlement? settle,
    ({int count, double interval})? statusRetry,
  }) async {
    if (stillCurrent?.call() == false) {
      return const GenerationCancelledBeforeStart();
    }
    request = prepared.request;
    task?.start();
    const outcome = GenerationRunCompleted();
    if (owner != null) await settle!(owner, outcome);
    return task?.finish(outcome) ?? outcome;
  }
}

class _FixedLayoutModeNotifier extends GenerationLayoutModeNotifier {
  _FixedLayoutModeNotifier(this.mode);

  final GenerationLayoutMode mode;

  @override
  GenerationLayoutMode build() => mode;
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

Finder _studioScroll(Finder scope, Axis axis) => find.descendant(
  of: scope,
  matching: find.byWidgetPredicate(
    (widget) =>
        widget is Scrollable &&
        axisDirectionToAxis(widget.axisDirection) == axis,
  ),
);

Future<void> _openOriginalText(WidgetTester tester, String label) async {
  final modes = find.byKey(const ValueKey('studio-prompt-modes'));
  final raw = find.descendant(of: modes, matching: find.text(label));
  final action = find.ancestor(of: raw, matching: find.byType(InkWell)).first;
  await tester.ensureVisible(modes);
  await tester.pumpAndSettle();
  final horizontal = _studioScroll(modes, Axis.horizontal);
  final position = tester.state<ScrollableState>(horizontal).position;
  while (action.hitTestable().evaluate().isEmpty &&
      position.pixels < position.maxScrollExtent) {
    final viewport = tester.getRect(horizontal);
    final before = position.pixels;
    await tester.dragFrom(
      viewport.centerRight - const Offset(24, 0),
      Offset(-viewport.width * .65, 0),
    );
    await tester.pumpAndSettle();
    expect(position.pixels, greaterThan(before));
  }
  expect(action.hitTestable(), findsOneWidget);
  await tester.tap(action.hitTestable());
  await tester.pumpAndSettle();
  final updatedModes = tester.widget<StudioPromptModes>(modes);
  expect(updatedModes.labels[updatedModes.active], label);
}

Future<void> _openMobilePromptEditor(WidgetTester tester) async {
  final overview = find.byKey(
    const ValueKey('generation-collapsed-prompt-launcher'),
  );
  // 分栏已有内嵌提示词编辑器，使用它的全屏按钮。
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
