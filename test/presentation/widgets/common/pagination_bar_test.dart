import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:nai_launcher/app/shell/mobile_shell.dart';
import 'package:nai_launcher/features/queue/providers/replication_queue_provider.dart';
import 'package:nai_launcher/features/settings/providers/update_provider.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';
import 'package:nai_launcher/design_system/layouts/interaction_policy.dart';
import 'package:nai_launcher/shared/providers/mobile_shell_overlay_provider.dart';
import 'package:nai_launcher/design_system/components/pagination_bar.dart';

import '../../../helpers/ink_expectations.dart';

void main() {
  testWidgets('narrow gallery pagination matches the compact online style', (
    tester,
  ) async {
    int? selectedPage;
    await _pumpPagination(
      tester,
      width: 430,
      onPageChanged: (page) => selectedPage = page,
    );

    expect(find.text('第 2 页'), findsOneWidget);
    expect(find.text('120 张'), findsOneWidget);
    expect(find.byIcon(Icons.chevron_left), findsOneWidget);
    expect(find.byIcon(Icons.chevron_right), findsOneWidget);
    expect(find.byIcon(Icons.edit), findsOneWidget);
    expect(tester.getSize(find.byType(PaginationBar)).height, 48);
    final barRect = tester.getRect(find.byType(PaginationBar));
    final navigationRect = tester.getRect(
      find.byKey(const ValueKey('pagination-narrow-navigation')),
    );
    final totalInfoRect = tester.getRect(
      find.byKey(const ValueKey('pagination-narrow-total-info')),
    );
    final trailingActionRect = tester.getRect(
      find.byKey(const ValueKey('pagination-narrow-trailing-action')),
    );
    expect(navigationRect.center.dx, closeTo(barRect.center.dx, 0.1));
    expect(totalInfoRect.right, lessThanOrEqualTo(navigationRect.left));
    expect(trailingActionRect.left, greaterThanOrEqualTo(navigationRect.right));
    expect(tester.takeException(), isNull);

    await tester.tap(find.byIcon(Icons.chevron_right));
    await tester.pump();
    expect(selectedPage, 2);
  });

  testWidgets('very narrow pagination keeps every setting reachable', (
    tester,
  ) async {
    await _pumpPagination(tester, width: 320, onPageChanged: (_) {});

    expect(find.byIcon(Icons.photo_library_outlined), findsOneWidget);
    expect(find.text('120'), findsOneWidget);
    expect(find.text('120 张'), findsNothing);
    expect(
      find.byKey(const ValueKey('pagination-narrow-items-per-page')),
      findsOneWidget,
    );
    expect(tester.getSize(find.byType(PaginationBar)).height, 48);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'narrow pagination hides total count when showTotalInfo is false',
    (tester) async {
      for (final width in [320.0, 390.0]) {
        await _pumpPagination(
          tester,
          width: width,
          showTotalInfo: false,
          onPageChanged: (_) {},
        );
        expect(find.byIcon(Icons.photo_library_outlined), findsNothing);
        expect(find.text('120'), findsNothing);
        expect(find.text('120 张'), findsNothing);
        final barRect = tester.getRect(find.byType(PaginationBar));
        final navigationRect = tester.getRect(
          find.byKey(const ValueKey('pagination-narrow-navigation')),
        );
        expect(
          navigationRect.center.dx,
          closeTo(barRect.center.dx, 0.5),
          reason: 'width=$width 页码区须保持居中对称',
        );
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'narrow items-per-page MenuAnchor keeps MobileShell bottom bar visible',
    (tester) async {
      int? selectedSize;
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final router = GoRouter(
        initialLocation: '/library',
        routes: [
          StatefulShellRoute.indexedStack(
            builder: (context, state, navigationShell) => MobileShell(
              navigationShell: navigationShell,
              branchHasNestedRoute: false,
              content: navigationShell,
            ),
            branches: [
              for (final path in [
                '/gen',
                '/create',
                '/library',
                '/prompts',
                '/more',
              ])
                StatefulShellBranch(
                  routes: [
                    GoRoute(
                      path: path,
                      builder: (_, _) => path == '/library'
                          ? Scaffold(
                              body: const SizedBox.expand(),
                              bottomNavigationBar: PaginationBar(
                                currentPage: 0,
                                totalPages: 2,
                                totalItems: 80,
                                itemsPerPage: 50,
                                showTotalInfo: false,
                                tonalCard: true,
                                onPageChanged: (_) {},
                                onItemsPerPageChanged: (size) =>
                                    selectedSize = size,
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ],
                ),
            ],
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            updateStateProvider.overrideWith(_IdleUpdateState.new),
            replicationQueueNotifierProvider.overrideWith(_IdleQueue.new),
            mobileShellOverlayNotifierProvider.overrideWith(_EmptyOverlay.new),
          ],
          child: MaterialApp.router(
            routerConfig: router,
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final navFrameFinder = find.byKey(
        const ValueKey('mobile-bottom-navigation-frame'),
      );
      final navRectBefore = tester.getRect(navFrameFinder);
      final barRectBefore = tester.getRect(find.byType(PaginationBar));

      await tester.tap(
        find.byKey(const ValueKey('pagination-narrow-items-per-page')),
      );
      await tester.pumpAndSettle();

      // 展开菜单后底部导航栏和分页栏位置纹丝不动
      expect(navFrameFinder, findsOneWidget);
      expect(tester.getRect(navFrameFinder), navRectBefore);
      expect(tester.getRect(find.byType(PaginationBar)), barRectBefore);

      final option100 = find.byKey(
        const ValueKey('pagination-items-per-page-option-100'),
      );
      expect(option100.hitTestable(), findsOneWidget);
      final optionRect = tester.getRect(option100);
      expect(optionRect.left, greaterThanOrEqualTo(0));
      expect(optionRect.right, lessThanOrEqualTo(390));
      expect(optionRect.top, greaterThanOrEqualTo(0));
      expect(optionRect.bottom, lessThanOrEqualTo(barRectBefore.top + 8));

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(option100, findsNothing);
      expect(selectedSize, isNull);
      expect(router.routeInformationProvider.value.uri.path, '/library');
      expect(tester.getRect(navFrameFinder), navRectBefore);
      expect(tester.getRect(find.byType(PaginationBar)), barRectBefore);

      await tester.tap(
        find.byKey(const ValueKey('pagination-narrow-items-per-page')),
      );
      await tester.pumpAndSettle();
      await tester.tap(option100);
      await tester.pumpAndSettle();

      expect(selectedSize, 100);
      expect(navFrameFinder, findsOneWidget);
      expect(tester.getRect(navFrameFinder), navRectBefore);
      expect(tester.getRect(find.byType(PaginationBar)), barRectBefore);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('width and text-scale matrix reflows without overflow', (
    tester,
  ) async {
    for (final textScale in [1.0, 1.3, 2.0, 3.0]) {
      for (final width in [360.0, 412.0, 600.0, 700.0, 840.0, 1180.0, 1600.0]) {
        await _pumpPagination(
          tester,
          width: width,
          totalPages: 12,
          textScaler: TextScaler.linear(textScale),
          onPageChanged: (_) {},
        );
        expect(
          tester.takeException(),
          isNull,
          reason: 'width=$width, textScale=$textScale',
        );
      }
    }
  });

  testWidgets('editing closes when pagination becomes loading', (tester) async {
    final semantics = tester.ensureSemantics();
    var loading = false;
    var changes = 0;
    late StateSetter setHostState;

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: StatefulBuilder(
          builder: (context, setState) {
            setHostState = setState;
            return Scaffold(
              body: SizedBox(
                width: 360,
                child: PaginationBar(
                  currentPage: 1,
                  totalPages: 3,
                  loading: loading,
                  onPageChanged: (_) => changes++,
                ),
              ),
            );
          },
        ),
      ),
    );

    await tester.tap(find.text('第 2 页'));
    await tester.pump();
    expect(find.byType(EditableText), findsOneWidget);

    setHostState(() => loading = true);
    await tester.pump();
    expect(find.byType(EditableText), findsNothing);
    expect(find.bySemanticsLabel('加载中...'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(changes, 0);
    semantics.dispose();
  });

  testWidgets('touch targets remain 48dp and loading blocks navigation', (
    tester,
  ) async {
    var changes = 0;
    await _pumpPagination(
      tester,
      width: 840,
      loading: true,
      interactionPolicy: const InteractionPolicy(
        modality: InteractionModality.touch,
        touchAvailable: true,
        precisePointerAvailable: false,
      ),
      onPageChanged: (_) => changes++,
    );

    for (final button in find.byType(IconButton).evaluate()) {
      expect(
        tester
            .getSize(find.byElementPredicate((element) => element == button))
            .height,
        greaterThanOrEqualTo(48),
      );
    }
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(find.byIcon(Icons.chevron_right));
    expect(changes, 0);
  });

  testWidgets('tonal pagination remains distinct from a collapsed canvas', (
    tester,
  ) async {
    const canvas = Color(0xFF111111);
    final colorScheme = ColorScheme.fromSeed(
      seedColor: Colors.red,
      brightness: Brightness.dark,
    ).copyWith(surface: canvas, surfaceContainer: canvas);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(colorScheme: colorScheme),
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: PaginationBar(
            currentPage: 0,
            totalPages: 1,
            tonalCard: true,
            onPageChanged: (_) {},
          ),
        ),
      ),
    );

    final tonalContainer = tester
        .widgetList<Container>(
          find.descendant(
            of: find.byType(PaginationBar),
            matching: find.byType(Container),
          ),
        )
        .firstWhere(
          (container) =>
              container.decoration is BoxDecoration &&
              (container.decoration! as BoxDecoration).borderRadius != null,
        );
    final decoration = tonalContainer.decoration! as BoxDecoration;

    expect(decoration.color, isNot(canvas));
  });

  testWidgets('窄屏跳页按钮的悬停与按压反馈画在分页条底色之上', (tester) async {
    await _pumpPagination(tester, width: 430, onPageChanged: (_) {});
    final bar = find
        .descendant(
          of: find.byType(PaginationBar),
          matching: find.byWidgetPredicate(
            (widget) => widget is Container && widget.decoration != null,
          ),
        )
        .first;
    final jump = find
        .ancestor(of: find.text('第 2 页'), matching: find.byType(InkWell))
        .first;
    final theme = Theme.of(tester.element(jump));
    final fill = theme.colorScheme.surface;

    await hoverOver(tester, jump);
    expectInkOnTop(tester, bar, ink: theme.hoverColor, below: fill);

    final press = await pressAndHold(tester, jump);
    expectInkOnTop(tester, bar, ink: theme.highlightColor, below: fill);
    await press.up();
    await tester.pump();
    expect(find.byType(EditableText), findsOneWidget);
  });

  testWidgets(
    '每页数量下拉框的键盘焦点高亮画在下拉框底色之上',
    (tester) async {
      await _pumpPagination(tester, width: 900, onPageChanged: (_) {});
      final dropdown = find.byType(DropdownButton<int>);
      final container = find
          .ancestor(of: dropdown, matching: find.byType(Container))
          .first;
      final theme = Theme.of(tester.element(dropdown));

      await tabUntilFocused(
        tester,
        find.descendant(of: dropdown, matching: find.byType(InkWell)).first,
      );
      expectInkOnTop(
        tester,
        container,
        ink: theme.focusColor,
        below: theme.colorScheme.surfaceContainerHigh,
      );
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.macOS,
    }),
  );
}

Future<void> _pumpPagination(
  WidgetTester tester, {
  required double width,
  required ValueChanged<int> onPageChanged,
  bool loading = false,
  bool showTotalInfo = true,
  int totalPages = 3,
  TextScaler textScaler = TextScaler.noScaling,
  InteractionPolicy? interactionPolicy,
}) async {
  await tester.binding.setSurfaceSize(Size(width, 240));
  addTearDown(() => tester.binding.setSurfaceSize(null));

  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('zh'),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: textScaler),
        child: child!,
      ),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: InteractionPolicyScope(
        initialPolicy: interactionPolicy,
        child: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: PaginationBar(
              currentPage: 1,
              totalPages: totalPages,
              totalItems: 120,
              itemsPerPage: 60,
              showTotalInfo: showTotalInfo,
              loading: loading,
              onItemsPerPageChanged: (_) {},
              onPageChanged: onPageChanged,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

class _IdleUpdateState extends UpdateStateNotifier {
  @override
  UpdateState build() => const UpdateState();
}

class _IdleQueue extends ReplicationQueueNotifier {
  @override
  ReplicationQueueState build() => const ReplicationQueueState();
}

class _EmptyOverlay extends MobileShellOverlayNotifier {
  @override
  Set<MobileShellOverlay> build() => const {};
}
