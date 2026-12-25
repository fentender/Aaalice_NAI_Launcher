import 'dart:ui' show PointerDeviceKind;

import 'package:nai_launcher/core/constants/storage_keys.dart';
import 'package:nai_launcher/features/prompt/widgets/prompt/tag_editor_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nai_launcher/infrastructure/platform/platform_capabilities.dart';
import 'package:nai_launcher/features/prompt/services/prompt_token_counter_service.dart';
import 'package:nai_launcher/infrastructure/storage/local_storage_service.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';
import 'package:nai_launcher/design_system/layouts/interaction_policy.dart';
import 'package:nai_launcher/features/prompt/prompt_assistant/providers/prompt_assistant_history_provider.dart';
import 'package:nai_launcher/features/prompt/prompt_assistant/providers/prompt_assistant_state_provider.dart';
import 'package:nai_launcher/features/generation/providers/generation/generation_params_notifier.dart';
import 'package:nai_launcher/features/prompt/providers/prompt_token_counter_provider.dart';
import 'package:nai_launcher/features/prompt/screens/generation/widgets/prompt_input.dart';
import 'package:nai_launcher/design_system/theme/core/input_surface_style.dart';
import 'package:nai_launcher/design_system/components/input_surface_container.dart';
import 'package:nai_launcher/design_system/components/themed_input.dart';
import 'package:nai_launcher/features/prompt/widgets/prompt/weight_adjust_toolbar.dart';
import 'package:nai_launcher/features/prompt/widgets/prompt/fixed_tags_button.dart';
import 'package:nai_launcher/features/prompt/widgets/prompt/quality_tags_selector.dart';
import 'package:nai_launcher/features/prompt/widgets/prompt/uc_preset_selector.dart';
import 'package:nai_launcher/features/prompt/widgets/prompt/toolbar/prompt_editor_toolbar.dart';
import 'package:nai_launcher/features/prompt/widgets/prompt/toolbar/prompt_editor_toolbar_config.dart';
import 'package:nai_launcher/features/prompt/widgets/prompt/unified/unified_prompt_config.dart';
import 'package:nai_launcher/features/prompt/widgets/prompt/unified/unified_prompt_input.dart';

import '../../../../helpers/memory_local_storage.dart';

