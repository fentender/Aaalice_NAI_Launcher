import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:go_router/go_router.dart';
import 'package:nai_launcher/app/routing/app_branch.dart';
import 'package:nai_launcher/app/shell/mobile_shell.dart';
import 'package:nai_launcher/features/prompt/application/studio_library.dart';
import 'package:nai_launcher/features/agent/agent_chat/providers/agent_chat_notifier.dart';
import 'package:nai_launcher/infrastructure/platform/platform_capabilities.dart';
import 'package:nai_launcher/design_system/layouts/interaction_policy.dart';
import 'package:nai_launcher/features/generation/screens/generation/generation_screen.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nai_launcher/core/constants/storage_keys.dart';
import 'package:nai_launcher/features/prompt/services/prompt_token_counter_service.dart';
import 'package:nai_launcher/features/settings/shortcuts/shortcut_config.dart';
import 'package:nai_launcher/infrastructure/storage/local_storage_service.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';
import 'package:nai_launcher/features/artwork/screens/generation/studio_editor.dart';
import 'package:nai_launcher/features/artwork/screens/generation/normal_image_picker.dart';
import 'package:nai_launcher/features/prompt/prompt_assistant/widgets/prompt_assistant_overlay.dart';
import 'package:nai_launcher/features/creation/application/image_workflow_controller.dart';
import 'package:nai_launcher/features/generation/providers/generation/local_generation_controller.dart';
import 'package:nai_launcher/features/generation/providers/image_generation_provider.dart';
import 'package:nai_launcher/features/prompt/providers/prompt_token_counter_provider.dart';
import 'package:nai_launcher/features/queue/providers/queue_execution_provider.dart';
import 'package:nai_launcher/features/queue/data/models/queue/replication_task_status.dart';
import 'package:nai_launcher/features/queue/data/models/queue/replication_task.dart';
import 'package:nai_launcher/features/queue/providers/replication_queue_provider.dart';
import 'package:nai_launcher/features/queue/storage/replication_queue_blob_store_provider.dart';
import 'package:nai_launcher/features/queue/storage/replication_queue_storage.dart';
import 'package:nai_launcher/features/queue/storage/queue_state_storage.dart';
import 'package:nai_launcher/features/queue/widgets/queue/queue_management_page.dart';
import 'package:nai_launcher/features/settings/providers/update_provider.dart';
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

