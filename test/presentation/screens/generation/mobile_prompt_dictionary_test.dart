import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce_flutter/hive_ce_flutter.dart';
import 'package:nai_launcher/core/constants/storage_keys.dart';
import 'package:nai_launcher/core/storage/local_storage_service.dart';
import 'package:nai_launcher/core/storage/secure_storage_service.dart';
import 'package:nai_launcher/features/agent/agent_chat/providers/agent_chat_notifier.dart';
import 'package:nai_launcher/features/agent/agent_chat/widgets/workspace_assistant.dart';
import 'package:nai_launcher/features/artwork/screens/generation/mobile_prompt_dictionary.dart';
import 'package:nai_launcher/features/artwork/screens/generation/prompt_dictionary_sources.dart';
import 'package:nai_launcher/features/artwork/studio_draft.dart';
import 'package:nai_launcher/features/artwork/studio_presets.dart';
import 'package:nai_launcher/features/prompt/data/models/prompt/random_preset.dart';
import 'package:nai_launcher/features/prompt/providers/random_preset_provider.dart';
import 'package:nai_launcher/features/prompt/schemes/prompt_scheme_store.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';
import 'package:nai_launcher/shared/themes/presets/grunge_collage_theme.dart';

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
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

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
      storage.values['studio.presets'] = const StudioShelf(
        categories: [
          PresetCategory('pcat-1', '画风', '57344'),
          PresetCategory('pcat-2', '光线', '57344'),
          PresetCategory('pcat-3', '角色装束', '57344'),
        ],
        presets: {
          'preset-1': StudioPreset(
            'preset-1',
            '电影感胶片',
            ['film grain, Kodak Portra, soft shadow', ''],
            favorite: true,
            categories: {'pcat-1', 'pcat-2'},
          ),
          'preset-2': StudioPreset(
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
          secureStorageServiceProvider.overrideWithValue(_MemorySecureStorage()),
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
    final schemeSearchRect = tester.getRect(find.byType(DictionarySearch));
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
    expect(find.byKey(const ValueKey('scheme-manage-categories')), findsOneWidget);
    expect(tester.getRect(find.byKey(const ValueKey('scheme-manage-categories'))).right, 376.0);

    // 预设 tab（空态）
    await switchTab(tester, '预设');
    expect(tester.getRect(segments).top, initialSegmentsTop);
    expect(
      find.descendant(of: appBar, matching: find.byIcon(Icons.add)),
      findsNothing,
    );
    final presetSearchRect = tester.getRect(find.byType(DictionarySearch));
    final presetNewRect = tester.getRect(
      find.byKey(const ValueKey('dictionary-new-preset')),
    );
    final presetDividerRect = tester.getRect(find.byType(DictionaryDivider));
    expect(presetSearchRect.top, schemeSearchRect.top);
    expect(presetSearchRect.left, 14.0);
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
      tester.getRect(find.byKey(const ValueKey('preset-manage-categories'))).right,
      376.0,
    );

    // 词库 tab
    await switchTab(tester, '词库');
    expect(tester.getRect(segments).top, initialSegmentsTop);
    expect(
      find.descendant(of: appBar, matching: find.byKey(const ValueKey('dictionary-add-library'))),
      findsNothing,
    );
    final libSearchRect = tester.getRect(find.byType(DictionarySearch));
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
    final favSearchRect = tester.getRect(find.byType(DictionarySearch));
    expect(favSearchRect.top, schemeSearchRect.top);
    expect(favSearchRect.left, 14.0);
    expect(favSearchRect.right, 376.0);
    expect(find.byType(DictionaryDivider), findsOneWidget);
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
    expect(tester.getRect(find.byType(DictionarySearch)).width, greaterThanOrEqualTo(180));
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
    expect(tester.getRect(find.byType(DictionarySearch)).width, greaterThanOrEqualTo(220));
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
    expect(tester.getRect(find.byType(DictionarySearch)).right, 306.0);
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
}

List<RandomPreset> _sampleLibraries() => [
  RandomPreset.create(name: '场景光影词库').copyWith(
    description: '室内外光线、时段与天气组合',
  ),
  RandomPreset.create(name: '服饰材质词库').copyWith(
    description: '织物纹理、剪裁细节与配饰',
  ),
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