void main() {
  testWidgets('主提示词拖动高度保留正文并跨正负和标签模式复用', (tester) async {
    final storage = _TestLocalStorageService();
    final app = ProviderScope(
      overrides: [
        localStorageServiceProvider.overrideWith((ref) {
          return storage;
        }),
        promptTokenUsageProvider(PromptTokenCountTarget.positive).overrideWith(
          (ref) async => const PromptTokenUsage(usedTokens: 0, limit: 512),
        ),
        promptTokenUsageProvider(PromptTokenCountTarget.negative).overrideWith(
          (ref) async => const PromptTokenUsage(usedTokens: 0, limit: 512),
        ),
      ],
      child: const MaterialApp(
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: SingleChildScrollView(child: PromptInputWidget(autoGrow: true)),
        ),
      ),
    );
    await tester.pumpWidget(app);

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final positive = find.byKey(
      const ValueKey('generation_prompt_positive_input'),
    );
    final text = find
        .descendant(of: positive, matching: find.byType(EditableText))
        .first;
    await tester.enterText(text, 'cat, dog');
    await tester.pump();
    final editor = tester.widget<EditableText>(text);
    editor.controller.selection = const TextSelection.collapsed(offset: 3);
    await tester.pump();
    // Dismiss the autocomplete overlay before interacting with the bottom edge.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    final editorState = tester.state(text);
    final oldHeight = tester.getSize(positive).height;
    final handle = find.byKey(
      const ValueKey('generation-prompt-height-handle'),
    );
    await tester.drag(
      handle,
      const Offset(0, 100),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    final manualHeight = tester.getSize(positive).height;
    expect(manualHeight, greaterThan(oldHeight + 40));
    expect(tester.state(text), same(editorState));
    expect(editor.focusNode.hasFocus, isTrue);
    expect(editor.controller.text, 'cat, dog');
    expect(
      editor.controller.selection,
      const TextSelection.collapsed(offset: 3),
    );

    await tester.tap(find.byKey(const ValueKey('tag-mode-button')));
    await tester.pump();
    expect(tester.getSize(positive).height, manualHeight);
    await tester.drag(
      handle,
      const Offset(0, -40),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    final tagHeight = tester.getSize(positive).height;
    expect(tagHeight, lessThan(manualHeight));
    expect(editor.controller.text, 'cat, dog');
    await tester.tap(find.byIcon(Icons.block).first);
    await tester.pump();
    final negative = find.byKey(
      const ValueKey('generation_prompt_negative_input'),
    );
    expect(tester.getSize(negative).height, tagHeight);
    expect(find.byType(TagEditorView), findsNothing);
    expect(tester.takeException(), isNull);
    // Settle the double-tap recognizer and the existing toolbar blur delay.
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(
      storage.getSetting<double>(StorageKeys.promptEditorManualHeight),
      tagHeight,
    );
    expect(
      storage.getSetting<bool>(
        '${StorageKeys.promptTagMode}.generation_prompt_main',
      ),
      isTrue,
    );
    await tester.pumpWidget(app);
    await tester.pump();
    expect(tester.getSize(positive).height, tagHeight);
    expect(find.byType(TagEditorView), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tag-mode-button')));
    await tester.pump();
    expect(
      storage.getSetting<bool>(
        '${StorageKeys.promptTagMode}.generation_prompt_main',
      ),
      isFalse,
    );
    Focus.of(tester.element(handle)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.pump();
    expect(
      storage.getSetting<double>(StorageKeys.promptEditorManualHeight),
      isNull,
    );
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(app);
    await tester.pump();
    expect(tester.getSize(positive).height, oldHeight);
    expect(find.byType(TagEditorView), findsNothing);
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('冷启动时切换到负面提示词不会抛出异常', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStorageServiceProvider.overrideWith((ref) {
            return _TestLocalStorageService();
          }),
          promptTokenUsageProvider(
            PromptTokenCountTarget.positive,
          ).overrideWith(
            (ref) async => const PromptTokenUsage(usedTokens: 0, limit: 512),
          ),
          promptTokenUsageProvider(
            PromptTokenCountTarget.negative,
          ).overrideWith(
            (ref) async => const PromptTokenUsage(usedTokens: 0, limit: 512),
          ),
        ],
        child: const MaterialApp(
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: SizedBox(width: 960, height: 420, child: PromptInputWidget()),
          ),
        ),
      ),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.byIcon(Icons.block).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      find.byKey(const ValueKey('generation_prompt_negative_input')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('响应式壳层切换保持提示词控制器、选区与焦点', (tester) async {
    final harnessKey = GlobalKey<_ResponsivePromptHarnessState>();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStorageServiceProvider.overrideWith(
            (ref) => _TestLocalStorageService(),
          ),
          promptTokenUsageProvider(
            PromptTokenCountTarget.positive,
          ).overrideWith(
            (ref) async => const PromptTokenUsage(usedTokens: 0, limit: 512),
          ),
          promptTokenUsageProvider(
            PromptTokenCountTarget.negative,
          ).overrideWith(
            (ref) async => const PromptTokenUsage(usedTokens: 0, limit: 512),
          ),
        ],
        child: MaterialApp(
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(body: _ResponsivePromptHarness(key: harnessKey)),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final editableFinder = find.descendant(
      of: find.byKey(const ValueKey('responsive-prompt-host')),
      matching: find.byType(EditableText),
    );
    await tester.enterText(editableFinder.first, 'one, two, three');
    await tester.showKeyboard(editableFinder.first);
    final before = tester.widget<EditableText>(editableFinder.first);
    before.controller.selection = const TextSelection(
      baseOffset: 5,
      extentOffset: 8,
    );
    expect(before.focusNode.hasFocus, isTrue);

    harnessKey.currentState!.toggleLayout();
    await tester.pump();
    await tester.pump();

    final after = tester.widget<EditableText>(editableFinder.first);
    expect(identical(after.controller, before.controller), isTrue);
    expect(after.controller.text, 'one, two, three');
    expect(
      after.controller.selection,
      const TextSelection(baseOffset: 5, extentOffset: 8),
    );
    expect(after.focusNode.hasFocus, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('紧凑提示词编辑器使用独立色面且正文没有额外右侧预留', (tester) async {
    const colorScheme = ColorScheme.dark(
      surface: Color(0xFF1A1A1A),
      onSurface: Color(0xFFF4EEDC),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStorageServiceProvider.overrideWith((ref) {
            return _TestLocalStorageService();
          }),
          promptTokenUsageProvider(
            PromptTokenCountTarget.positive,
          ).overrideWith(
            (ref) async => const PromptTokenUsage(usedTokens: 0, limit: 512),
          ),
        ],
        child: MaterialApp(
          theme: ThemeData(colorScheme: colorScheme),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: const Scaffold(
            body: SizedBox(
              width: 400,
              height: 180,
              child: PromptInputWidget(compact: true),
            ),
          ),
        ),
      ),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final expectedColor = inputSurfaceFillColor(colorScheme, prominent: true);
    final surface = find.byKey(
      const ValueKey('generation_prompt_compact_surface'),
    );
    final input = tester.widget<UnifiedPromptInput>(
      find.byKey(const ValueKey('generation_prompt_positive_input')),
    );
    expect(surface, findsOneWidget);
    expect(
      find.descendant(
        of: surface,
        matching: find.byType(InputSurfaceContainer),
      ),
      findsOneWidget,
    );
    expect(input.surfaceColor, expectedColor);
    expect(input.surfaceColor, isNot(colorScheme.surface));
    final surfaceRect = tester.getRect(
      find.descendant(
        of: surface,
        matching: find.byType(InputSurfaceContainer),
      ),
    );
    final editableRect = tester.getRect(
      find.descendant(of: surface, matching: find.byType(EditableText)),
    );
    expect(editableRect.left - surfaceRect.left, closeTo(13, 0.1));
    expect(surfaceRect.right - editableRect.right, closeTo(13, 0.1));
  });

  testWidgets('手机最大化提示词工作台把预设工具放在编辑区下方', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStorageServiceProvider.overrideWith((ref) {
            return _TestLocalStorageService();
          }),
          promptTokenUsageProvider(
            PromptTokenCountTarget.positive,
          ).overrideWith(
            (ref) async => const PromptTokenUsage(usedTokens: 0, limit: 512),
          ),
          promptTokenUsageProvider(
            PromptTokenCountTarget.negative,
          ).overrideWith(
            (ref) async => const PromptTokenUsage(usedTokens: 0, limit: 512),
          ),
        ],
        child: const MaterialApp(
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 320,
                height: 420,
                child: PromptInputWidget(isMaximized: true),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final typeSwitch = find.byKey(
      const ValueKey('generation_prompt_type_switch'),
    );
    final secondaryScroll = find.byKey(
      const ValueKey('generation_prompt_mobile_secondary_scroll'),
    );
    final contextBar = find.byKey(
      const ValueKey('generation_prompt_mobile_context_bar'),
    );
    final clearAction = find.byKey(
      const ValueKey('generation_prompt_mobile_clear_action'),
    );
    final secondaryActions = [
      find.byKey(const ValueKey('generation_prompt_mobile_fixed_tags_action')),
      find.byKey(const ValueKey('generation_prompt_mobile_bottom_actions')),
    ];
    final editor = find.byKey(
      const ValueKey('generation_prompt_positive_input'),
    );

    expect(typeSwitch, findsOneWidget);
    expect(secondaryScroll, findsOneWidget);
    expect(clearAction, findsOneWidget);
    expect(tester.getSize(secondaryScroll).height, greaterThanOrEqualTo(48));
    expect(tester.getSize(secondaryScroll).width, lessThanOrEqualTo(272));
    expect(tester.getSize(clearAction), const Size.square(48));
    expect(
      tester.getRect(clearAction).right,
      closeTo(tester.getRect(contextBar).right, 0.1),
    );
    expect(
      find.descendant(of: clearAction, matching: find.byIcon(Icons.clear)),
      findsOneWidget,
    );
    expect(clearAction.hitTestable(), findsOneWidget);
    for (final action in secondaryActions) {
      expect(action, findsOneWidget);
      expect(tester.getSize(action).height, greaterThanOrEqualTo(48));
      expect(
        tester.getCenter(action).dy,
        closeTo(tester.getCenter(secondaryActions.first).dy, 0.1),
      );
      await tester.ensureVisible(action);
      await tester.pump();
      expect(action.hitTestable(), findsOneWidget);
    }
    expect(
      tester.getBottomLeft(typeSwitch).dy,
      lessThan(tester.getTopLeft(editor).dy),
    );
    expect(
      tester.getBottomLeft(editor).dy,
      lessThan(tester.getTopLeft(secondaryScroll).dy),
    );
    final bottomActions = find.byKey(
      const ValueKey('generation_prompt_mobile_bottom_actions'),
    );
    expect(
      find.descendant(
        of: bottomActions,
        matching: find.byIcon(Icons.casino_outlined),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: bottomActions, matching: find.byIcon(Icons.clear)),
      findsNothing,
    );
    expect(
      find.descendant(of: bottomActions, matching: find.byIcon(Icons.settings)),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });


  testWidgets('V5 节约档把负向提示词设为只读并说明原因', (tester) async {
    final storage = _TestLocalStorageService(
      defaultModel: 'nai-diffusion-5-full-medium',
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStorageServiceProvider.overrideWith((ref) => storage),
          promptTokenUsageProvider(
            PromptTokenCountTarget.positive,
          ).overrideWith(
            (ref) async => const PromptTokenUsage(usedTokens: 0, limit: 1471),
          ),
          promptTokenUsageProvider(
            PromptTokenCountTarget.negative,
          ).overrideWith(
            (ref) async => const PromptTokenUsage(usedTokens: 0, limit: 1471),
          ),
        ],
        child: const MaterialApp(
          locale: Locale('zh'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: SizedBox(
              width: 960,
              height: 420,
              child: PromptInputWidget(autoGrow: true),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final lockedLabel = find.byKey(
      const ValueKey('generation_negative_locked_label'),
    );
    expect(lockedLabel, findsNothing);
    expect(find.byType(UcPresetSelector), findsNothing);

    await tester.tap(find.byIcon(Icons.block).first);
    await tester.pump();

    final negativeInput = tester.widget<UnifiedPromptInput>(
      find.byKey(const ValueKey('generation_prompt_negative_input')),
    );
    expect(negativeInput.config.readOnly, isTrue);
    expect(lockedLabel, findsOneWidget);
    expect(find.text('节约档不发送'), findsOneWidget);
  });

  testWidgets('V5 正负面提示词均只保留通用控件', (tester) async {
    final storage = _TestLocalStorageService(
      defaultModel: 'nai-diffusion-5-curated',
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStorageServiceProvider.overrideWith((ref) => storage),
          promptTokenUsageProvider(
            PromptTokenCountTarget.positive,
          ).overrideWith(
            (ref) async => const PromptTokenUsage(usedTokens: 0, limit: 703),
          ),
          promptTokenUsageProvider(
            PromptTokenCountTarget.negative,
          ).overrideWith(
            (ref) async => const PromptTokenUsage(usedTokens: 0, limit: 703),
          ),
        ],
        child: const MaterialApp(
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: SizedBox(
              width: 960,
              height: 420,
              child: PromptInputWidget(autoGrow: true),
            ),
          ),
        ),
      ),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final promptField = find
        .descendant(
          of: find.byKey(const ValueKey('generation_prompt_positive_input')),
          matching: find.byType(TextField),
        )
        .first;
    final toggle = find.byKey(
      const ValueKey('generation_transparent_background_toggle'),
    );

    expect(toggle, findsNothing);
    final tagMode = find.byKey(const ValueKey('tag-mode-button'));
    final footer = find.byKey(const ValueKey('generation_prompt_footer'));
    final assistant = find.byKey(
      const ValueKey(
        'prompt_assistant_toolbar_${PromptHistorySessionIds.generationPrompt}',
      ),
    );
    expect(find.descendant(of: footer, matching: assistant), findsOneWidget);
    // 助手是独立组件，保持自身统一外观，不套用底栏胶囊按钮规格
    final assistantButtons = {
      for (final element
          in find
              .descendant(of: assistant, matching: find.byType(IconButton))
              .evaluate())
        element.widget,
    };
    final footerButtons = find.descendant(
      of: footer,
      matching: find.byWidgetPredicate(
        (widget) =>
            (widget is TextButton || widget is IconButton) &&
            !assistantButtons.contains(widget),
      ),
    );
    final surfaces = <Finder>[];
    for (final element in footerButtons.evaluate()) {
      final surface = find
          .descendant(
            of: find.byWidget(element.widget),
            matching: find.byType(Material),
          )
          .first;
      surfaces.add(surface);
      expect(tester.getSize(surface).height, 32);
      expect(tester.widget<Material>(surface).shape, isA<StadiumBorder>());
      expect(
        tester.getSize(find.byWidget(element.widget)).height,
        greaterThanOrEqualTo(44),
      );
    }
    expect(surfaces.length, greaterThanOrEqualTo(4));
    final hover = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await hover.addPointer(location: Offset.zero);
    for (final surface in surfaces) {
      final before = tester.getRect(surface);
      await hover.moveTo(before.center);
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.getRect(surface), before);
      expect(tester.widget<Material>(surface).shape, isA<StadiumBorder>());
    }
    await hover.removePointer();
    expect(
      tester.getTopLeft(tagMode).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(promptField).dy),
    );
    expect(
      tester.getTopLeft(tagMode).dx,
      closeTo(tester.getTopLeft(promptField).dx, 1),
    );

    final count = find.byKey(const ValueKey('generation_prompt_footer_count'));
    final collapsedAssistant = tester.getRect(assistant);
    final collapsedFooter = tester.getRect(footer);
    expect(
      collapsedAssistant.top,
      greaterThanOrEqualTo(tester.getRect(promptField).bottom),
    );
    expect(
      collapsedAssistant.right,
      closeTo(tester.getRect(count).left - 8, 0.1),
    );
    expect(
      tester.getRect(tagMode).right,
      lessThanOrEqualTo(collapsedAssistant.left),
    );
    await tester.tap(
      find.descendant(
        of: assistant,
        matching: find.byIcon(Icons.auto_awesome_rounded),
      ),
    );
    await tester.pump(const Duration(milliseconds: 160));

    expect(toggle, findsNothing);
    expect(count.hitTestable(), findsOneWidget);
    expect(tester.getRect(footer), collapsedFooter);
    expect(tester.getRect(assistant).right, collapsedAssistant.right);
    expect(tester.getRect(assistant).top, collapsedAssistant.top);
    expect(
      tester.getRect(assistant).left,
      greaterThanOrEqualTo(collapsedFooter.left),
    );
    expect(tagMode.hitTestable(), findsOneWidget);

    await tester.tap(
      find.descendant(
        of: assistant,
        matching: find.byIcon(Icons.keyboard_arrow_down_rounded),
      ),
    );
    await tester.pump(const Duration(milliseconds: 160));

    await tester.tap(find.byIcon(Icons.block).first);
    await tester.pump();

    expect(
      find.byKey(const ValueKey('generation_prompt_negative_input')),
      findsOneWidget,
    );
    expect(toggle, findsNothing);
  });

  testWidgets('320 宽桌面侧栏可滚动到全部提示词入口且助手贴近计数', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            localStorageServiceProvider.overrideWith(
              (ref) => _TestLocalStorageService(
                defaultModel: 'nai-diffusion-5-curated',
              ),
            ),
            promptTokenUsageProvider(
              PromptTokenCountTarget.positive,
            ).overrideWith(
              (ref) async => const PromptTokenUsage(usedTokens: 12, limit: 703),
            ),
            promptTokenUsageProvider(
              PromptTokenCountTarget.negative,
            ).overrideWith(
              (ref) async => const PromptTokenUsage(usedTokens: 0, limit: 703),
            ),
          ],
          child: const MaterialApp(
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 320,
                  height: 420,
                  child: PromptInputWidget(autoGrow: true),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final responsiveToolbar = find.byKey(
        const ValueKey('generation_prompt_mobile_toolbar'),
      );
      final typeSwitch = find.byKey(
        const ValueKey('generation_prompt_type_switch'),
      );
      final secondary = find.byKey(
        const ValueKey('generation_prompt_mobile_secondary_row'),
      );
      final footer = find.byKey(const ValueKey('generation_prompt_footer'));
      final count = find.byKey(
        const ValueKey('generation_prompt_footer_count'),
      );
      final assistant = find.byKey(
        const ValueKey(
          'prompt_assistant_toolbar_${PromptHistorySessionIds.generationPrompt}',
        ),
      );
      expect(tester.getSize(responsiveToolbar).width, 320);
      expect(typeSwitch, findsOneWidget);
      expect(secondary, findsOneWidget);
      expect(find.descendant(of: footer, matching: assistant), findsOneWidget);
      expect(
        tester.getRect(assistant).right,
        closeTo(tester.getRect(count).left - 8, 0.1),
      );

      for (final key in const ['generation_prompt_mobile_fixed_tags_action']) {
        final action = find.byKey(ValueKey(key));
        expect(action, findsOneWidget);
        expect(action.hitTestable(), findsOneWidget);
        expect(
          tester.getRect(action).right,
          lessThanOrEqualTo(tester.getRect(responsiveToolbar).right),
        );
      }
      expect(
        find.byKey(const ValueKey('generation_prompt_mobile_character_action')),
        findsNothing,
      );
      final bottomActions = find.byKey(
        const ValueKey('generation_prompt_bottom_actions'),
      );
      expect(bottomActions, findsOneWidget);
      expect(
        find.descendant(of: footer, matching: bottomActions),
        findsOneWidget,
      );

      await tester.tap(
        find.descendant(of: typeSwitch, matching: find.byIcon(Icons.block)),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('generation_prompt_negative_input')),
        findsOneWidget,
      );
      expect(
        tester
            .getRect(
              find.byKey(
                const ValueKey(
                  'prompt_assistant_toolbar_${PromptHistorySessionIds.generationNegative}',
                ),
              ),
            )
            .right,
        closeTo(tester.getRect(count).left - 8, 0.1),
      );

      final settings = find.widgetWithIcon(IconButton, Icons.settings);
      expect(settings, findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(
            const ValueKey('generation_prompt_footer_actions_scroll'),
          ),
          matching: settings,
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('450 宽无全屏按钮时顶栏保留文字并保持单行', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            localStorageServiceProvider.overrideWith(
              (ref) => _TestLocalStorageService(),
            ),
            promptTokenUsageProvider(
              PromptTokenCountTarget.positive,
            ).overrideWith(
              (ref) async => const PromptTokenUsage(usedTokens: 0, limit: 703),
            ),
            promptTokenUsageProvider(
              PromptTokenCountTarget.negative,
            ).overrideWith(
              (ref) async => const PromptTokenUsage(usedTokens: 0, limit: 703),
            ),
          ],
          child: const MaterialApp(
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 450,
                  height: 420,
                  child: PromptInputWidget(
                    autoGrow: true,
                    showMaximizeButton: false,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final toolbar = find.byKey(
        const ValueKey('generation_prompt_compact_single_row'),
      );
      final typeSwitch = find.byKey(
        const ValueKey('generation_prompt_type_switch'),
      );
      expect(toolbar, findsOneWidget);
      expect(tester.getSize(toolbar).width, 450);
      expect(tester.getRect(typeSwitch).right, lessThanOrEqualTo(450));
      expect(
        tester.widget<FixedTagsButton>(find.byType(FixedTagsButton)).iconOnly,
        isFalse,
      );
      expect(find.byType(QualityTagsSelector), findsNothing);
      final bottomActions = find.byKey(
        const ValueKey('generation_prompt_bottom_actions'),
      );
      expect(bottomActions, findsOneWidget);
      expect(find.widgetWithIcon(IconButton, Icons.fullscreen), findsNothing);
      for (final icon in const [
        Icons.casino_outlined,
        Icons.clear,
        Icons.settings,
      ]) {
        expect(
          find.descendant(of: toolbar, matching: find.byIcon(icon)),
          findsNothing,
        );
        expect(
          find.descendant(of: bottomActions, matching: find.byIcon(icon)),
          findsOneWidget,
        );
      }
      expect(
        find.byKey(const ValueKey('generation_prompt_mobile_character_action')),
        findsNothing,
      );
      final positiveMode = find.byKey(
        const ValueKey('generation_prompt_positive_mode'),
      );
      final negativeMode = find.byKey(
        const ValueKey('generation_prompt_negative_mode'),
      );
      expect(tester.getSize(find.text('Prompt')).width, greaterThan(10));
      expect(
        tester.getSize(find.text('Undesired Content')).width,
        greaterThan(10),
      );
      expect(
        find.descendant(of: positiveMode, matching: find.text('0')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: negativeMode, matching: find.text('0')),
        findsOneWidget,
      );

      await tester.enterText(
        find.byKey(const ValueKey('generation_prompt_positive_input')),
        '1girl, blue hair',
      );
      await tester.pump();
      expect(
        find.descendant(of: positiveMode, matching: find.text('2')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('520 宽桌面顶栏与底栏均保持单行', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            localStorageServiceProvider.overrideWith(
              (ref) => _TestLocalStorageService(),
            ),
            promptTokenUsageProvider(
              PromptTokenCountTarget.positive,
            ).overrideWith(
              (ref) async => const PromptTokenUsage(usedTokens: 0, limit: 703),
            ),
            promptTokenUsageProvider(
              PromptTokenCountTarget.negative,
            ).overrideWith(
              (ref) async => const PromptTokenUsage(usedTokens: 0, limit: 703),
            ),
          ],
          child: const MaterialApp(
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 520,
                  height: 420,
                  child: PromptInputWidget(autoGrow: true),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final toolbar = find.byKey(
        const ValueKey('generation_prompt_compact_single_row'),
      );
      final footer = find.byKey(const ValueKey('generation_prompt_footer'));
      final bottomActions = find.byKey(
        const ValueKey('generation_prompt_bottom_actions'),
      );
      expect(toolbar, findsOneWidget);
      expect(tester.getSize(toolbar).height, 48);
      expect(
        tester.widget<FixedTagsButton>(find.byType(FixedTagsButton)).iconOnly,
        isFalse,
      );
      expect(find.byType(QualityTagsSelector), findsNothing);
      expect(find.byType(UcPresetSelector), findsNothing);
      final typeSwitch = find.byKey(
        const ValueKey('generation_prompt_type_switch'),
      );
      final compactActions = find.byKey(
        const ValueKey('generation_prompt_compact_single_row_actions'),
      );
      expect(
        tester.getRect(typeSwitch).right,
        closeTo(tester.getRect(compactActions).left - 4, 0.1),
      );
      expect(
        tester.getRect(compactActions).right,
        closeTo(tester.getRect(toolbar).right, 0.1),
      );
      for (final control in <Finder>[
        find.byType(FixedTagsButton),
        find.widgetWithIcon(IconButton, Icons.fullscreen),
      ]) {
        expect(
          tester.getRect(control).right,
          lessThanOrEqualTo(tester.getRect(toolbar).right),
          reason: '$control must stay inside the compact toolbar',
        );
      }
      expect(
        find.descendant(of: footer, matching: bottomActions),
        findsOneWidget,
      );
      expect(
        find.widgetWithIcon(IconButton, Icons.settings).hitTestable(),
        findsOneWidget,
      );
      expect(
        tester.getRect(bottomActions).bottom,
        lessThanOrEqualTo(tester.getRect(footer).bottom),
      );
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('手机提示词助手停靠在底栏计数左侧且展开不改变文本布局', (tester) async {
    PlatformCapabilities.debugOverride = PlatformCapabilities.forPlatform(
      TargetPlatform.android,
    );
    addTearDown(() => PlatformCapabilities.debugOverride = null);

    final storage = _TestLocalStorageService(
      defaultModel: 'nai-diffusion-5-curated',
      lastPrompt: List.filled(24, 'long_prompt_tag').join(', '),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStorageServiceProvider.overrideWith((ref) => storage),
          promptTokenUsageProvider(
            PromptTokenCountTarget.positive,
          ).overrideWith(
            (ref) async => const PromptTokenUsage(usedTokens: 259, limit: 1471),
          ),
          promptTokenUsageProvider(
            PromptTokenCountTarget.negative,
          ).overrideWith(
            (ref) async => const PromptTokenUsage(usedTokens: 0, limit: 1471),
          ),
        ],
        child: const MaterialApp(
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: InteractionPolicyScope(
              initialPolicy: InteractionPolicy(
                modality: InteractionModality.touch,
                touchAvailable: true,
                precisePointerAvailable: false,
              ),
              child: SizedBox(
                width: 320,
                height: 420,
                child: PromptInputWidget(isMaximized: true),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final input = find.byKey(
      const ValueKey('generation_prompt_positive_input'),
    );
    final narrowToolbarActions = [
      find.byKey(const ValueKey('generation_prompt_mobile_fixed_tags_action')),
    ];
    for (final action in narrowToolbarActions) {
      expect(action, findsOneWidget);
      expect(tester.getSize(action).height, 48);
      await tester.ensureVisible(action);
      await tester.pump();
      expect(action.hitTestable(), findsOneWidget);
    }
    final transparent = find.byKey(
      const ValueKey('generation_transparent_background_toggle'),
    );
    final footer = find.byKey(const ValueKey('generation_prompt_footer'));
    final count = find.byKey(const ValueKey('generation_prompt_footer_count'));
    final assistant = find.byKey(
      const ValueKey(
        'prompt_assistant_toolbar_${PromptHistorySessionIds.generationPrompt}',
      ),
    );
    final toolbar = find.byKey(
      const ValueKey(
        'prompt_assistant_toolbar_${PromptHistorySessionIds.generationPrompt}',
      ),
    );
    final textField = tester.widget<TextField>(
      find.descendant(of: input, matching: find.byType(TextField)).first,
    );

    final inputRect = tester.getRect(input);

    expect(transparent, findsNothing);
    expect(count, findsOneWidget);
    expect(find.text('259 / 1471'), findsOneWidget);
    expect(
      find.descendant(
        of: assistant,
        matching: find.byIcon(Icons.auto_awesome_rounded),
      ),
      findsOneWidget,
    );
    expect(find.descendant(of: footer, matching: assistant), findsOneWidget);
    expect(textField.decoration?.contentPadding, const EdgeInsets.all(12));
    expect(
      find.descendant(
        of: footer,
        matching: find.byKey(const ValueKey('tag-mode-button')),
      ),
      findsOneWidget,
    );
    expect(tester.getRect(count).top, greaterThanOrEqualTo(inputRect.bottom));
    final collapsedRect = tester.getRect(assistant);
    expect(collapsedRect.top, greaterThanOrEqualTo(inputRect.bottom));
    expect(collapsedRect.right, closeTo(tester.getRect(count).left - 8, 0.1));
    expect(collapsedRect.center.dy, closeTo(tester.getCenter(count).dy, 0.5));
    expect(tester.getSize(toolbar), const Size(48, 48));
    final actionScroll = find.byKey(
      const ValueKey('generation_prompt_footer_actions_scroll'),
    );
    expect(actionScroll, findsOneWidget);
    expect(
      tester.getRect(actionScroll).right,
      lessThanOrEqualTo(collapsedRect.left),
    );
    final collapsedFooterHeight = tester.getSize(footer).height;

    await tester.tap(
      find.descendant(
        of: assistant,
        matching: find.byIcon(Icons.auto_awesome_rounded),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 160));

    expect(count.hitTestable(), findsOneWidget);
    expect(find.text('259 / 1471'), findsOneWidget);
    expect(
      find.descendant(
        of: assistant,
        matching: find.byIcon(Icons.auto_awesome_rounded),
      ),
      findsNothing,
    );
    expect(tester.getRect(input), inputRect);
    expect(tester.getSize(footer).height, collapsedFooterHeight);
    final expandedRect = tester.getRect(assistant);
    expect(expandedRect.right, closeTo(collapsedRect.right, 0.1));
    expect(expandedRect.top, closeTo(collapsedRect.top, 0.1));
    expect(
      expandedRect.left,
      greaterThanOrEqualTo(tester.getRect(footer).left),
    );
    for (final icon in [
      Icons.translate,
      Icons.auto_fix_high,
      Icons.tune_rounded,
      Icons.manage_accounts_rounded,
      Icons.more_horiz,
      Icons.keyboard_arrow_down_rounded,
    ]) {
      final action = find.widgetWithIcon(IconButton, icon);
      expect(action, findsOneWidget);
      expect(tester.getSize(action), const Size(48, 48));
      await tester.ensureVisible(action);
      await tester.pump();
      expect(action.hitTestable(), findsOneWidget);
      expect(
        tester.getRect(action).top,
        greaterThanOrEqualTo(inputRect.bottom),
      );
      expect(
        tester.getRect(action).left,
        greaterThanOrEqualTo(expandedRect.left - 0.1),
      );
      expect(
        tester.getRect(action).right,
        lessThanOrEqualTo(expandedRect.right + 0.1),
      );
    }
    expect(
      tester
          .getRect(
            find.widgetWithIcon(IconButton, Icons.keyboard_arrow_down_rounded),
          )
          .right,
      closeTo(collapsedRect.right, 0.1),
    );

    await tester.tap(
      find.descendant(
        of: assistant,
        matching: find.byIcon(Icons.keyboard_arrow_down_rounded),
      ),
    );
    await tester.pump(const Duration(milliseconds: 160));
    expect(count, findsOneWidget);
    expect(find.text('259 / 1471'), findsOneWidget);
    expect(
      find.descendant(
        of: assistant,
        matching: find.byIcon(Icons.auto_awesome_rounded),
      ),
      findsOneWidget,
    );
    expect(tester.getRect(assistant), collapsedRect);
    expect(tester.getSize(footer).height, collapsedFooterHeight);
    expect(transparent, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('编辑器返回只关闭清空确认，确认后才清空', (tester) async {
    var clears = 0;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: PromptEditorToolbar(
            config: PromptEditorToolbarConfig.compactMode,
            onClearPressed: () => clears++,
          ),
        ),
      ),
    );
    final l10n = lookupAppLocalizations(const Locale('en'));
    final trigger = find.byTooltip(l10n.toolbar_clear);
    final confirmation = find.text(l10n.toolbar_confirmClear);

    await tester.tap(trigger);
    await tester.pumpAndSettle();
    expect(confirmation, findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(confirmation, findsNothing);
    expect(trigger, findsOneWidget);
    expect(clears, 0);

    await tester.tap(trigger);
    await tester.pumpAndSettle();
    await tester.tap(confirmation);
    await tester.pumpAndSettle();
    expect(clears, 1);
  });

  testWidgets('Ctrl+F 搜索选中命中且编辑提示词不重置光标', (tester) async {
    const prompt = 'alpha, beta, Alpha';
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            localStorageServiceProvider.overrideWith((ref) {
              return _TestLocalStorageService();
            }),
            promptTokenUsageProvider(
              PromptTokenCountTarget.positive,
            ).overrideWith(
              (ref) async => const PromptTokenUsage(usedTokens: 0, limit: 512),
            ),
            promptTokenUsageProvider(
              PromptTokenCountTarget.negative,
            ).overrideWith(
              (ref) async => const PromptTokenUsage(usedTokens: 0, limit: 512),
            ),
          ],
          child: const MaterialApp(
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: Scaffold(
              body: SizedBox(
                width: 960,
                height: 420,
                child: PromptInputWidget(),
              ),
            ),
          ),
        ),
      );

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final promptField = find
          .descendant(
            of: find.byKey(const ValueKey('generation_prompt_positive_input')),
            matching: find.byType(TextField),
          )
          .first;

      await tester.tap(promptField);
      await tester.enterText(promptField, prompt);
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      final searchField = find.byKey(
        const ValueKey('prompt_input_search_field'),
      );
      expect(searchField, findsOneWidget);
      final promptTextField = find.byWidgetPredicate(
        (widget) => widget is TextField && widget.controller?.text == prompt,
      );
      expect(promptTextField, findsOneWidget);
      expect(
        tester.getBottomLeft(searchField).dy,
        lessThanOrEqualTo(tester.getTopLeft(promptTextField).dy),
      );

      await tester.enterText(searchField, 'alpha');
      await tester.pump();

      expect(find.text('1 / 2'), findsOneWidget);

      final promptEditable = tester
          .widgetList<EditableText>(find.byType(EditableText))
          .singleWhere((editable) => editable.controller.text == prompt);
      expect(
        promptEditable.controller.selection,
        const TextSelection(baseOffset: 0, extentOffset: 5),
      );

      final promptController = promptEditable.controller;
      final activePromptField = find.byWidgetPredicate(
        (widget) =>
            widget is TextField &&
            identical(widget.controller, promptController),
      );
      await tester.tap(activePromptField);
      await tester.pump();

      const editedPrompt = '$prompt!';
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: editedPrompt,
          selection: TextSelection.collapsed(offset: editedPrompt.length),
        ),
      );
      await tester.pump();

      expect(promptController.text, editedPrompt);
      expect(
        promptController.selection,
        const TextSelection.collapsed(offset: editedPrompt.length),
      );
      expect(find.text('1 / 2'), findsOneWidget);
      final l10n = AppLocalizations.of(tester.element(searchField))!;
      await tester.tap(
        find.descendant(
          of: searchField,
          matching: find.byTooltip(l10n.common_clear),
        ),
      );
      await tester.pump();
      final searchEditable = tester.widget<EditableText>(
        find.descendant(of: searchField, matching: find.byType(EditableText)),
      );
      expect(searchEditable.controller.text, isEmpty);
      expect(searchEditable.focusNode.hasFocus, isTrue);
      expect(find.text('0 / 0'), findsOneWidget);
      expect(promptController.text, editedPrompt);
      await tester.pump(const Duration(milliseconds: 250));
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('Ctrl+H 展开替换栏并支持替换当前与全部替换', (tester) async {
    const prompt = 'alpha, beta, Alpha';
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            localStorageServiceProvider.overrideWith((ref) {
              return _TestLocalStorageService();
            }),
            promptTokenUsageProvider(
              PromptTokenCountTarget.positive,
            ).overrideWith(
              (ref) async => const PromptTokenUsage(usedTokens: 0, limit: 512),
            ),
            promptTokenUsageProvider(
              PromptTokenCountTarget.negative,
            ).overrideWith(
              (ref) async => const PromptTokenUsage(usedTokens: 0, limit: 512),
            ),
          ],
          child: const MaterialApp(
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: Scaffold(
              body: SizedBox(
                width: 960,
                height: 420,
                child: PromptInputWidget(),
              ),
            ),
          ),
        ),
      );

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final promptField = find
          .descendant(
            of: find.byKey(const ValueKey('generation_prompt_positive_input')),
            matching: find.byType(TextField),
          )
          .first;

      await tester.tap(promptField);
      await tester.enterText(promptField, prompt);
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyH);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      final searchField = find.byKey(
        const ValueKey('prompt_input_search_field'),
      );
      final replaceField = find.byKey(
        const ValueKey('prompt_input_replace_field'),
      );
      expect(searchField, findsOneWidget);
      expect(replaceField, findsOneWidget);

      await tester.enterText(searchField, 'alpha');
      await tester.pump();
      await tester.enterText(replaceField, 'omega');
      await tester.pump();

      // 大小写不敏感搜索：alpha 与 Alpha 都应命中。
      expect(find.text('1 / 2'), findsOneWidget);

      final promptController = tester
          .widgetList<EditableText>(find.byType(EditableText))
          .singleWhere((editable) => editable.controller.text == prompt)
          .controller;

      // 替换当前命中后应跳到后一处命中。
      await tester.tap(
        find.byKey(const ValueKey('prompt_input_replace_current')),
      );
      await tester.pump();
      expect(promptController.text, 'omega, beta, Alpha');
      expect(
        promptController.selection,
        const TextSelection(baseOffset: 13, extentOffset: 18),
      );

      // 全部替换应把剩余命中一次改完。
      await tester.tap(find.byKey(const ValueKey('prompt_input_replace_all')));
      await tester.pump();
      expect(promptController.text, 'omega, beta, omega');

      // 替换栏可折叠。
      await tester.tap(
        find.byKey(const ValueKey('prompt_input_replace_toggle')),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('prompt_input_replace_field')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('prompt_input_search_field')),
        findsOneWidget,
      );

      // 全部替换的 toast 有 3 秒延迟 + 退场动画，需要等它彻底移除；
      // 输入框光标闪烁是周期定时器，这里不能用 pumpAndSettle。
      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('shared prompt input reads the disabled wheel setting', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStorageServiceProvider.overrideWith(
            (ref) => _TestLocalStorageService(enablePromptWeightScroll: false),
          ),
          promptTokenUsageProvider(
            PromptTokenCountTarget.positive,
          ).overrideWith(
            (ref) async => const PromptTokenUsage(usedTokens: 0, limit: 512),
          ),
          promptTokenUsageProvider(
            PromptTokenCountTarget.negative,
          ).overrideWith(
            (ref) async => const PromptTokenUsage(usedTokens: 0, limit: 512),
          ),
        ],
        child: const MaterialApp(
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: SizedBox(width: 960, height: 420, child: PromptInputWidget()),
          ),
        ),
      ),
    );
    await tester.pump();

    final wrappers = find.byType(WeightAdjustToolbarWrapper);
    expect(wrappers, findsWidgets);
    for (final wrapper in tester.widgetList<WeightAdjustToolbarWrapper>(
      wrappers,
    )) {
      expect(wrapper.enableWheelAdjustment, isFalse);
    }
    final fields = find.descendant(
      of: wrappers,
      matching: find.byType(ThemedInput),
    );
    expect(fields, findsWidgets);
    for (final input in tester.widgetList<ThemedInput>(fields)) {
      expect(input.scrollPhysics, isNull);
    }
  });

  testWidgets('自动补全关闭时权重工具栏的改动进入生成参数', (tester) async {
    const prompt = 'alpha, beta, gamma';
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStorageServiceProvider.overrideWith(
            (ref) =>
                _TestLocalStorageService()
                  ..values[StorageKeys.enableAutocomplete] = false,
          ),
          promptTokenUsageProvider(
            PromptTokenCountTarget.positive,
          ).overrideWith(
            (ref) async => const PromptTokenUsage(usedTokens: 0, limit: 512),
          ),
          promptTokenUsageProvider(
            PromptTokenCountTarget.negative,
          ).overrideWith(
            (ref) async => const PromptTokenUsage(usedTokens: 0, limit: 512),
          ),
        ],
        child: const MaterialApp(
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: SizedBox(width: 960, height: 420, child: PromptInputWidget()),
          ),
        ),
      ),
    );
    await tester.pump();

    final promptField = find
        .descendant(
          of: find.byKey(const ValueKey('generation_prompt_positive_input')),
          matching: find.byType(TextField),
        )
        .first;
    await tester.tap(promptField);
    await tester.enterText(promptField, prompt);
    await tester.pump();
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: prompt,
        selection: TextSelection(baseOffset: 7, extentOffset: 11),
      ),
    );
    await tester.pump();
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('weight_adjust_toolbar_surface')),
        matching: find.byIcon(Icons.add),
      ),
    );
    await tester.pump();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(PromptInputWidget)),
    );
    expect(
      container.read(generationParamsNotifierProvider).prompt,
      'alpha, 1.05::beta::, gamma',
    );
  });

  for (final fitContent in [false, true]) {
    for (final width in [320.0, 600.0, 840.0, 1180.0, 1600.0]) {
      for (final scale in [1.0, 3.0]) {
        testWidgets(
          'prompt assistant floats without reserving space ($fitContent, $width, $scale)',
          (tester) async {
            const sessionId = 'assistant_overlay_test';
            final controller = TextEditingController(
              text: List.filled(12, 'long prompt tag').join(', '),
            );
            addTearDown(controller.dispose);
            debugDefaultTargetPlatformOverride = TargetPlatform.windows;
            await tester.binding.setSurfaceSize(Size(width, 600));
            addTearDown(() => tester.binding.setSurfaceSize(null));

            try {
              await tester.pumpWidget(
                ProviderScope(
                  overrides: [
                    localStorageServiceProvider.overrideWith(
                      (ref) => _TestLocalStorageService(),
                    ),
                  ],
                  child: MaterialApp(
                    builder: (context, child) => MediaQuery(
                      data: MediaQuery.of(
                        context,
                      ).copyWith(textScaler: TextScaler.linear(scale)),
                      child: child!,
                    ),
                    supportedLocales: AppLocalizations.supportedLocales,
                    localizationsDelegates:
                        AppLocalizations.localizationsDelegates,
                    home: Scaffold(
                      body: SizedBox(
                        width: width,
                        height: fitContent ? null : 240,
                        child: UnifiedPromptInput(
                          controller: controller,
                          sessionId: sessionId,
                          config: const UnifiedPromptConfig(
                            enableAutocomplete: false,
                            enableSyntaxHighlight: false,
                          ),
                          decoration: const InputDecoration(
                            contentPadding: EdgeInsets.all(12),
                          ),
                          maxLines: null,
                          fitContent: fitContent,
                          expands: !fitContent,
                        ),
                      ),
                    ),
                  ),
                ),
              );

              final container = ProviderScope.containerOf(
                tester.element(find.byType(UnifiedPromptInput)),
              );
              await tester.pump();
              final editorRect = tester.getRect(find.byType(EditableText));
              final inputRect = tester.getRect(find.byType(UnifiedPromptInput));
              final toolbar = find.byKey(
                const ValueKey<String>('prompt_assistant_toolbar_$sessionId'),
              );
              for (final expanded in [false, true, false]) {
                container
                    .read(promptAssistantStateProvider.notifier)
                    .setExpanded(sessionId, expanded);
                await tester.pumpAndSettle();
                final textField = tester.widget<TextField>(
                  find.byType(TextField),
                );
                expect(
                  textField.decoration!.contentPadding,
                  const EdgeInsets.all(12),
                );
                expect(tester.getRect(find.byType(EditableText)), editorRect);
                expect(
                  tester.getRect(find.byType(UnifiedPromptInput)),
                  inputRect,
                );
                expect(toolbar, findsOneWidget);
                final toolbarRect = tester.getRect(toolbar);
                expect(toolbarRect.left, greaterThanOrEqualTo(inputRect.left));
                expect(toolbarRect.right, lessThanOrEqualTo(inputRect.right));
                expect(toolbarRect.bottom, lessThanOrEqualTo(inputRect.bottom));
                expect(tester.takeException(), isNull);
              }
            } finally {
              debugDefaultTargetPlatformOverride = null;
            }
          },
        );
      }
    }
  }
}