import '../../../helpers/image_generation_test_environment.dart';
import '../../../helpers/memory_local_storage.dart';
import '../../../helpers/memory_queue_blob_store.dart';
import '../../../helpers/queue_execution_harness.dart';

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
            computer: true,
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
        expect(progress, findsNothing);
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
              find.descendant(of: submit, matching: find.byTooltip('取消生成')),
              findsOneWidget,
            );
            expect(
              find.descendant(of: submit, matching: find.text('生成')),
              findsOneWidget,
            );
          } else {
            idleRects[spare] = tester.getRect(submit);
          }
          expect(tester.takeException(), isNull);
        }
        await tester.pumpWidget(const SizedBox.shrink());
      }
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

  testWidgets('共用画板切到智能体后，键盘反复开合保持焦点和中文编辑状态', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 760);
    addTearDown(tester.view.reset);
    PlatformCapabilities.debugOverride = PlatformCapabilities.forPlatform(
      TargetPlatform.android,
    );
    addTearDown(() => PlatformCapabilities.debugOverride = null);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...memoryQueueStorageOverrides(),
          replicationQueueBlobStoreProvider.overrideWithValue(
            memoryQueueBlobStore(),
          ),
          localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
          shortcutConfigNotifierProvider.overrideWith(_DefaultShortcuts.new),
          agentChatNotifierProvider.overrideWith(_WorkspaceChat.new),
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
    final field = find.descendant(
      of: find.byKey(const ValueKey('agent-chat-input')),
      matching: find.byType(EditableText),
    );
    final shortcutKeys = [
      'canvas-quick-images',
      'generation-collapsed-prompt-launcher',
      'canvas-quick-loras',
      'canvas-shuffle',
      'creation-ratio',
    ];
    Rect rectFor(String key) => tester.getRect(find.byKey(ValueKey(key)));
    final first = rectFor(shortcutKeys.first);
    for (final key in shortcutKeys.skip(1)) {
      expect(rectFor(key).width, closeTo(first.width, .01));
      expect(rectFor(key).center.dy, closeTo(first.center.dy, 1));
    }
    expect(field, findsNothing);
    expect(
      find.byKey(const ValueKey('generation-manual-action')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('studio-generate')), findsOneWidget);
    final preview = tester.state(find.byType(ImagePreviewWidget));
    await tester.tap(find.byKey(const ValueKey('generation-assistant-action')));
    await tester.pumpAndSettle();
    expect(tester.state(find.byType(ImagePreviewWidget)), same(preview));
    await tester.tap(field);
    await tester.pump();
    final editor = tester.state<EditableTextState>(field);
    const value = TextEditingValue(
      text: '浅蓝色',
      selection: TextSelection.collapsed(offset: 3),
      composing: TextRange(start: 0, end: 3),
    );
    tester.testTextInput.updateEditingValue(value);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final inset in [400.0, 0.0, 400.0]) {
      if (inset == 0) tester.platformDispatcher.textScaleFactorTestValue = 3;
      final before = editor.widget.controller.value;
      tester.view.viewInsets = FakeViewPadding(bottom: inset);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('generation-agent-fullscreen')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('studio-generate')), findsNothing);
      expect(tester.state<EditableTextState>(field), same(editor));
      expect(
        find.byKey(const ValueKey('agent-chat-send')).hitTestable(),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('generation-manual-action')).hitTestable(),
        findsOneWidget,
      );
      expect(editor.widget.focusNode.hasFocus, isTrue);
      expect(editor.widget.controller.value, before);
      expect(before.text, value.text);
      expect(before.selection.extentOffset, 3);
      expect(before.composing, value.composing);
      // 模拟重新唤起键盘；在三倍字号下点字段正中会主动移动光标。
      if (inset == 0) await tester.showKeyboard(field);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('320dp 画板任务胶囊受理后展开两秒，详情关闭后保留当前模式', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 712);
    addTearDown(tester.view.reset);
    PlatformCapabilities.debugOverride = PlatformCapabilities.forPlatform(
      TargetPlatform.android,
    );
    addTearDown(() => PlatformCapabilities.debugOverride = null);
    final router = GoRouter(
      initialLocation: '/generation',
      routes: [
        StatefulShellRoute.indexedStack(
          builder: (_, _, shell) => MobileShell(
            navigationShell: shell,
            branchHasNestedRoute: false,
            content: shell,
          ),
          branches: [
            for (final branch in AppBranch.values)
              StatefulShellBranch(
                routes: [
                  GoRoute(
                    path: '/${branch.name}',
                    builder: (_, _) => branch == AppBranch.generation
                        ? const GenerationScreen()
                        : const SizedBox(),
                  ),
                ],
              ),
          ],
        ),
      ],
    );
    addTearDown(router.dispose);
    final execution = _IdleQueue();
    final storage = _GatedQueueStorage();
    late _CapsuleComputer computer;
    final container = ProviderContainer(
      overrides: [
        replicationQueueStorageProvider.overrideWithValue(storage),
        queueStateStorageProvider.overrideWithValue(MemoryQueueStateStorage()),
        replicationQueueBlobStoreProvider.overrideWithValue(
          memoryQueueBlobStore(),
        ),
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        shortcutConfigNotifierProvider.overrideWith(_DefaultShortcuts.new),
        agentChatNotifierProvider.overrideWith(_WorkspaceChat.new),
        imageGenerationNotifierProvider.overrideWith(_IdleGeneration.new),
        queueExecutionNotifierProvider.overrideWith(() => execution),
        localGenerationProvider.overrideWith(
          (ref) => computer = _CapsuleComputer(ref),
        ),
        updateStateProvider.overrideWith(_IdleUpdateState.new),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          routerConfig: router,
          locale: const Locale('zh'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          builder: (_, child) => InteractionPolicyScope(
            initialPolicy: InteractionPolicy.touchFirst,
            child: child!,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final dot = find.byKey(const ValueKey('generation-task-capsule'));
    final expanded = find.byKey(
      const ValueKey('generation-task-capsule-status'),
    );
    final count = find.byKey(const ValueKey('generation-task-capsule-count'));
    final queue = container.read(replicationQueueNotifierProvider.notifier);
    final task = computerQueueTask(prompt: 'A');
    final footer = find.byKey(const ValueKey('generation-progress'));
    expect(dot, findsNothing);
    final gate = storage.holdNextSave();
    final adding = queue.add(task);
    await tester.pump();
    expect(
      container.read(replicationQueueNotifierProvider).tasks.single.id,
      task.id,
    );
    expect(dot, findsNothing);
    gate.complete();
    expect((await adding).queuedTaskIds, [task.id]);
    await tester.pumpAndSettle();
    expect(dot, findsOneWidget);
    expect(expanded, findsOneWidget);
    final right = tester.getTopRight(dot).dx;
    expect(tester.widget<Text>(count).data, '1');
    expect(tester.getSize(dot).height, greaterThanOrEqualTo(44));
    await tester.pump(const Duration(milliseconds: 1000));
    final appended = computerQueueTask(prompt: 'B');
    final last = computerQueueTask(prompt: 'C');
    await queue.addAll([appended, last]);
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(count).data, '3');
    await tester.pump(const Duration(milliseconds: 1000));
    expect(expanded, findsOneWidget);
    execution.show(const QueueExecutionState(completedCount: 8));
    await tester.pump(const Duration(milliseconds: 1100));
    await tester.pumpAndSettle();
    expect(expanded, findsNothing);
    expect(tester.getTopRight(dot).dx, right);
    expect(footer, findsNothing);

    await tester.timedDrag(
      dot,
      const Offset(0, -120),
      const Duration(milliseconds: 300),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('generation-assistant-action')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('generation-assistant-action')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('agent-chat-input')), findsOneWidget);
    await queue.remove(appended.id);
    await queue.remove(last.id);
    final replacement = computerQueueTask(prompt: 'D');
    await queue.remove(task.id);
    await queue.add(replacement);
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(count).data, '1');
    expect(expanded, findsOneWidget);
    await queue.updateTaskStatus(replacement.id, ReplicationTaskStatus.running);
    computer.run(replacement.id);
    for (final (status, notice, label) in [
      (QueueExecutionStatus.running, null, '生成中'),
      (QueueExecutionStatus.paused, null, '已暂停'),
      (
        QueueExecutionStatus.paused,
        QueueStopNotice.storageWriteFailed,
        '队列异常 · 剩余 1',
      ),
    ]) {
      execution.show(
        QueueExecutionState(
          status: status,
          stopNotice: notice,
          currentTaskId: replacement.id,
        ),
      );
      await tester.pumpAndSettle();
      final description = notice == null ? '$label · 1' : label;
      expect(find.byTooltip('生成任务 · $description'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(footer, findsNothing);
    }
    await queue.resetRunningTask(replacement.id);
    await tester.tap(dot);
    await tester.pumpAndSettle();
    final details = find.byType(QueueManagementPage);
    expect(details.hitTestable(), findsOneWidget);
    await tester.tap(
      find.descendant(of: find.byType(AppBar), matching: find.byTooltip('关闭')),
    );
    await tester.pumpAndSettle();
    expect(details.hitTestable(), findsNothing);
    expect(find.byKey(const ValueKey('agent-chat-input')), findsOneWidget);
    await tester.tap(dot);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(details.hitTestable(), findsNothing);
    expect(find.byKey(const ValueKey('agent-chat-input')), findsOneWidget);
    expect(
      container.read(replicationQueueNotifierProvider).tasks.single.id,
      replacement.id,
    );
    router.go('/localGallery');
    await tester.pumpAndSettle();
    expect(footer.hitTestable(), findsOneWidget);
    router.go('/generation');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('agent-chat-input')), findsOneWidget);
    execution.show(const QueueExecutionState());
    await queue.updateTaskStatus(replacement.id, ReplicationTaskStatus.running);
    await queue.markCompleted(replacement.id);
    await tester.pumpAndSettle();
    expect(find.text('已完成'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(dot, findsNothing);
    final cancelled = computerQueueTask(prompt: 'E');
    await queue.add(cancelled);
    await queue.updateTaskStatus(cancelled.id, ReplicationTaskStatus.running);
    await queue.markCancelled(cancelled.id);
    await tester.pumpAndSettle();
    expect(dot, findsNothing);
    final failedGate = storage.holdNextSave();
    final rejected = queue.add(computerQueueTask(prompt: 'F'));
    await tester.pump();
    expect(dot, findsNothing);
    failedGate.completeError(const FileSystemException('test storage failure'));
    expect((await rejected).withdrawnTaskIds, hasLength(1));
    await tester.pumpAndSettle();
    expect(dot, findsNothing);

    final mixed = computerQueueTask(prompt: 'G');
    final stopped = computerQueueTask(prompt: 'H');
    await queue.addAll([mixed, stopped]);
    await queue.updateTaskStatus(stopped.id, ReplicationTaskStatus.running);
    await queue.markCancelled(stopped.id);
    await queue.updateTaskStatus(mixed.id, ReplicationTaskStatus.running);
    await queue.markCompleted(mixed.id);
    await tester.pumpAndSettle();
    expect(dot, findsNothing);

    final failed = computerQueueTask(prompt: 'I');
    await queue.add(failed);
    await queue.moveToFailedPool(failed.id);
    await tester.pumpAndSettle();
    expect(find.byTooltip('生成任务 · 失败 · 1'), findsOneWidget);
    await queue.clearFailedTasks();
    await tester.pumpAndSettle();
    expect(dot, findsNothing);

    execution.show(
      const QueueExecutionState(
        status: QueueExecutionStatus.paused,
        stopNotice: QueueStopNotice.storageWriteFailed,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('生成任务 · 队列异常'), findsOneWidget);
    expect(count, findsNothing);
    execution.show(const QueueExecutionState());
    await queue.add(computerQueueTask(prompt: 'J'));
    await queue.clear();
    await tester.pumpAndSettle();
    expect(dot, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('原图仅用于支持的电脑模型，移除后恢复文生图尺寸', (tester) async {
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
      final target = find.text(text).last;
      await tester.ensureVisible(target);
      await tester.pump();
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    Future<void> openImages() async {
      final images = find.byKey(const ValueKey('canvas-quick-images'));
      await tester.ensureVisible(images);
      await tester.tap(images);
      await tester.pumpAndSettle();
    }

    Future<void> addImage() async {
      await tester.tap(find.byKey(const ValueKey('canvas-images-add')));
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

    await openImages();
    await addImage();
    final generationChoice = find.widgetWithText(CheckboxListTile, '用于生成');
    expect(tester.widget<CheckboxListTile>(generationChoice).onChanged, isNull);
    expect(find.text('当前模型没有可用的图片输入。'), findsOneWidget);
    final originalUse = find.widgetWithText(
      RadioListTile<NormalImageUse>,
      '原图',
    );
    expect(originalUse, findsNothing);
    await tap('取消');
    await tap('取消');
    expect(
      container.read(generationParamsNotifierProvider).sourceImage,
      isNull,
    );
    await pc.canvas.selectCanvas('illustrious');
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
    await openImages();
    await addImage();
    expect(originalUse, findsOneWidget);
    await tap('原图');
    await tap('选择图片');
    expect(find.text('选择素材'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('material-recent-0')));
    await tester.pumpAndSettle();
    await tap('应用');
    expect(
      container.read(generationParamsNotifierProvider).sourceImage,
      isNull,
    );
    await tap('应用');
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('creation-ratio')),
        matching: find.text('1:1'),
      ),
      findsOneWidget,
    );
    await checkSize('原图 · 1:1 · 1×1');
    expect(find.text('832×1216'), findsNothing);
    final request = pc.canvas.prepareCanvas(
      container.read(imageWorkflowControllerProvider),
      container.read(generationParamsNotifierProvider),
    );
    expect(request.inputs['image'], orderedEquals(image.bytes));
    expect(request.inputs.containsKey('width'), isFalse);
    await openImages();
    await tap('取消');
    final canvas = tester.element(find.byType(StudioDock));
    final change = selectCanvasModel(
      canvas as WidgetRef,
      'dasiwa-moss-twilightkiss',
      context: canvas,
      current: () => true,
    );
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tap('关闭');
    expect(await change, isFalse);
    expect(pc.canvas.selection, 'illustrious');
    expect(
      container.read(generationParamsNotifierProvider).sourceImage,
      orderedEquals(image.bytes),
    );
    await openImages();
    final remove = find.byTooltip('删除').last;
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(
      container.read(generationParamsNotifierProvider).sourceImage,
      orderedEquals(image.bytes),
    );
    await tap('应用');
    expect(find.text('13:19'), findsOneWidget);
    await checkSize('832×1216');
    final restored = pc.canvas.prepareCanvas(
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
      ...memoryQueueStorageOverrides(),
      localStorageServiceProvider.overrideWithValue(storage),
      agentChatNotifierProvider.overrideWith(_WorkspaceChat.new),
      studioLibraryProvider.overrideWith(
        (ref, arg) async => StudioLibrary(StudioLibrary.template, const []),
      ),
      if (computer)
        localGenerationProvider.overrideWith(
          (ref) => ReferenceWorkflowComputer(ref, generating: generating),
        ),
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
      preparedPromptUsageProvider.overrideWith(
        (ref, request) async =>
            PromptTokenUsage(usedTokens: request.negative ? 2 : 8, limit: 512),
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
  final submission = const AlwaysStoppedAnimation(
    CanvasSubmissionFeedback.idle,
  );

  @override
  bool get agentMode => false;
  @override
  bool get workspacePointerActive => false;

  @override
  double get workspaceDragFeedback => 0;
}

class _IdleGeneration extends ImageGenerationNotifier {
  @override
  ImageGenerationState build() => const ImageGenerationState();
}

class _IdleQueue extends QueueExecutionNotifier {
  @override
  QueueExecutionState build() => const QueueExecutionState();

  void show(QueueExecutionState next) => state = next;
}

class _CapsuleComputer extends LocalGenerationController {
  _CapsuleComputer(super.ref);

  String? _running;

  @override
  String? get queueTask => _running;

  @override
  LocalPhase get phase =>
      _running == null ? LocalPhase.idle : LocalPhase.running;

  void run(String id) {
    _running = id;
    notifyListeners();
  }
}

class _GatedQueueStorage extends MemoryReplicationQueueStorage {
  Completer<void>? _gate;

  Completer<void> holdNextSave() => _gate = Completer<void>();

  @override
  Future<void> save(List<ReplicationTask> tasks) async {
    final gate = _gate;
    _gate = null;
    if (gate != null) await gate.future;
  }
}

class _IdleUpdateState extends UpdateStateNotifier {
  @override
  UpdateState build() => const UpdateState();
}

class _DefaultShortcuts extends ShortcutConfigNotifier {
  @override
  Future<ShortcutConfig> build() async => ShortcutConfig.createDefault();
}
