import 'dart:convert';
import 'package:nai_launcher/features/artwork/studio_library.dart';
import 'package:nai_launcher/features/agent/agent_chat/providers/agent_chat_notifier.dart';
import 'package:nai_launcher/core/platform/platform_capabilities.dart';
import 'package:nai_launcher/shared/adaptive/interaction_policy.dart';
import 'package:nai_launcher/features/generation/screens/generation/generation_screen.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nai_launcher/core/constants/storage_keys.dart';
import 'package:nai_launcher/features/prompt/services/prompt_token_counter_service.dart';
import 'package:nai_launcher/features/settings/shortcuts/shortcut_config.dart';
import 'package:nai_launcher/core/storage/local_storage_service.dart';
import 'package:nai_launcher/features/character/data/models/character/character_prompt.dart';
import 'package:nai_launcher/features/generation/data/datasources/remote/local_image_api.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';
import 'package:nai_launcher/features/artwork/screens/generation/studio_editor.dart';
import 'package:nai_launcher/features/prompt/prompt_assistant/widgets/prompt_assistant_overlay.dart';
import 'package:nai_launcher/features/character/providers/character_prompt_provider.dart';
import 'package:nai_launcher/features/generation/providers/generation/image_workflow_controller.dart';
import 'package:nai_launcher/features/generation/providers/generation/local_generation_controller.dart';
import 'package:nai_launcher/features/generation/providers/image_generation_provider.dart';
import 'package:nai_launcher/features/prompt/providers/prompt_token_counter_provider.dart';
import 'package:nai_launcher/features/queue/providers/queue_execution_provider.dart';
import 'package:nai_launcher/features/settings/providers/shortcuts_provider.dart';
import 'package:nai_launcher/features/generation/screens/generation/mobile_generation_controller.dart';
import 'package:nai_launcher/features/generation/screens/generation/mobile_generation_view_data.dart';
import 'package:nai_launcher/features/generation/screens/generation/mobile_generation_workspace.dart';
import 'package:nai_launcher/features/artwork/screens/generation/studio_dock.dart';
import 'package:nai_launcher/features/model_catalog/model_selection.dart';
import 'package:nai_launcher/features/generation/screens/generation/widgets/image_preview.dart';
import 'package:nai_launcher/features/generation/screens/generation/widgets/preview_info_bar.dart';
import 'package:nai_launcher/features/prompt/screens/generation/widgets/prompt_input.dart';
import 'package:nai_launcher/features/prompt/screens/generation/widgets/prompt_input_controller.dart';

import '../../../helpers/memory_local_storage.dart';

