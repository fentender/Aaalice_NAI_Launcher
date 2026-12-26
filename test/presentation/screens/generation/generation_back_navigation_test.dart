import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce_flutter/hive_ce_flutter.dart';
import 'package:nai_launcher/core/constants/storage_keys.dart';
import 'package:nai_launcher/infrastructure/platform/platform_capabilities.dart';
import 'package:nai_launcher/features/prompt/application/studio_library.dart';
import 'package:nai_launcher/features/settings/shortcuts/shortcut_config.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';
import 'package:nai_launcher/features/generation/presentation/providers/image_card_selection_provider.dart';
import 'package:nai_launcher/features/generation/providers/generation/local_generation_controller.dart';
import 'package:nai_launcher/shared/providers/layout_state_provider.dart';
import 'package:nai_launcher/features/prompt/providers/prompt_maximize_provider.dart';
import 'package:nai_launcher/features/settings/providers/shortcuts_provider.dart';
import 'package:nai_launcher/features/generation/screens/generation/desktop_layout.dart';
import 'package:nai_launcher/features/generation/screens/generation/generation_screen.dart';
import 'package:nai_launcher/features/generation/screens/generation/mobile_layout.dart';
import 'package:nai_launcher/features/generation/screens/generation/web_style_layout.dart';

import '../../../helpers/image_generation_test_environment.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory hiveDirectory;

  setUpAll(() async {
    hiveDirectory = await Directory.systemTemp.createTemp(
      'generation-back-navigation-',
    );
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
    await Hive.close().timeout(const Duration(seconds: 10));
    await hiveDirectory.delete(recursive: true);
  });

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    PlatformCapabilities.debugOverride = PlatformCapabilities.forPlatform(
      TargetPlatform.android,
    );
  });

  tearDown(() {
    PlatformCapabilities.debugOverride = null;
  });

  testWidgets('手机返回键先退出预览多选，再交还路由', (tester) async {
    final container = await _pumpGeneration(tester, const Size(360, 760));
    expect(find.byType(MobileGenerationLayout), findsOneWidget);

    container.read(generationImageCardSelectionProvider.notifier).enter();
    await tester.pump();

    expect(await _systemBack(tester), isTrue);
    expect(
      container.read(generationImageCardSelectionProvider).isActive,
      isFalse,
    );

    expect(await _systemBack(tester), isFalse);
    await _disposeGeneration(tester);
  });

  testWidgets('手机系统返回先关闭生成设置菜单，再交还路由', (tester) async {
    await _pumpGeneration(tester, const Size(360, 760));
    final settings = find.byTooltip('More actions');
    final autoSave = find.byKey(const ValueKey('generation-auto-save'));

    await tester.tap(settings);
    await tester.pumpAndSettle();
    expect(autoSave, findsOneWidget);

    expect(await _systemBack(tester), isTrue);
    expect(autoSave, findsNothing);
    expect(settings, findsOneWidget);
    expect(await _systemBack(tester), isFalse);
    await _disposeGeneration(tester);
  });

  testWidgets('手机空画布直接打开电脑连接面板，返回后仍可从菜单进入', (tester) async {
    await _pumpGeneration(
      tester,
      const Size(360, 760),
      computer: _ConnectionRefusedComputer.new,
      expectedPhase: LocalPhase.failed,
    );
    final connect = find.text('Connect to PC');
    expect(connect.hitTestable(), findsOneWidget);
    expect(
      find.text('PC offline. Start TheWorld on your PC and try again.'),
      findsNothing,
    );
    expect(find.textContaining('Connection refused'), findsNothing);
    await tester.tap(connect);
    await tester.pumpAndSettle();
    expect(find.text('Connect and load models'), findsOneWidget);
    expect(await _systemBack(tester), isTrue);
    expect(find.text('Connect and load models'), findsNothing);
    await tester.tap(find.byTooltip('More actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Local generation'));
    await tester.pumpAndSettle();
    expect(
      find.text('Check the server address, pairing code and parameters'),
      findsOneWidget,
    );
    expect(find.textContaining('Connection refused'), findsNothing);
    expect(await _systemBack(tester), isTrue);
    await _disposeGeneration(tester);
  });

  testWidgets('320 宽三倍字号下连接电脑和提示词入口均可操作', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _pumpGeneration(tester, const Size(320, 625));
    final connect = find.text('Connect to PC');
    final launcher = find.byKey(
      const ValueKey('generation-collapsed-prompt-launcher'),
    );
    expect(connect.hitTestable(), findsOneWidget);
    expect(
      tester.getBottomLeft(connect).dy,
      lessThan(tester.getTopLeft(launcher).dy),
    );
    expect(launcher.hitTestable(), findsOneWidget);
    expect(find.text('Model gallery').hitTestable(), findsOneWidget);
    await _disposeGeneration(tester);
  });

  testWidgets('手机返回键依次关闭提示词编辑器与多选', (tester) async {
    final container = await _pumpGeneration(tester, const Size(360, 760));
    container.read(generationImageCardSelectionProvider.notifier).enter();
    await container
        .read(promptMaximizeNotifierProvider.notifier)
        .setMaximized(true);
    await tester.pump();

    expect(await _systemBack(tester), isTrue);
    expect(container.read(promptMaximizeNotifierProvider), isFalse);
    expect(
      container.read(generationImageCardSelectionProvider).isActive,
      isTrue,
    );

    expect(await _systemBack(tester), isTrue);
    expect(
      container.read(generationImageCardSelectionProvider).isActive,
      isFalse,
    );
    await _disposeGeneration(tester);
  });

  testWidgets('历史抽屉内多选时返回键先退出多选，再关闭抽屉', (tester) async {
    final container = await _pumpGeneration(tester, const Size(360, 760));
    await tester.tap(
      find.byKey(const ValueKey('generation-history-drawer-action')),
    );
    await tester.pumpAndSettle();
    final drawer = find.byKey(const ValueKey('generation-history-drawer'));
    expect(drawer, findsOneWidget);

    container.read(generationImageCardSelectionProvider.notifier).enter();
    await tester.pump();

    expect(await _systemBack(tester), isTrue);
    expect(
      container.read(generationImageCardSelectionProvider).isActive,
      isFalse,
    );
    expect(drawer, findsOneWidget);

    expect(await _systemBack(tester), isTrue);
    expect(drawer, findsNothing);
    await _disposeGeneration(tester);
  });

  testWidgets('精调遮住预览多选时返回键先取消精调', (tester) async {
    final container = await _pumpGeneration(
      tester,
      const Size(360, 760),
      computer: ReferenceWorkflowComputer.new,
    );
    container.read(generationImageCardSelectionProvider.notifier).enter();
    await tester.pump();
    final more = find.byTooltip('More actions');
    await tester.tap(more);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fine-tune'));
    await tester.pumpAndSettle();
    final drawer = find.byKey(const ValueKey('generation-parameters-drawer'));
    expect(drawer, findsOneWidget);

    expect(await _systemBack(tester), isTrue);
    expect(drawer, findsNothing);
    expect(
      container.read(generationImageCardSelectionProvider).isActive,
      isTrue,
    );

    expect(await _systemBack(tester), isTrue);
    expect(
      container.read(generationImageCardSelectionProvider).isActive,
      isFalse,
    );
    await _disposeGeneration(tester);
  });

  testWidgets('手机固定词浮层盖住编辑器时返回键只关闭浮层', (tester) async {
    final container = await _pumpGeneration(tester, const Size(360, 760));
    container.read(generationImageCardSelectionProvider.notifier).enter();
    await container
        .read(promptMaximizeNotifierProvider.notifier)
        .setMaximized(true);
    await container
        .read(layoutStateNotifierProvider.notifier)
        .setFixedTagsSidebarExpanded(true);
    await tester.pump();
    final overlay = find.byKey(const Key('generation-fixed-tags-overlay'));
    expect(overlay, findsOneWidget);

    expect(await _systemBack(tester), isTrue);
    expect(overlay, findsNothing);
    expect(container.read(promptMaximizeNotifierProvider), isTrue);
    expect(
      container.read(generationImageCardSelectionProvider).isActive,
      isTrue,
    );

    expect(await _systemBack(tester), isTrue);
    expect(container.read(promptMaximizeNotifierProvider), isFalse);
    expect(await _systemBack(tester), isTrue);
    expect(
      container.read(generationImageCardSelectionProvider).isActive,
      isFalse,
    );
    expect(await _systemBack(tester), isFalse);
    await _disposeGeneration(tester);
  });

  testWidgets('平板宽度的生成页返回键同样先退出多选', (tester) async {
    final container = await _pumpGeneration(tester, const Size(1180, 820));
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is DesktopGenerationLayout ||
            widget is WebStyleGenerationLayout,
      ),
      findsOneWidget,
    );

    container.read(generationImageCardSelectionProvider.notifier).enter();
    await tester.pump();

    expect(await _systemBack(tester), isTrue);
    expect(
      container.read(generationImageCardSelectionProvider).isActive,
      isFalse,
    );

    expect(await _systemBack(tester), isFalse);
    await _disposeGeneration(tester);
  });
}