class _ResponsivePromptHarness extends StatefulWidget {
  const _ResponsivePromptHarness({super.key});

  @override
  State<_ResponsivePromptHarness> createState() =>
      _ResponsivePromptHarnessState();
}

class _ResponsivePromptHarnessState extends State<_ResponsivePromptHarness> {
  final _promptKey = GlobalKey();
  var _compact = false;

  void toggleLayout() => setState(() => _compact = !_compact);

  @override
  Widget build(BuildContext context) => Column(
    children: [
      TextButton(
        key: const ValueKey('toggle-responsive-prompt'),
        onPressed: toggleLayout,
        child: const Text('toggle'),
      ),
      Expanded(
        child: Container(
          key: const ValueKey('responsive-prompt-host'),
          alignment: Alignment.topCenter,
          padding: EdgeInsets.all(_compact ? 8 : 0),
          child: PromptInputWidget(key: _promptKey, compact: _compact),
        ),
      ),
    ],
  );
}

class _TestLocalStorageService extends MemoryLocalStorage {
  _TestLocalStorageService({
    this.enablePromptWeightScroll = true,
    this.defaultModel = 'nai-diffusion-4-5-full',
    this.lastPrompt = '',
  });

  final bool enablePromptWeightScroll;
  final String defaultModel;
  final String lastPrompt;
  bool? savedTransparentBackground;

