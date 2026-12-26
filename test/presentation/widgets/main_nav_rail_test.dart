import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nai_launcher/core/constants/app_version.dart';
import 'package:nai_launcher/infrastructure/storage/local_storage_service.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';
import 'package:nai_launcher/features/queue/providers/queue_execution_provider.dart';
import 'package:nai_launcher/features/queue/providers/replication_queue_provider.dart';
import 'package:nai_launcher/features/settings/providers/theme_provider.dart';
import 'package:nai_launcher/app/routing/app_branch.dart';
import 'package:nai_launcher/app/shell/navigation/main_nav_rail.dart';
import 'package:package_info_plus/package_info_plus.dart';

class _MockNavigationShell extends Mock implements StatefulNavigationShell {
  @override
  String toString({DiagnosticLevel minLevel = DiagnosticLevel.info}) =>
      '_MockNavigationShell';
}

class _FakeQueueExecutionNotifier extends QueueExecutionNotifier {
  @override
  QueueExecutionState build() => const QueueExecutionState();
}

class _FakeReplicationQueueNotifier extends ReplicationQueueNotifier {
  @override
  ReplicationQueueState build() => const ReplicationQueueState();
}

class _FakeMainNavStorage extends LocalStorageService {
  bool isExpanded = false;
  int themeIndex = 0;
  String? themeMode;
  int? lightThemeIndex;
  int? darkThemeIndex;

  @override
  bool getMainNavRailExpanded() => isExpanded;

  @override
  Future<void> setMainNavRailExpanded(bool expanded) async {
    isExpanded = expanded;
  }

  @override
  int getThemeIndex() => themeIndex;

  @override
  Future<void> setThemeIndex(int index) async {
    themeIndex = index;
  }

  @override
  String? getThemeMode() => themeMode;

  @override
  Future<void> setThemeMode(String mode) async {
    themeMode = mode;
  }

  @override
  int? getLightThemeIndex() => lightThemeIndex;

  @override
  Future<void> setLightThemeIndex(int index) async {
    lightThemeIndex = index;
  }

  @override
  int? getDarkThemeIndex() => darkThemeIndex;

