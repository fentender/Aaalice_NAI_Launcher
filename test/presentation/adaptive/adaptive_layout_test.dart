import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/design_system/layouts/adaptive_layout.dart';
import 'package:nai_launcher/design_system/page_top_bar.dart';

void main() {
  test('breakpoints classify the required viewport matrix', () {
    expect(AdaptiveBreakpoints.classifyWidth(360), WindowSizeClass.compact);
    expect(AdaptiveBreakpoints.classifyWidth(600), WindowSizeClass.medium);
    expect(AdaptiveBreakpoints.classifyWidth(840), WindowSizeClass.expanded);
    expect(AdaptiveBreakpoints.classifyWidth(1180), WindowSizeClass.wide);
    expect(AdaptiveBreakpoints.classifyWidth(1600), WindowSizeClass.wide);
  });

  testWidgets('page titles grow while workspace chrome keeps a usable body', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 480));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const body = ValueKey('page-body');
    const title = 'A long localized page title';

    Future<double> availableBodyHeight({required bool workspace}) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            appBarTheme: const AppBarThemeData(toolbarHeight: 60),
          ),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(3)),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              appBar: workspace
                  ? PageTopBar.workspace(
                      context: context,
                      title: const Icon(Icons.edit),
                    )
                  : PageTopBar.withTitle(
                      context: context,
                      title: const PageTitle(title),
                    ),
              body: const SizedBox.expand(key: body),
            ),
          ),
        ),
      );
      return tester.getSize(find.byKey(body)).height;
    }

    final pageHeight = await availableBodyHeight(workspace: false);
    expect(find.text(title), findsOneWidget);
    expect(tester.getSize(find.text(title)).height, greaterThan(80));
    final workspaceHeight = await availableBodyHeight(workspace: true);
    expect(workspaceHeight, 420);
    expect(workspaceHeight, greaterThan(pageHeight));
    expect(tester.takeException(), isNull);
  });

  testWidgets('AdaptiveLayout selects compact, medium, and expanded branches', (
    tester,
  ) async {
    for (final scenario in <(double, String)>[
      (360, 'compact'),
      (700, 'medium'),
      (1180, 'expanded'),
    ]) {
      await tester.binding.setSurfaceSize(Size(scenario.$1, 600));
      await tester.pumpWidget(
        MaterialApp(
          home: AdaptiveLayout(
            compact: (_) => const Text('compact'),
            medium: (_) => const Text('medium'),
            expanded: (_) => const Text('expanded'),
          ),
        ),
      );
      expect(find.text(scenario.$2), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('slot areas and content bounds follow the current class', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1600, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late AdaptiveSlotAreas areas;
    late BoxConstraints content;
    await tester.pumpWidget(
      MaterialApp(
        home: AdaptiveSlotLayout(
          builder: (context, value) {
            areas = value;
            return AdaptiveContentBounds(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  content = constraints;
                  return const SizedBox.expand();
                },
              ),
            );
          },
        ),
      ),
    );

    expect(areas.sizeClass, WindowSizeClass.wide);
    expect(
      areas.workspaceContentMaxWidth,
      AdaptiveBreakpoints.workspaceContentMaxWidth,
    );
    expect(content.maxWidth, AdaptiveBreakpoints.readableContentMaxWidth);
  });

  test('slot policy keeps Medium rail and derives panes from real widths', () {
    const areas = AdaptiveSlotAreas(
      constraints: BoxConstraints(maxWidth: 700),
      sizeClass: WindowSizeClass.medium,
      horizontalPadding: 20,
      workspaceContentMaxWidth: 660,
      minimumTargetExtent: 40,
    );

    expect(areas.usesNavigationRail, isTrue);
    expect(
      areas.canFitSupportingPane(
        mainMinimumWidth: 400,
        supportingMinimumWidth: 240,
      ),
      isTrue,
    );
    expect(
      areas.canFitSupportingPane(
        mainMinimumWidth: 500,
        supportingMinimumWidth: 240,
      ),
      isFalse,
    );
  });
}