void main() {
  for (final scale in [1.0, 3.0]) {
    testWidgets('竖排在 ${scale}x 按操作区高度分配空间，取消留在生成原位', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final prompt = PromptInputController(
        prompt: 'landscape',
        negativePrompt: '',
      );
      final maximized = ValueNotifier(false);
      addTearDown(prompt.dispose);
      addTearDown(maximized.dispose);
      final preview = find.byType(ImagePreviewWidget, skipOffstage: false);
      final launcher = find.byType(StudioDock);
      final submit = find.byKey(const ValueKey('studio-generate'));
      final idleRects = <double, Rect>{};
      final progress = find.byType(
        MobileGenerationProgressBar,
        skipOffstage: false,
      );
      for (final generating in [false, true]) {
        await tester.binding.setSurfaceSize(const Size(360, 160));
        await tester.pumpWidget(
          _workspace(
            prompt: prompt,
            maximized: maximized,
            generating: generating,
          ),
        );
        await tester.pump();
        final minimum = tester.getSize(preview).height;
        expect(
          minimum,
          greaterThanOrEqualTo(
            96 + 24 + PreviewInfoBar.heightFor(tester.element(preview)),
          ),
        );
        final footerHeight = tester.getSize(launcher).height + 20;
        expect(progress, generating ? findsOneWidget : findsNothing);
        for (final spare in [4.0, -4.0]) {
          final height = minimum + footerHeight + spare;
          await tester.binding.setSurfaceSize(Size(360, height));
          await tester.pump();
          expect(
            tester.getSize(preview).height,
            closeTo(minimum + (spare > 0 ? spare : 0), 0.01),
          );
          expect(tester.getBottomLeft(launcher).dy, closeTo(height - 12, 0.01));
          if (generating) {
            expect(tester.getRect(submit), idleRects[spare]);
            expect(
              find.descendant(of: submit, matching: find.text('取消')),
              findsOneWidget,
            );
            expect(
              tester.getTopLeft(progress).dy,
              greaterThanOrEqualTo(tester.getBottomLeft(submit).dy),
            );
            expect(
              tester.getBottomLeft(progress).dy,
              lessThanOrEqualTo(tester.getBottomLeft(launcher).dy),
            );
          } else {
            idleRects[spare] = tester.getRect(submit);
          }
          expect(tester.takeException(), isNull);
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('横竖屏复用同一画布提示词编辑器，收起时保留输入', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 820));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final prompt = PromptInputController(prompt: '', negativePrompt: '');
    addTearDown(prompt.dispose);
    final maximized = ValueNotifier(false);
    addTearDown(maximized.dispose);
    await tester.pumpWidget(_workspace(prompt: prompt, maximized: maximized));
    await tester.pump();
    final input = find.byType(StudioEditor);
    final state = tester.state(input);
    final container = ProviderScope.containerOf(tester.element(input));
    container
        .read(generationParamsNotifierProvider.notifier)
        .updatePrompt('retained prompt');
    for (final size in [const Size(800, 360), const Size(390, 820)]) {
      await tester.binding.setSurfaceSize(size);
      await tester.pumpAndSettle();
      expect(find.byType(PromptInputWidget, skipOffstage: false), findsNothing);
      expect(find.byType(StudioDock), findsOneWidget);
      expect(tester.state(input), same(state));
      maximized.value = true;
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('generation-studio-panel')),
        findsOneWidget,
      );
      expect(
        container.read(generationParamsNotifierProvider).prompt,
        'retained prompt',
      );
      maximized.value = false;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('画布输入框在键盘反复开合时保持焦点和中文编辑状态', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(660, 900);
    addTearDown(tester.view.reset);
    PlatformCapabilities.debugOverride = PlatformCapabilities.forPlatform(
      TargetPlatform.android,
    );
    addTearDown(() => PlatformCapabilities.debugOverride = null);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
          shortcutConfigNotifierProvider.overrideWith(_DefaultShortcuts.new),
          agentChatNotifierProvider.overrideWith(_WorkspaceChat.new),
          characterPromptNotifierProvider.overrideWith(_EmptyCharacters.new),
          imageGenerationNotifierProvider.overrideWith(_IdleGeneration.new),
          queueExecutionNotifierProvider.overrideWith(_IdleQueue.new),
        ],
        child: const MaterialApp(
          locale: Locale('zh'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: InteractionPolicyScope(
            initialPolicy: InteractionPolicy.touchFirst,
            child: Scaffold(body: GenerationScreen()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final pc = ProviderScope.containerOf(
      tester.element(find.byType(GenerationScreen)),
    ).read(localGenerationProvider);
    expect(pc.restoringConnection, isFalse);
    expect(find.byType(MobileGenerationProgressBar), findsNothing);
    await tester.tap(find.byKey(const ValueKey('canvas-instruction')));
    await tester.pumpAndSettle();
    final field = find.descendant(
      of: find.byKey(const ValueKey('agent-chat-input')),
      matching: find.byType(EditableText),
    );
    await tester.tap(field);
    await tester.pump();
    final editor = tester.state<EditableTextState>(field);
    const value = TextEditingValue(
      text: '浅蓝色',
      selection: TextSelection.collapsed(offset: 3),
      composing: TextRange(start: 0, end: 3),
    );
    tester.testTextInput.updateEditingValue(value);
    for (final inset in [400.0, 0.0, 400.0]) {
      final before = editor.widget.controller.value;
      tester.view.viewInsets = FakeViewPadding(bottom: inset);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('generation-agent-sheet')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('studio-generate')), findsNothing);
      expect(tester.state<EditableTextState>(field), same(editor));
      expect(editor.widget.focusNode.hasFocus, isTrue);
      expect(editor.widget.controller.value, before);
      expect(before.text, value.text);
      expect(before.selection.extentOffset, 3);
      expect(before.composing, value.composing);
      if (inset == 0) await tester.tap(field);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('参考图仅用于支持的电脑模型，移除后恢复文生图尺寸', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final prompt = PromptInputController(prompt: 'lake', negativePrompt: '');
    final maximized = ValueNotifier(false);
    addTearDown(prompt.dispose);
    addTearDown(maximized.dispose);
    await tester.pumpWidget(
      _workspace(prompt: prompt, maximized: maximized, computer: true),
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(StudioDock)),
    );
    final pc = container.read(localGenerationProvider);
    final image = GeneratedImage(
      id: 'square',
      width: 1,
      height: 1,
      bytes: base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      ),
    );
    container
        .read(imageGenerationNotifierProvider.notifier)
        .updateDisplayImages([image]);
    await tester.pump();
    Future<void> tap(String text) async {
      await tester.tap(
        text.startsWith('参考图') ? find.byTooltip(text) : find.text(text),
      );
      await tester.pumpAndSettle();
    }

    Future<void> checkSize(String value) async {
      final ratio = find.byKey(const ValueKey('creation-ratio'));
      await tester.tap(ratio);
      await tester.pumpAndSettle();
      expect(find.textContaining(value), findsOneWidget);
      await tester.tapAt(tester.getCenter(ratio));
      await tester.pumpAndSettle();
      expect(find.textContaining(value), findsNothing);
    }

    final unsupported = find.descendant(
      of: find.byTooltip('参考图'),
      matching: find.byType(TextButton),
    );
    expect(tester.widget<TextButton>(unsupported).onPressed, isNull);
    expect(
      container.read(generationParamsNotifierProvider).sourceImage,
      isNull,
    );
    await pc.selectCanvas('illustrious');
    await tester.pump();
    await checkSize('1024×1024');
    await tester.tap(find.byKey(const ValueKey('creation-ratio')));
    await tester.pumpAndSettle();
    await tap('自定义尺寸');
    await tester.enterText(
      find.byKey(const ValueKey('creation-field-width')),
      '832',
    );
    await tester.enterText(
      find.byKey(const ValueKey('creation-field-height')),
      '1216',
    );
    await tester.pumpAndSettle();
    await tap('确定');
    await tap('参考图');
    expect(find.text('选择素材'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('material-recent-0')));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('creation-ratio')),
        matching: find.text('1:1'),
      ),
      findsOneWidget,
    );
    await checkSize('原图 · 1:1 · 1×1');
    expect(find.text('832×1216'), findsNothing);
    final request = pc.prepareCanvas(
      container.read(imageWorkflowControllerProvider),
      container.read(generationParamsNotifierProvider),
    );
    expect(request.inputs['image'], same(image.bytes));
    expect(request.inputs.containsKey('width'), isFalse);
    await tap('参考图 1');
    await tap('取消');
    final canvas = tester.element(find.byType(StudioDock));
    final change = selectCanvasModel(
      canvas as WidgetRef,
      'dasiwa-moss-twilightkiss',
      container.read(generationParamsNotifierProvider).model,
      context: canvas,
      current: () => true,
    );
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tap('关闭');
    expect(await change, isFalse);
    expect(pc.selection, 'illustrious');
    expect(
      container.read(generationParamsNotifierProvider).sourceImage,
      same(image.bytes),
    );
    await tester.tap(find.byKey(const ValueKey('reference-remove-0')));
    await tester.pumpAndSettle();
    expect(find.text('13:19'), findsOneWidget);
    await checkSize('832×1216');
    final restored = pc.prepareCanvas(
      container.read(imageWorkflowControllerProvider),
      container.read(generationParamsNotifierProvider),
    );
    expect(restored.inputs, {'width': 832, 'height': 1216});
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final (scenario, nextWidth, keyboardInset) in [
    ('收起全屏回到竖屏摘要', null, null),
    ('全屏从手机宽度扩到折叠屏宽度', 680.0, null),
    ('软键盘跨过全屏的高度断点', null, 580.0),
  ]) {
    testWidgets('$scenario时原文和方向用量保留，移除旧翻译工具', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 820));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      if (keyboardInset != null) {
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      }
      final prompt = PromptInputController(
        prompt: 'original prompt',
        negativePrompt: '',
      );
      final maximized = ValueNotifier(true);
      addTearDown(prompt.dispose);
      addTearDown(maximized.dispose);
      await tester.pumpWidget(_workspace(prompt: prompt, maximized: maximized));
      await tester.pumpAndSettle();
      final panel = find.byKey(const ValueKey('generation-studio-panel'));
      Future<void> choose(String label) async {
        await tester.ensureVisible(find.text(label));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      expect(find.text('8 / 512'), findsNothing);
      await choose('原文');
      final input = find.descendant(
        of: panel,
        matching: find.byType(EditableText),
      );
      await tester.enterText(input, 'blue coat');
      await tester.pumpAndSettle();
      expect(find.text('8 / 512'), findsOneWidget);
      if (keyboardInset != null) {
        tester.view.viewInsets = FakeViewPadding(
          bottom: keyboardInset * tester.view.devicePixelRatio,
        );
        addTearDown(tester.view.resetViewInsets);
        await tester.pump();
        tester.view.resetViewInsets();
      } else if (nextWidth != null) {
        await tester.binding.setSurfaceSize(Size(nextWidth, 820));
      } else {
        maximized.value = false;
        await tester.pump();
        expect(panel, findsNothing);
        maximized.value = true;
      }
      await tester.pumpAndSettle();
      expect(tester.widget<EditableText>(input).controller.text, 'blue coat');
      expect(
        find.byType(PromptAssistantOverlay, skipOffstage: false),
        findsNothing,
      );
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await choose('负向');
      expect(find.text('2 / 512'), findsOneWidget);
      await choose('正向');
      expect(tester.widget<EditableText>(input).controller.text, 'blue coat');
      await choose('分类');
      expect(find.text('8 / 512'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}

Widget _workspace({
  required PromptInputController prompt,
  required ValueNotifier<bool> maximized,
  bool generating = false,
  bool computer = false,
}) {
  final controller = _WorkspaceController();
  final promptKey = GlobalKey();
  final storage = MemoryLocalStorage()
    ..values[StorageKeys.lastPrompt] = prompt.promptController.text
    ..values[StorageKeys.enableAutocomplete] = false;
  return ProviderScope(
    overrides: [
      localStorageServiceProvider.overrideWithValue(storage),
      studioLibraryProvider.overrideWith(
        (ref, arg) async => StudioLibrary(StudioLibrary.template, const []),
      ),
      if (computer)
        localGenerationProvider.overrideWith(_ReferenceComputer.new),
      characterPromptNotifierProvider.overrideWith(_EmptyCharacters.new),
      imageGenerationNotifierProvider.overrideWith(_IdleGeneration.new),
      queueExecutionNotifierProvider.overrideWith(_IdleQueue.new),
      shortcutConfigNotifierProvider.overrideWith(_DefaultShortcuts.new),
      for (final target in PromptTokenCountTarget.values)
        promptTokenUsageProvider(target).overrideWith(
          (ref) async => PromptTokenUsage(
            usedTokens: target == PromptTokenCountTarget.positive ? 8 : 2,
            limit: 512,
          ),
        ),
    ],
    child: MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: Scaffold(
        body: ValueListenableBuilder<bool>(
          valueListenable: maximized,
          builder: (context, isMaximized, child) => MobileGenerationWorkspace(
            controller: controller,
            data: MobileGenerationViewData(
              batchStatus: (
                isGenerating: generating,
                isPreparing: false,
                currentImage: 0,
                totalImages: 0,
              ),
              cooldownRemainingSeconds: 0,
              isPromptMaximized: isMaximized,
              isSelectionMode: false,
              isFixedTagsOverlayVisible: false,
              keyboardVisible: false,
              isGenerating: generating,
              isLauncherGenerating: generating,
              requiresLogin: false,
              showRandomTools: false,
              isUpscaleMode: false,
            ),
            promptInputController: prompt,
            promptInputKey: promptKey,
          ),
        ),
      ),
    ),
  );
}

class _WorkspaceChat extends AgentChatNotifier {
  @override
  AgentChatState build() =>
      const AgentChatState(initialized: true, routeReady: true);
  @override
  Future<void> ensureInitialized() async {}
  @override
  String? get activeTarget => 'generation';
}

class _WorkspaceController extends Mock implements MobileGenerationController {
  @override
  bool get agentFullScreen => false;
  @override
  bool get agentHalfScreen => false;

  @override
  bool get workspacePointerActive => false;

  @override
  double get workspaceDragFeedback => 0;

  @override
  bool get showGestureHint => false;
}

class _ReferenceComputer extends LocalGenerationController {
  _ReferenceComputer(super.ref);

  @override
  String selection = 'dasiwa-moss-twilightkiss';
  @override
  bool get usesComputer => true;
  @override
  bool get connected => true;

  @override
  final models = [
    for (final (model, op) in [
      ('dasiwa-moss-twilightkiss', 'txt2img'),
      ('illustrious', 'txt2img'),
      ('illustrious', 'img2img'),
    ])
      LocalImageModel.fromJson({
        'id': '$model-$op',
        'name': model,
        'description': '',
        'canvas': {
          'model': model,
          'name': model == 'illustrious' ? 'Illustrious' : model,
          'operation': op,
          'bindings': {if (op == 'img2img') 'image': 'image'},
        },
        'inputs': [
          if (op == 'img2img')
            {'id': 'image', 'name': 'Image', 'type': 'image', 'required': true}
          else
            for (final id in ['width', 'height'])
              {
                'id': id,
                'name': id,
                'type': 'integer',
                'default': 1024,
                'required': false,
              },
        ],
        'outputs': [
          {'id': 'result', 'name': 'Image', 'type': 'image', 'default': true},
        ],
      }),
  ];

  @override
  Future<void> selectCanvas(String value) async {
    selection = value;
    notifyListeners();
  }

  @override
  List<LocalImageModel> canvasWorkflows(String operation) => [
    for (final m in models)
      if (m.canvas!.model == selection && m.canvas!.operation == operation) m,
  ];
}

class _IdleGeneration extends ImageGenerationNotifier {
  @override
  ImageGenerationState build() => const ImageGenerationState();
}

class _IdleQueue extends QueueExecutionNotifier {
  @override
  QueueExecutionState build() => const QueueExecutionState();
}

class _EmptyCharacters extends CharacterPromptNotifier {
  @override
  CharacterPromptConfig build() => const CharacterPromptConfig();
}

class _DefaultShortcuts extends ShortcutConfigNotifier {
  @override
  Future<ShortcutConfig> build() async => ShortcutConfig.createDefault();
}
