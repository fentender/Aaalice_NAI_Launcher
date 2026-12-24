import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nai_launcher/infrastructure/storage/local_storage_service.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';
import 'package:nai_launcher/features/settings/providers/theme_provider.dart';
import 'package:nai_launcher/app/shell/mobile_more_panel.dart';

import '../../helpers/memory_local_storage.dart';
import '../../helpers/queue_execution_harness.dart';

class _MockNavigationShell extends Mock implements StatefulNavigationShell {
  @override
  String toString({DiagnosticLevel minLevel = DiagnosticLevel.info}) =>
      '_MockNavigationShell';
}

void main() {
  testWidgets(
    'mobile more panel exposes the 7 retained entries without removed items',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 800);
      tester.view.padding = const FakeViewPadding(bottom: 32);
      addTearDown(() {
        tester.view.resetDevicePixelRatio();
        tester.view.resetPhysicalSize();
        tester.view.resetPadding();
      });

      final navigationShell = _MockNavigationShell();
      var importCalls = 0;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ...memoryQueueStorageOverrides(),
            localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
          ],
          child: MaterialApp(
            locale: const Locale('zh'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: Consumer(
              builder: (context, ref, child) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () => showMobileMorePanel(
                      context: context,
                      ref: ref,
                      navigationShell: navigationShell,
                      onImportImageMetadata: (context, ref) async {
                        importCalls++;
                      },
                    ),
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      // Verify removed entries are absent.
      for (final removedKey in const [
        ValueKey('mobile-more-account'),
        ValueKey('mobile-more-vibe-library'),
        ValueKey('mobile-more-precise-ref-library'),
        ValueKey('mobile-more-discord'),
        ValueKey('mobile-more-github'),
      ]) {
        expect(find.byKey(removedKey), findsNothing, reason: '$removedKey');
      }

      // Verify the 7 retained entries.
      expect(find.byType(ListTile), findsNWidgets(7));
      for (final retainedKey in const [
        ValueKey('mobile-more-computer'),
        ValueKey('mobile-more-settings'),
        ValueKey('mobile-more-agent'),
        ValueKey('mobile-more-queue'),
        ValueKey('mobile-more-read-image-metadata'),
        ValueKey('mobile-more-theme-toggle'),
      ]) {
        expect(find.byKey(retainedKey), findsOneWidget, reason: '$retainedKey');
      }
      expect(find.byIcon(Icons.insights_outlined), findsOneWidget);

      const entryKey = ValueKey('mobile-more-read-image-metadata');
      final entry = find.byKey(entryKey);
      expect(find.text('读取图片元数据'), findsOneWidget);

      final tile = tester.widget<ListTile>(
        find.descendant(of: entry, matching: find.byType(ListTile)),
      );
      expect(tile.subtitle, isNull);
      final title = tile.title! as Text;
      expect(title.maxLines, 1);
      expect(find.byType(Scrollbar), findsOneWidget);
      final settings = find.byKey(const ValueKey('mobile-more-settings'));
      await tester.scrollUntilVisible(
        settings,
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(settings.hitTestable(), findsOneWidget);

      await tester.scrollUntilVisible(
        entry,
        -100,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(entry);
      await tester.pumpAndSettle();

      expect(importCalls, 1);
      expect(find.byKey(entryKey), findsNothing);
    },
  );

  testWidgets(
    'mobile more panel exposes instant light/dark theme mode toggle',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 800);
      addTearDown(() {
        tester.view.resetDevicePixelRatio();
        tester.view.resetPhysicalSize();
      });

      final navigationShell = _MockNavigationShell();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ...memoryQueueStorageOverrides(),
            localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
          ],
          child: MaterialApp(
            locale: const Locale('zh'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: Consumer(
              builder: (context, ref, child) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () => showMobileMorePanel(
                      context: context,
                      ref: ref,
                      navigationShell: navigationShell,
                      onImportImageMetadata: (context, ref) async {},
                    ),
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      final themeToggle = find.byKey(const ValueKey('mobile-more-theme-toggle'));
      await tester.scrollUntilVisible(
        themeToggle,
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      expect(themeToggle, findsOneWidget);
      expect(find.text('切换浅色模式'), findsOneWidget);
      expect(
        find.descendant(
          of: themeToggle,
          matching: find.byIcon(Icons.light_mode_outlined),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: themeToggle,
          matching: find.byIcon(Icons.chevron_right),
        ),
        findsNothing,
      );

      final container = ProviderScope.containerOf(tester.element(themeToggle));
      expect(container.read(themeNotifierProvider).themeMode, ThemeMode.dark);

      await tester.tap(themeToggle);
      await tester.pumpAndSettle();

      expect(container.read(themeNotifierProvider).themeMode, ThemeMode.light);
      expect(themeToggle, findsOneWidget);
      expect(find.text('切换深色模式'), findsOneWidget);
      expect(
        find.descendant(
          of: themeToggle,
          matching: find.byIcon(Icons.dark_mode_outlined),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