  @override
  Future<void> setDarkThemeIndex(int index) async {
    darkThemeIndex = index;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    PackageInfo.setMockInitialValues(
      appName: 'NAI Launcher',
      packageName: 'nai_launcher',
      version: '1.0.0',
      buildNumber: '1',
      buildSignature: '',
    );
    await AppVersion.initialize();
  });

  testWidgets('600px 高度下主导航可滚动且不溢出', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final navigationShell = _MockNavigationShell();
    final storage = _FakeMainNavStorage();
    when(() => navigationShell.currentIndex).thenReturn(0);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStorageServiceProvider.overrideWith((ref) => storage),
          queueExecutionNotifierProvider.overrideWith(
            _FakeQueueExecutionNotifier.new,
          ),
          replicationQueueNotifierProvider.overrideWith(
            _FakeReplicationQueueNotifier.new,
          ),
        ],
        child: MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: MainNavRail(navigationShell: navigationShell)),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('main-nav-primary-scroll')), findsOneWidget);
    expect(find.byIcon(Icons.settings), findsOneWidget);
    expect(find.byIcon(Icons.keyboard_double_arrow_right), findsOneWidget);
    expect(find.byKey(const Key('nav-branch-5')), findsNothing);
    expect(find.byKey(const Key('nav-branch-4')), findsNothing);
    expect(
      tester.getCenter(find.byKey(const Key('nav-branch-1'))).dy,
      lessThan(tester.getCenter(find.byKey(const Key('nav-branch-6'))).dy),
    );
    expect(
      tester.getCenter(find.byKey(const Key('nav-branch-6'))).dy,
      lessThan(tester.getCenter(find.byKey(const Key('nav-branch-7'))).dy),
    );
    expect(
      tester.getCenter(find.byKey(const Key('main-nav-toggle'))).dy,
      greaterThan(tester.getCenter(find.byIcon(Icons.settings)).dy),
    );
    expect(
      tester.getSize(find.byKey(const Key('main-nav-rail'))).width,
      MainNavRail.collapsedWidth,
    );
    expect(_labelOpacity(tester, '生成'), 0);

    final agentIcon = find.byIcon(Icons.smart_toy_outlined);
    final agentTooltip = find.ancestor(
      of: agentIcon,
      matching: find.byType(Tooltip),
    );
    expect(agentTooltip, findsOneWidget);
    expect(tester.getSize(agentTooltip), const Size.square(48));
    expect(tester.getCenter(agentTooltip), tester.getCenter(agentIcon));
    final tooltip = tester.widget<Tooltip>(agentTooltip);
    expect(tooltip.message, '智能体');
    expect(tooltip.verticalOffset, 24);

    await tester.scrollUntilVisible(
      find.byKey(const Key('main-nav-toggle')),
      120,
      scrollable: find.descendant(
        of: find.byKey(const Key('main-nav-secondary-scroll')),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.tap(find.byKey(const Key('main-nav-toggle')));
    await tester.pumpAndSettle();

    expect(storage.isExpanded, isTrue);
    expect(
      tester.getSize(find.byKey(const Key('main-nav-rail'))).width,
      MainNavRail.expandedWidth,
    );
    expect(find.text('生成'), findsOneWidget);
    expect(find.text('创作'), findsOneWidget);
    expect(find.text('素材库'), findsOneWidget);
    expect(find.text('统计'), findsOneWidget);
    expect(find.text('Discord 社群'), findsNothing);
    expect(find.text('GitHub 仓库'), findsNothing);
    expect(find.text('智能体'), findsOneWidget);
    expect(find.text('生成任务'), findsNothing);
    expect(find.text('收起侧边栏'), findsOneWidget);
    expect(find.text('v${AppVersion.versionName}'), findsOneWidget);
    expect(find.byIcon(Icons.keyboard_double_arrow_left), findsOneWidget);

    final dictionary = find.byKey(const Key('nav-branch-6'));
    await tester.ensureVisible(dictionary);
    await tester.tap(dictionary);
    verify(
      () => navigationShell.goBranch(AppBranch.tagLibrary.index),
    ).called(1);

    await tester.tap(find.byKey(const Key('main-nav-toggle')));
    await tester.pumpAndSettle();

    expect(storage.isExpanded, isFalse);
    expect(
      tester.getSize(find.byKey(const Key('main-nav-rail'))).width,
      MainNavRail.collapsedWidth,
    );
    expect(_labelOpacity(tester, '生成'), 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('高侧栏下次级操作组锚定底部', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await _pumpAuthenticatedRail(tester);

    final railBottom = tester
        .getBottomRight(find.byKey(const Key('main-nav-rail')))
        .dy;
    final toggleBottom = tester
        .getBottomRight(find.byKey(const Key('main-nav-toggle')))
        .dy;
    expect(toggleBottom, closeTo(railBottom - 6, 0.01));
    expect(tester.takeException(), isNull);
  });

  testWidgets('展开动画保持内容布局稳定且快速反向切换连续', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 860));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final navigationShell = _MockNavigationShell();
    final storage = _FakeMainNavStorage();
    when(() => navigationShell.currentIndex).thenReturn(0);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStorageServiceProvider.overrideWith((ref) => storage),
          queueExecutionNotifierProvider.overrideWith(
            _FakeQueueExecutionNotifier.new,
          ),
          replicationQueueNotifierProvider.overrideWith(
            _FakeReplicationQueueNotifier.new,
          ),
        ],
        child: MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: MainNavRail(navigationShell: navigationShell)),
        ),
      ),
    );
    await tester.pump();

    final collapsedIconCenter = tester.getCenter(find.byIcon(Icons.brush));
    final anchoredToggleBottom = tester
        .getBottomRight(find.byKey(const Key('main-nav-toggle')))
        .dy;
    await tester.tap(find.byKey(const Key('main-nav-toggle')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));

    final expandingWidth = _railWidth(tester);
    expect(
      expandingWidth,
      inExclusiveRange(MainNavRail.collapsedWidth, MainNavRail.expandedWidth),
    );
    expect(_railContentWidth(tester), MainNavRail.expandedWidth);
    expect(tester.getCenter(find.byIcon(Icons.brush)), collapsedIconCenter);
    expect(
      tester.getBottomRight(find.byKey(const Key('main-nav-toggle'))).dy,
      anchoredToggleBottom,
    );
    final sharedLabelAnimation = _labelFade(tester, '生成').opacity;
    final normalizedWidth =
        (expandingWidth - MainNavRail.collapsedWidth) /
        (MainNavRail.expandedWidth - MainNavRail.collapsedWidth);
    expect(sharedLabelAnimation.value, lessThan(normalizedWidth));
    final sharedFadeCount = tester
        .widgetList<FadeTransition>(
          find.byType(FadeTransition, skipOffstage: false),
        )
        .where((fade) => identical(fade.opacity, sharedLabelAnimation))
        .length;
    expect(sharedFadeCount, greaterThan(5));
    expect(find.byType(AnimatedOpacity), findsNothing);

    await tester.tap(find.byKey(const Key('main-nav-toggle')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    final reversingWidth = _railWidth(tester);
    expect(reversingWidth, lessThan(expandingWidth));

    await tester.tap(find.byKey(const Key('main-nav-toggle')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(_railWidth(tester), greaterThan(reversingWidth));
    expect(_railContentWidth(tester), MainNavRail.expandedWidth);
    expect(tester.getCenter(find.byIcon(Icons.brush)), collapsedIconCenter);

    await tester.pumpAndSettle();
    expect(_railWidth(tester), MainNavRail.expandedWidth);
    expect(_labelOpacity(tester, '生成'), 1);
    expect(storage.isExpanded, isTrue);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const Key('main-nav-toggle')));
    await tester.pump(const Duration(milliseconds: 40));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('disableAnimations 下切换首帧到达终态', (tester) async {
    await tester.binding.setSurfaceSize(const Size(620, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final navigationShell = _MockNavigationShell();
    final storage = _FakeMainNavStorage();
    when(() => navigationShell.currentIndex).thenReturn(1);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStorageServiceProvider.overrideWith((ref) => storage),
          queueExecutionNotifierProvider.overrideWith(
            _FakeQueueExecutionNotifier.new,
          ),
          replicationQueueNotifierProvider.overrideWith(
            _FakeReplicationQueueNotifier.new,
          ),
        ],
        child: MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(620, 600),
              disableAnimations: true,
            ),
            child: Scaffold(
              body: MainNavRail(navigationShell: navigationShell),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final selectedBefore = tester
        .widget<Icon>(find.byIcon(Icons.photo_library))
        .color;
    await tester.scrollUntilVisible(
      find.byKey(const Key('main-nav-toggle')),
      120,
      scrollable: find.descendant(
        of: find.byKey(const Key('main-nav-secondary-scroll')),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.tap(find.byKey(const Key('main-nav-toggle')));
    await tester.pump();

    expect(_railWidth(tester), MainNavRail.expandedWidth);
    expect(_labelOpacity(tester, '生成'), 1);
    expect(
      tester.widget<Icon>(find.byIcon(Icons.photo_library)).color,
      selectedBefore,
    );
    verifyNever(() => navigationShell.goBranch(any()));
    expect(tester.takeException(), isNull);
  });

  testWidgets('左下角一键切换深浅模式并随系统亮度反向切换', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final navigationShell = _MockNavigationShell();
    final storage = _FakeMainNavStorage()..isExpanded = true;
    when(() => navigationShell.currentIndex).thenReturn(0);

    final platformBrightness = ValueNotifier<Brightness>(Brightness.light);
    addTearDown(platformBrightness.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStorageServiceProvider.overrideWith((ref) => storage),
          queueExecutionNotifierProvider.overrideWith(
            _FakeQueueExecutionNotifier.new,
          ),
          replicationQueueNotifierProvider.overrideWith(
            _FakeReplicationQueueNotifier.new,
          ),
        ],
        child: MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => ValueListenableBuilder<Brightness>(
            valueListenable: platformBrightness,
            builder: (context, brightness, _) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(platformBrightness: brightness),
              child: child!,
            ),
          ),
          home: Scaffold(body: MainNavRail(navigationShell: navigationShell)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final toggle = find.byKey(const Key('theme-mode-toggle-nav-item'));
    expect(toggle, findsOneWidget);
    expect(find.byKey(const Key('queue-nav-item')), findsNothing);
    expect(
      tester.getCenter(toggle).dy,
      greaterThan(tester.getCenter(find.byKey(const Key('agent-nav-item'))).dy),
    );
    expect(
      tester.getCenter(toggle).dy,
      lessThan(tester.getCenter(find.byKey(const Key('nav-branch-8'))).dy),
    );
    expect(find.byIcon(Icons.light_mode_outlined), findsOneWidget);
    expect(find.text('切换浅色模式'), findsOneWidget);

    await tester.tap(toggle);
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(tester.element(toggle));
    expect(container.read(themeNotifierProvider).themeMode, ThemeMode.light);
    expect(storage.themeMode, 'light');
    expect(find.byIcon(Icons.dark_mode_outlined), findsOneWidget);
    expect(find.text('切换深色模式'), findsOneWidget);

    await container
        .read(themeNotifierProvider.notifier)
        .setThemeMode(ThemeMode.system);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.dark_mode_outlined), findsOneWidget);
    expect(find.text('切换深色模式'), findsOneWidget);

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(container.read(themeNotifierProvider).themeMode, ThemeMode.dark);
    expect(storage.themeMode, 'dark');

    await container
        .read(themeNotifierProvider.notifier)
        .setThemeMode(ThemeMode.system);
    platformBrightness.value = Brightness.dark;
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.light_mode_outlined), findsOneWidget);
    expect(find.text('切换浅色模式'), findsOneWidget);

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(container.read(themeNotifierProvider).themeMode, ThemeMode.light);
    expect(storage.themeMode, 'light');
    expect(tester.takeException(), isNull);
  });
}

