import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:nai_launcher/design_system/collection_controls.dart';
import 'package:nai_launcher/design_system/components/compact_icon_button.dart';
import 'package:nai_launcher/design_system/components/themed_button.dart';
import 'package:nai_launcher/design_system/theme/font_config.dart';
import 'package:nai_launcher/design_system/layouts/interaction_policy.dart';
import 'package:nai_launcher/design_system/theme/app_theme.dart';
import 'package:nai_launcher/design_system/theme/semantic_theme.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';

import '../../../helpers/text_layout_expectations.dart';

const _label = 'Pick a clone source';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  for (final (locale, style, brightness, width, scale) in [
    (const Locale('en'), AppStyle.minimalGlass, Brightness.dark, 320.0, 3.0),
    (const Locale('zh'), AppStyle.appleLight, Brightness.light, 390.0, 1.0),
    (const Locale('ja'), AppStyle.proAi, Brightness.dark, 390.0, 3.0),
    (
      const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
      AppStyle.system,
      Brightness.light,
      1180.0,
      1.0,
    ),
  ]) {
    testWidgets('同一套公共控件在 ${locale.toLanguageTag()} / ${width.toInt()} 下可用', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 760);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      final theme = AppTheme.getTheme(
        style,
        brightness,
        fontConfig: const FontConfig(
          displayName: 'Inter',
          fontFamily: 'Inter',
          source: FontSource.system,
        ),
      );
      final changes = <String>[];
      var deletes = 0;
      const clearKey = ValueKey('collection-clear');
      const compactKey = ValueKey('compact-action');
      const loadingKey = ValueKey('loading-action');

      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale),
              disableAnimations: true,
            ),
            child: child!,
          ),
          home: InteractionPolicyScope(
            initialPolicy: InteractionPolicy.touchFirst,
            child: Scaffold(
              body: Builder(
                builder: (context) {
                  final l10n = AppLocalizations.of(context)!;
                  return ListView(
                    padding: const EdgeInsets.all(12),
                    children: [
                      CollectionSearchField(
                        controller: controller,
                        hintText: l10n.common_search,
                        clearTooltip: l10n.common_clear,
                        clearButtonKey: clearKey,
                        onChanged: changes.add,
                      ),
                      Wrap(
                        children: [
                          CollectionFilterChip.choice(
                            label: Text(l10n.common_search),
                            selected: true,
                            onSelected: null,
                          ),
                          CompactIconButton(
                            key: compactKey,
                            icon: Icons.search,
                            tooltip: l10n.common_search,
                            toggleable: true,
                            isActive: true,
                            onPressed: () {},
                          ),
                          ThemedButton(
                            label: Text(l10n.common_delete),
                            style: ThemedButtonStyle.destructive,
                            onPressed: () => deletes++,
                          ),
                          ThemedButton(
                            key: loadingKey,
                            label: Text(l10n.common_save),
                            isLoading: true,
                            onPressed: () => fail('执行中的按钮必须禁用'),
                          ),
                        ],
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final search = find.byType(TextField);
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).style.fontFamily,
        'Inter',
      );
      expect(
        tester.getSize(find.byKey(compactKey)).shortestSide,
        greaterThanOrEqualTo(48),
      );
      await tester.enterText(search, 'wind');
      await tester.pump();
      expect(
        tester.getSize(find.byKey(clearKey)).shortestSide,
        greaterThanOrEqualTo(48),
      );
      await tester.tap(find.byKey(clearKey));
      await tester.pump();
      expect(changes, ['wind', '']);
      expect(find.byKey(clearKey), findsNothing);
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText))
            .focusNode
            .hasFocus,
        isTrue,
      );

      final chip = tester.widget<ChoiceChip>(find.byType(ChoiceChip));
      expect(chip.selected, isTrue);
      expect(chip.onSelected, isNull);
      final loading = find.descendant(
        of: find.byKey(loadingKey),
        matching: find.byType(FilledButton),
      );
      expect(tester.widget<FilledButton>(loading).onPressed, isNull);
      final l10n = AppLocalizations.of(tester.element(search))!;
      final delete = find.widgetWithText(FilledButton, l10n.common_delete);
      final fill = tester.widget<FilledButton>(delete).style!.backgroundColor;
      expect(
        fill!.resolve({}),
        theme.semantic.state(AppStateRole.error).background,
      );
      await tester.tap(delete);
      expect(deletes, 1);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('紧凑主按钮跟随输入命中区，放大文字时可自然增高', (tester) async {
    final theme = AppTheme.getTheme(AppStyle.system, Brightness.light);
    for (final (policy, scale, extent) in [
      (InteractionPolicy.neutral, 1.0, 40.0),
      (InteractionPolicy.touchFirst, 1.0, 48.0),
      (InteractionPolicy.neutral, 3.0, 40.0),
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: InteractionPolicyScope(
            initialPolicy: policy,
            child: Scaffold(
              body: Center(
                child: ThemedButton(
                  compact: true,
                  onPressed: () {},
                  label: const Text('New session'),
                ),
              ),
            ),
          ),
        ),
      );
      final size = tester.getSize(find.byType(ThemedButton));
      expect(size.height, scale == 1 ? extent : greaterThan(extent));
    }
  });

  testWidgets('窄槽位里放大文字时标签换行，不溢出槽位', (tester) async {
    await _pump(
      tester,
      ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 160),
        child: CompactIconButton(
          icon: Icons.my_location,
          label: _label,
          onPressed: () {},
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    final label = tester.renderObject<RenderParagraph>(find.text(_label));
    expect(
      label.getMaxIntrinsicWidth(double.infinity),
      greaterThan(label.size.width),
      reason: '标签确实换了行',
    );
    expect(
      tester.getRect(find.byType(CompactIconButton)).width,
      lessThanOrEqualTo(160),
    );
  });

  testWidgets('宽度不受限时标签保持单行', (tester) async {
    await _pump(
      tester,
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: CompactIconButton(
          icon: Icons.my_location,
          label: _label,
          onPressed: () {},
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expectSingleLineUntruncated(tester, find.text(_label));
  });

  testWidgets('开关按钮把激活态作为读屏的开关状态', (tester) async {
    for (final isActive in const [true, false]) {
      await _pump(
        tester,
        CompactIconButton(
          icon: Icons.my_location,
          label: _label,
          tooltip: 'Also Alt+click',
          isActive: isActive,
          toggleable: true,
          onPressed: () {},
        ),
      );

      expect(
        tester.getSemantics(find.byType(CompactIconButton)),
        isSemantics(
          label: _label,
          tooltip: 'Also Alt+click',
          isButton: true,
          hasToggledState: true,
          isToggled: isActive,
          hasTapAction: true,
        ),
        reason: 'isActive=$isActive',
      );
    }
  });

  testWidgets('普通按钮不声明开关状态', (tester) async {
    await _pump(
      tester,
      CompactIconButton(
        icon: Icons.refresh,
        label: 'Refresh',
        isActive: true,
        onPressed: () {},
      ),
    );

    expect(
      tester.getSemantics(find.byType(CompactIconButton)),
      isSemantics(label: 'Refresh', isButton: true, hasToggledState: false),
    );
  });
}

Future<void> _pump(WidgetTester tester, Widget child) async {
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, app) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: const TextScaler.linear(3)),
        child: app!,
      ),
      home: Scaffold(
        body: Align(alignment: Alignment.topLeft, child: child),
      ),
    ),
  );
  await tester.pumpAndSettle();
}
