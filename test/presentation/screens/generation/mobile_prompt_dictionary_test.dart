import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce_flutter/hive_ce_flutter.dart';
import 'package:nai_launcher/core/constants/storage_keys.dart';
import 'package:nai_launcher/infrastructure/storage/local_storage_service.dart';
import 'package:nai_launcher/infrastructure/storage/secure_storage_service.dart';
import 'package:nai_launcher/design_system/collection_controls.dart';
import 'package:nai_launcher/features/agent/agent_chat/providers/agent_chat_notifier.dart';
import 'package:nai_launcher/features/agent/agent_chat/widgets/workspace_assistant.dart';
import 'package:nai_launcher/features/artwork/screens/generation/mobile_prompt_dictionary.dart';
import 'package:nai_launcher/features/prompt/screens/dictionary/prompt_dictionary_sources.dart';
import 'package:nai_launcher/features/prompt/domain/studio_draft.dart';
import 'package:nai_launcher/features/prompt/domain/studio_presets.dart';
import 'package:nai_launcher/features/prompt/data/models/prompt/random_preset.dart';
import 'package:nai_launcher/features/prompt/providers/random_preset_provider.dart';
import 'package:nai_launcher/features/prompt/schemes/prompt_scheme_list.dart';
import 'package:nai_launcher/features/prompt/schemes/prompt_scheme_store.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';
import 'package:nai_launcher/design_system/theme/presets/grunge_collage_theme.dart';