Future<void> _pumpAuthenticatedRail(
  WidgetTester tester, {
  ValueNotifier<MediaQueryData>? mediaQuery,
}) async {
  final navigationShell = _MockNavigationShell();
  final storage = _FakeMainNavStorage()..isExpanded = true;
  when(() => navigationShell.currentIndex).thenReturn(0);

  final rail = Scaffold(body: MainNavRail(navigationShell: navigationShell));
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        localStorageServiceProvider.overrideWith((ref) => storage),
        queueExecutionNotifierProvider.overrideWith(
          _FakeQueueExecutionNotifier.new,
        ),
        replicationQueueNotifierProvider.overrideWith(
          _FakeReplicationQueueNotifier.new,
        ),
      ],
      child: MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: mediaQuery == null
            ? null
            : (context, child) => ValueListenableBuilder<MediaQueryData>(
                valueListenable: mediaQuery,
                builder: (context, data, _) =>
                    MediaQuery(data: data, child: child!),
              ),
        home: rail,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

double _railWidth(WidgetTester tester) =>
    tester.getSize(find.byKey(const Key('main-nav-rail'))).width;

double _railContentWidth(WidgetTester tester) =>
    tester.getSize(find.byKey(const Key('main-nav-rail-content'))).width;

FadeTransition _labelFade(WidgetTester tester, String label) {
  final fade = find.ancestor(
    of: find.text(label),
    matching: find.byType(FadeTransition),
  );
  return tester.widget<FadeTransition>(fade.first);
}

double _labelOpacity(WidgetTester tester, String label) =>
    _labelFade(tester, label).opacity.value;