  @override
  bool getEnablePromptWeightScroll() => enablePromptWeightScroll;

  @override
  bool getEnableAutocomplete() => false;

  @override
  bool getAutoFormatPrompt() => false;

  @override
  bool getHighlightEmphasis() => false;

  @override
  bool getSdSyntaxAutoConvert() => false;

  @override
  bool getEnableCooccurrenceRecommendation() => false;

  @override
  String getLastPrompt() => lastPrompt;

  @override
  Future<void> setLastPrompt(String prompt) async {}

  @override
  String getLastNegativePrompt() => '';

  @override
  Future<void> setLastNegativePrompt(String prompt) async {}

  @override
  String getDefaultModel() => defaultModel;

  @override
  bool getLastTransparentBackground() => false;

  @override
  Future<void> setLastTransparentBackground(bool value) async {
    savedTransparentBackground = value;
  }

  @override
  String getDefaultSampler() => 'k_euler_ancestral';

  @override
  int getDefaultSteps() => 28;

  @override
  double getDefaultScale() => 5.0;

  @override
  int getDefaultWidth() => 832;

  @override
  int getDefaultHeight() => 1216;

  @override
  bool getLastSmea() => false;

  @override
  bool getLastSmeaDyn() => false;

  @override
  double getLastCfgRescale() => 0.0;

  @override
  String getLastNoiseSchedule() => 'native';

  @override
  bool getSeedLocked() => false;

  @override
  int? getLockedSeedValue() => null;
}