import '../../../helpers/memory_local_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await Hive.openBox<dynamic>(StorageKeys.settingsBox, bytes: Uint8List(0));
  });

  tearDownAll(() async {
    await Hive.close();
  });

  Future<void> pumpPage(
    WidgetTester tester, {
    required Size size,
    bool populated = false,
    bool withCover = false,
    double textScale = 1.0,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final sampleCover = withCover ? _onePixelPng() : null;
    final storage = MemoryLocalStorage();
    if (populated) {
      storage.values['promptSchemeShelf'] = jsonEncode({
        'categories': {'cat-1': '古风', 'cat-2': '人像', 'cat-3': '写实光影'},
        'schemes': [
          PromptScheme(
            id: 'scheme-1',
            name: '月泉驿站黄昏',
            draft: StudioDraft(const ['sunset, lantern, warm light', 'blur']),
            categories: const {'cat-1'},
            favorite: true,
          ).toJson(),
          PromptScheme(
            id: 'scheme-2',
            name: '雨夜街拍人像',
            draft: StudioDraft(const ['rain, neon, reflection', 'lowres']),
            categories: const {'cat-2', 'cat-3'},
          ).toJson(),
        ],
      });
      storage.values['studio.presets'] = StudioShelf(
        categories: const [
          PresetCategory('pcat-1', '画风', '57344'),
          PresetCategory('pcat-2', '光线', '57344'),
          PresetCategory('pcat-3', '角色装束', '57344'),
        ],
        presets: {
          'preset-1': StudioPreset(
            'preset-1',
            '电影感胶片',
            const ['film grain, Kodak Portra, soft shadow', ''],
            cover: sampleCover,
            favorite: true,
            categories: const {'pcat-1', 'pcat-2'},
          ),
          'preset-2': const StudioPreset(
            'preset-2',
            '清透逆光',
            ['backlight, rim light, atmospheric', ''],
            categories: {'pcat-2'},
          ),
        },
      ).encode();
    }

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStorageServiceProvider.overrideWithValue(storage),
          secureStorageServiceProvider.overrideWithValue(
            _MemorySecureStorage(),
          ),
          randomPresetNotifierProvider.overrideWith(
            () => _StubRandomPresetNotifier(
              populated ? _sampleLibraries() : const [],
            ),
          ),
          dictionaryModelProvider.overrideWithValue(null),
          agentChatNotifierProvider.overrideWith(_StubAgentChatNotifier.new),
        ],
        child: MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: GrungeCollageTheme.dark,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: const MobilePromptDictionary(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> switchTab(WidgetTester tester, String label) async {
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('dictionary-tabs')),
        matching: find.text(label),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('390 宽下四个 tab 顶栏稳定、搜索行与主按钮对齐且空态常驻分界线', (tester) async {
    await pumpPage(tester, size: const Size(390, 844));

    final appBar = find.byType(AppBar);
    final segments = find.byKey(const ValueKey('dictionary-tabs'));
    final initialSegmentsTop = tester.getRect(segments).top;

    // 方案 tab（空态）
    expect(
      find.descendant(of: appBar, matching: find.byType(GeneralAssistant)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: appBar, matching: find.byIcon(Icons.add)),
      findsNothing,
    );
    final schemeSearchRect = tester.getRect(find.byType(CollectionSearchField));
    final schemeNewRect = tester.getRect(
      find.byKey(const ValueKey('scheme-new-button')),
    );
    final schemeToggleRect = tester.getRect(find.byTooltip('列表'));
    final schemeDividerRect = tester.getRect(find.byType(DictionaryDivider));
    final schemeDividerWidget = tester.widget<Divider>(
      find.descendant(
        of: find.byType(DictionaryDivider),
        matching: find.byType(Divider),
      ),
    );
    expect(schemeSearchRect.left, 14.0);
    expect(schemeNewRect.right, 376.0);
    expect(schemeSearchRect.height, closeTo(40.0, 0.5));
    expect(schemeNewRect.height, closeTo(40.0, 0.5));
    expect(schemeToggleRect.height, closeTo(40.0, 0.5));
    expect(schemeDividerWidget.indent, 14.0);
    expect(schemeDividerWidget.endIndent, 14.0);
    expect(schemeDividerWidget.thickness, 0.7);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('scheme-new-button')),
        matching: find.text('新建'),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('scheme-manage-categories')),
      findsOneWidget,
    );
    expect(
      tester
          .getRect(find.byKey(const ValueKey('scheme-manage-categories')))
          .right,
      376.0,
    );

    // 预设 tab（空态）
    await switchTab(tester, '预设');
    expect(tester.getRect(segments).top, initialSegmentsTop);
    expect(
      find.descendant(of: appBar, matching: find.byIcon(Icons.add)),
      findsNothing,
    );
    final presetSearchRect = tester.getRect(find.byType(CollectionSearchField));
    final presetToggleRect = tester.getRect(
      find.byKey(const ValueKey('preset-view-toggle')),
    );
    final presetNewRect = tester.getRect(
      find.byKey(const ValueKey('dictionary-new-preset')),
    );
    final presetDividerRect = tester.getRect(find.byType(DictionaryDivider));
    expect(presetSearchRect.top, schemeSearchRect.top);
    expect(presetSearchRect.left, 14.0);
    expect(presetSearchRect.width, schemeSearchRect.width);
    expect(presetToggleRect, schemeToggleRect);
    expect(presetNewRect.right, 376.0);
    expect(presetNewRect.height, closeTo(40.0, 0.5));
    expect(presetDividerRect.top, schemeDividerRect.top);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('dictionary-new-preset')),
        matching: find.text('新建'),
      ),
      findsOneWidget,
    );
    expect(
      tester
          .getRect(find.byKey(const ValueKey('preset-manage-categories')))
          .right,
      376.0,
    );

    // 词库 tab
    await switchTab(tester, '词库');
    expect(tester.getRect(segments).top, initialSegmentsTop);
    expect(
      find.descendant(
        of: appBar,
        matching: find.byKey(const ValueKey('dictionary-add-library')),
      ),
      findsNothing,
    );
    final libSearchRect = tester.getRect(find.byType(CollectionSearchField));
    final libAddRect = tester.getRect(
      find.byKey(const ValueKey('dictionary-add-library')),
    );
    expect(libSearchRect.top, schemeSearchRect.top);
    expect(libSearchRect.left, 14.0);
    expect(libAddRect.right, 376.0);
    expect(libAddRect.height, closeTo(40.0, 0.5));
    expect(find.byType(DictionaryDivider), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('dictionary-add-library')),
        matching: find.text('添加'),
      ),
      findsOneWidget,
    );

    // 收藏 tab（空态）
    await switchTab(tester, '收藏');
    expect(tester.getRect(segments).top, initialSegmentsTop);
    final favSearchRect = tester.getRect(find.byType(CollectionSearchField));
    expect(favSearchRect.top, schemeSearchRect.top);
    expect(favSearchRect.left, 14.0);
    expect(favSearchRect.right, 376.0);
    expect(find.byType(DictionaryDivider), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('320 宽三倍字号可滚出完整的默认词库并打开行菜单', (tester) async {
    await pumpPage(tester, size: const Size(320, 555), textScale: 3);
    await switchTab(tester, '词库');

    final title = find.text('默认词库');
    final row = find.ancestor(of: title, matching: find.byType(ListTile));
    final menu = find.descendant(
      of: row,
      matching: find.byTooltip('更多操作'),
    );
    await tester.drag(
      find.byKey(const PageStorageKey('dictionary-library-list')),
      const Offset(0, -120),
    );
    await tester.pumpAndSettle();

    expect(title.hitTestable(), findsOneWidget);
    expect(menu.hitTestable(), findsOneWidget);
    final scrollViewport = tester.getRect(find.byType(NestedScrollView));
    final titleRect = tester.getRect(title);
    expect(titleRect.top, greaterThanOrEqualTo(scrollViewport.top));
    expect(titleRect.bottom, lessThanOrEqualTo(scrollViewport.bottom));
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(find.text('导出词库'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('导出词库'), findsNothing);
    expect(title.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('320 窄屏下四个 tab 自动收窄主按钮且无溢出，词库菜单右对齐不越界', (tester) async {
    await pumpPage(tester, size: const Size(320, 720), populated: true);

    // 方案 tab
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('scheme-new-button')),
        matching: find.text('新建'),
      ),
      findsNothing,
    );
    expect(
      tester.getRect(find.byType(CollectionSearchField)).width,
      greaterThanOrEqualTo(180),
    );
    expect(tester.takeException(), isNull);

    // 预设 tab
    await switchTab(tester, '预设');
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('dictionary-new-preset')),
        matching: find.text('新建'),
      ),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('preset-view-toggle')), findsOneWidget);
    expect(
      tester.getRect(find.byType(CollectionSearchField)).width,
      greaterThanOrEqualTo(180),
    );
    expect(tester.takeException(), isNull);

    // 词库 tab + 菜单对齐
    await switchTab(tester, '词库');
    final addFinder = find.byKey(const ValueKey('dictionary-add-library'));
    expect(
      find.descendant(of: addFinder, matching: find.text('添加')),
      findsNothing,
    );
    final addRect = tester.getRect(addFinder);
    await tester.tap(addFinder);
    await tester.pumpAndSettle();

    final newLibItem = find.text('新建词库');
    final importLibItem = find.text('导入词库');
    expect(newLibItem, findsOneWidget);
    expect(importLibItem, findsOneWidget);
    final menuBox = tester.getRect(
      find.ancestor(of: newLibItem, matching: find.byType(Material)).first,
    );
    expect(menuBox.top, greaterThanOrEqualTo(addRect.bottom));
    expect(menuBox.left, greaterThanOrEqualTo(0));
    expect(menuBox.right, lessThanOrEqualTo(320));
    expect(menuBox.right, closeTo(addRect.right, 1.5));

    // 关闭菜单后切到收藏 tab
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    await switchTab(tester, '收藏');
    expect(tester.getRect(find.byType(CollectionSearchField)).right, 306.0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('390 宽下词库下拉菜单在按钮下方右对齐且不越界', (tester) async {
    await pumpPage(tester, size: const Size(390, 844), populated: true);
    await switchTab(tester, '词库');

    final addFinder = find.byKey(const ValueKey('dictionary-add-library'));
    final addRect = tester.getRect(addFinder);
    await tester.tap(addFinder);
    await tester.pumpAndSettle();

    final newLibItem = find.text('新建词库');
    expect(newLibItem, findsOneWidget);
    expect(find.text('导入词库'), findsOneWidget);
    final menuBox = tester.getRect(
      find.ancestor(of: newLibItem, matching: find.byType(Material)).first,
    );
    expect(menuBox.top, greaterThanOrEqualTo(addRect.bottom));
    expect(menuBox.left, greaterThanOrEqualTo(0));
    expect(menuBox.right, lessThanOrEqualTo(390));
    expect(menuBox.right, closeTo(addRect.right, 1.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('方案与预设分类芯片点击切换筛选且有数据时分界线保持常驻', (tester) async {
    await pumpPage(tester, size: const Size(390, 844), populated: true);

    expect(find.text('月泉驿站黄昏'), findsOneWidget);
    expect(find.text('雨夜街拍人像'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilterChip, '古风'));
    await tester.pumpAndSettle();
    expect(find.text('月泉驿站黄昏'), findsOneWidget);
    expect(find.text('雨夜街拍人像'), findsNothing);
    expect(find.byType(DictionaryDivider), findsOneWidget);

    await switchTab(tester, '预设');
    expect(find.text('电影感胶片'), findsOneWidget);
    expect(find.text('清透逆光'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilterChip, '画风'));
    await tester.pumpAndSettle();
    expect(find.text('电影感胶片'), findsOneWidget);
    expect(find.text('清透逆光'), findsNothing);
    expect(find.byType(DictionaryDivider), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('预设默认 2 列封面优先大卡片、不显示提示词正文、支持搜索提示词与紧凑列表切换', (tester) async {
    await pumpPage(
      tester,
      size: const Size(390, 844),
      populated: true,
      withCover: true,
    );
    await switchTab(tester, '预设');

    // 默认网格态，2 列并排且卡片尺寸一致
    expect(
      find.byKey(const PageStorageKey('dictionary-preset-grid')),
      findsOneWidget,
    );
    final preset1Rect = tester.getRect(find.text('电影感胶片'));
    final preset2Rect = tester.getRect(find.text('清透逆光'));
    expect(preset1Rect.top, closeTo(preset2Rect.top, 0.5));
    expect(preset2Rect.left, greaterThan(preset1Rect.right));

    // 有封面时拉满卡片视觉区（远大于旧 60x60 缩略图）
    final coverImage = find.byType(Image);
    expect(coverImage, findsOneWidget);
    final imageWidget = tester.widget<Image>(coverImage);
    expect(imageWidget.fit, BoxFit.cover);
    final coverRect = tester.getRect(coverImage);
    expect(coverRect.width, closeTo(175.0, 1.0));
    expect(coverRect.height, greaterThan(150.0));

    // 卡片外部不显示提示词正文，无封面卡片正常展示名称与分类角标
    expect(find.textContaining('film grain'), findsNothing);
    expect(find.textContaining('backlight'), findsNothing);
    expect(find.text('画风 +1'), findsOneWidget);

    // 搜索仍可按提示词内容命中
    await tester.enterText(find.byType(CollectionSearchField), 'film grain');
    await tester.pumpAndSettle();
    expect(find.text('电影感胶片'), findsOneWidget);
    expect(find.text('清透逆光'), findsNothing);
    await tester.enterText(find.byType(CollectionSearchField), '');
    await tester.pumpAndSettle();

    // 切换到紧凑列表态：去掉提示词正文，保留分类与缩略图
    await tester.tap(find.byKey(const ValueKey('preset-view-toggle')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const PageStorageKey('dictionary-preset-list')),
      findsOneWidget,
    );
    expect(find.byTooltip('网格'), findsOneWidget);
    expect(find.textContaining('film grain'), findsNothing);
    expect(find.textContaining('backlight'), findsNothing);
    expect(find.text('画风 · 光线'), findsOneWidget);
    expect(tester.getRect(find.byType(Image)).width, closeTo(54.0, 0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('收藏页中预设与方案均复用 2 列大卡片且不显示提示词正文', (tester) async {
    await pumpPage(
      tester,
      size: const Size(390, 844),
      populated: true,
      withCover: true,
    );
    await switchTab(tester, '收藏');

    expect(find.text('电影感胶片'), findsOneWidget);
    expect(find.text('月泉驿站黄昏'), findsOneWidget);
    expect(find.byType(PromptSchemeCard), findsOneWidget);
    expect(find.byType(PromptSchemeRow), findsNothing);
    expect(find.textContaining('film grain'), findsNothing);

    final coverRect = tester.getRect(find.byType(Image));
    expect(coverRect.width, closeTo(175.0, 1.0));
    expect(coverRect.height, greaterThan(150.0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('320 极窄屏与 1.3 倍字号下预设和收藏大卡片无溢出', (tester) async {
    await pumpPage(
      tester,
      size: const Size(320, 720),
      populated: true,
      withCover: true,
      textScale: 1.3,
    );

    await switchTab(tester, '预设');
    expect(find.byKey(const ValueKey('preset-view-toggle')), findsOneWidget);
    expect(find.text('电影感胶片'), findsOneWidget);
    expect(find.text('清透逆光'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('preset-view-toggle')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await switchTab(tester, '收藏');
    expect(find.byType(PromptSchemeCard), findsOneWidget);
    expect(find.text('电影感胶片'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

Uint8List _onePixelPng() => base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+X2ZkAAAAASUVORK5CYII=',
);

List<RandomPreset> _sampleLibraries() => [
  RandomPreset.create(name: '场景光影词库').copyWith(description: '室内外光线、时段与天气组合'),
  RandomPreset.create(name: '服饰材质词库').copyWith(description: '织物纹理、剪裁细节与配饰'),
];

class _StubRandomPresetNotifier extends RandomPresetNotifier {
  _StubRandomPresetNotifier(this._libraries);
  final List<RandomPreset> _libraries;

  @override
  RandomPresetState build() => RandomPresetState(presets: _libraries);
}

class _StubAgentChatNotifier extends AgentChatNotifier {
  @override
  AgentChatState build() => const AgentChatState();
}

class _MemorySecureStorage extends SecureStorageService {
  final Map<String, String> _values = {};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async => _values[key] = value;
}