Future<ProviderContainer> _pumpGeneration(
  WidgetTester tester,
  Size size, {
  LocalGenerationController Function(Ref)? computer,
  LocalPhase expectedPhase = LocalPhase.idle,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final container = ProviderContainer(
    overrides: [
      if (computer != null) localGenerationProvider.overrideWith(computer),
      studioLibraryProvider.overrideWith(
        (ref, target) async => StudioLibrary(StudioLibrary.template, const []),
      ),
      shortcutConfigNotifierProvider.overrideWith(
        _FakeShortcutConfigNotifier.new,
      ),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: const Scaffold(body: GenerationScreen()),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final controller = container.read(localGenerationProvider);
  expect(controller.restoringConnection, isFalse);
  expect(controller.phase, expectedPhase);
  return container;
}

// 返回值即路由是否消费了这次返回；false 表示交还给系统。
Future<bool> _systemBack(WidgetTester tester) async {
  final handled = await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
  return handled;
}

Future<void> _disposeGeneration(WidgetTester tester) async {
  expect(tester.takeException(), isNull);
  await tester.pumpWidget(const SizedBox.shrink());
  // Token 计数有 400ms 防抖，先走完计时器再释放 container。
  await tester.pump(const Duration(milliseconds: 400));
}

class _FakeShortcutConfigNotifier extends ShortcutConfigNotifier {
  @override
  Future<ShortcutConfig> build() async => ShortcutConfig.createDefault();
}

class _ConnectionRefusedComputer extends LocalGenerationController {
  _ConnectionRefusedComputer(super.ref);

  @override
  LocalPhase get phase => LocalPhase.failed;

  @override
  String get error => 'The connection errored: Connection refused';
}
