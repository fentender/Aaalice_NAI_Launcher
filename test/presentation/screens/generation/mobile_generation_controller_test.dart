import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/core/constants/storage_keys.dart';
import 'package:nai_launcher/infrastructure/storage/local_storage_service.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';
import 'package:nai_launcher/features/agent/agent_chat/providers/agent_chat_notifier.dart';
import 'package:nai_launcher/features/agent/agent_chat/widgets/workspace_assistant.dart';
import 'package:nai_launcher/infrastructure/gateway/local_image_api.dart';
import 'package:nai_launcher/features/generation/providers/generation/local_generation_controller.dart';
import 'package:nai_launcher/features/queue/data/models/queue/replication_task.dart';
import 'package:nai_launcher/features/queue/data/models/queue/replication_task_snapshot_blobs.dart';
import 'package:nai_launcher/features/queue/providers/replication_queue_provider.dart';
import 'package:nai_launcher/features/queue/providers/queue_execution_provider.dart';
import 'package:nai_launcher/features/generation/providers/image_generation_provider.dart';
import 'package:nai_launcher/features/prompt/providers/prompt_maximize_provider.dart';
import 'package:nai_launcher/features/generation/screens/generation/mobile_generation_controller.dart';
import 'package:nai_launcher/features/generation/screens/generation/mobile_generation_gestures.dart';
import 'package:nai_launcher/features/generation/screens/generation/mobile_generation_view_data.dart';
import 'package:nai_launcher/features/artwork/screens/generation/studio_dock.dart';
import 'package:nai_launcher/shared/widgets/common/drag_claim_notification.dart';
import 'package:nai_launcher/features/queue/widgets/queue/enqueue_result_toast.dart';

import '../../../helpers/enqueue_result_fixture.dart';
import '../../../helpers/image_generation_test_environment.dart'
    show FixtureComputerConnection;
import '../../../helpers/real_async_pump.dart';

void main() {
  testWidgets('生成按钮等待保存，防止重复提交，成功后允许追加', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 712);
    addTearDown(tester.view.reset);
    final save = Completer<void>();
    final showDock = ValueNotifier(true);
    addTearDown(showDock.dispose);
    final queue = _TestReplicationQueueNotifier(save: save.future);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStorageServiceProvider.overrideWithValue(
            _MemoryLocalStorageService({}),
          ),
          localGenerationProvider.overrideWith(_QueueTestComputer.new),
          replicationQueueNotifierProvider.overrideWith(() => queue),
          queueExecutionNotifierProvider.overrideWith(
            _ManualQueueExecution.new,
          ),
        ],
        child: MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: ValueListenableBuilder(
            valueListenable: showDock,
            builder: (_, visible, _) => _ControllerHarness(showDock: visible),
          ),
        ),
      ),
    );
    final scope = ProviderScope.containerOf(
      tester.element(find.byType(_ControllerHarness)),
    );
    await scope.read(localGenerationProvider).canvas.selectCanvas('test-model');
    scope.read(generationParamsNotifierProvider.notifier).updatePrompt('A');
    await tester.pump();
    final button = find.byKey(const ValueKey('studio-generate'));
    final original = tester.getSize(button);
    await tester.tap(button);
    await tester.pump();
    expect(find.text('提交中'), findsOneWidget);
    expect(tester.getSize(button), original);
    showDock.value = false;
    await tester.pump();
    showDock.value = true;
    await tester.pump();
    expect(find.text('提交中'), findsOneWidget);
    await tester.tap(button);
    await tester.pump(const Duration(seconds: 1));
    expect(queue.addCallCount, 1);
    expect(find.text('提交中'), findsOneWidget);
    save.complete();
    await tester.pump();
    await tester.pump();
    expect(find.text('已提交'), findsOneWidget);
    expect(tester.getSize(button), original);
    await tester.pump(const Duration(milliseconds: 799));
    expect(find.text('已提交'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.text('追加生成'), findsOneWidget);
    await tester.tap(button);
    await tester.pump();
    expect(queue.addCallCount, 2);
    await tester.pump(const Duration(seconds: 1));
    queue.nextFailure = EnqueueFixture.withdrawn;
    await tester.tap(button);
    await tester.pump();
    await tester.pump();
    expect(queue.addCallCount, 3);
    expect(find.text('已提交'), findsNothing);
    expect(find.text('追加生成'), findsOneWidget);
    expect(scope.read(replicationQueueNotifierProvider).tasks.length, 2);
  });

  for (final initialWidth in [1180.0, 700.0]) {
    testWidgets(
      '从 ${initialWidth == 1180 ? 'desktop' : 'medium'} 进入 compact 保留 Prompt 最大化状态',
      (tester) async {
        final storage = _MemoryLocalStorageService({
          StorageKeys.promptMaximized: true,
        });
        await tester.binding.setSurfaceSize(Size(initialWidth, 760));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final container = ProviderContainer(
          overrides: [
            localStorageServiceProvider.overrideWith((ref) => storage),
          ],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(home: Scaffold(body: Text('WIDE_LAYOUT'))),
          ),
        );

        expect(container.read(promptMaximizeNotifierProvider), isTrue);
        expect(find.byType(_ControllerHarness), findsNothing);

        await tester.binding.setSurfaceSize(const Size(390, 760));
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(home: _ControllerHarness()),
          ),
        );
        await tester.pump();

        expect(find.byType(_ControllerHarness), findsOneWidget);
        expect(container.read(promptMaximizeNotifierProvider), isTrue);
        expect(storage.values[StorageKeys.promptMaximized], isTrue);
      },
    );
  }

  for (final childClaimsDrag in [false, true]) {
    testWidgets(
      childClaimsDrag ? '子组件认领拖拽后上滑不再打开 Agent' : '未被子组件认领的上滑会打开 Agent',
      (tester) async {
        final storage = _MemoryLocalStorageService({});
        final chat = _DeferredGestureChat();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              localStorageServiceProvider.overrideWith((ref) => storage),
              agentChatNotifierProvider.overrideWith(() => chat),
            ],
            child: MaterialApp(
              locale: const Locale('zh'),
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              home: _WorkspaceGestureHarness(childClaimsDrag: childClaimsDrag),
            ),
          ),
        );
        await tester.pump();

        final state = tester.state<_WorkspaceGestureHarnessState>(
          find.byType(_WorkspaceGestureHarness),
        );
        final gesture = await tester.startGesture(
          tester.getCenter(find.byKey(const ValueKey('drag-consumer'))),
        );
        for (var i = 0; i < 6; i++) {
          await gesture.moveBy(const Offset(0, -24));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await gesture.up();
        await tester.pump();

        expect(state.controller.agentMode, isFalse);
        expect(chat.targets, childClaimsDrag ? isEmpty : [newImageTarget]);
        chat.activation.complete();
        await tester.pump();
        expect(state.controller.agentMode, !childClaimsDrag);
        expect(state.controller.workspaceDragFeedback, 0);
      },
    );
  }

  testWidgets('移动端生成即冻结当前参数，无需手动启动', (tester) async {
    final storage = _MemoryLocalStorageService({});

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStorageServiceProvider.overrideWith((ref) => storage),
          localGenerationProvider.overrideWith(_QueueTestComputer.new),
          replicationQueueNotifierProvider.overrideWith(
            _TestReplicationQueueNotifier.new,
          ),
        ],
        child: const MaterialApp(
          locale: Locale('zh'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: _ControllerHarness(showQueueAction: true),
        ),
      ),
    );
    await tester.pump();

    final scope = ProviderScope.containerOf(
      tester.element(find.byType(_ControllerHarness)),
    );
    await scope.read(localGenerationProvider).canvas.selectCanvas('test-model');
    final paramsNotifier = scope.read(
      generationParamsNotifierProvider.notifier,
    );
    paramsNotifier
      ..updatePrompt('queued prompt')
      ..updateNegativePrompt('queued negative')
      ..updateSize(1024, 768)
      ..updateSteps(35)
      ..updateScale(6.5)
      ..updateSampler('k_dpmpp_2m')
      ..updateSeed(123456)
      ..updateCfgRescale(0.42)
      ..updateUseCoords(true)
      ..updateNSamples(4);
    await tester.pump();

    final expected = scope.read(generationParamsNotifierProvider);
    await tester.tap(find.text('MOBILE_QUEUE'));
    await tester.pump();

    final queueNotifier =
        scope.read(replicationQueueNotifierProvider.notifier)
            as _TestReplicationQueueNotifier;
    expect(queueNotifier.addCallCount, 1);
    final task = queueNotifier.addedTask!;
    expect(task.prompt, expected.prompt);
    expect(task.negativePrompt, expected.negativePrompt);
    expect(task.applyNegativePrompt, isTrue);
    expect(task.source, ReplicationTaskSource.local);

    final snapshot = task.generationSnapshot!;
    final computer = snapshot['computer'] as Map;
    expect(computer['target'], 'pc');
    expect(computer.containsKey('workflow'), isFalse);
    expect(computer['version'], {
      'model': 'test-model',
      'operation': 'txt2img',
      'revision': 'v1',
    });
    expect(computer['inputs'], containsPair('prompt', expected.prompt));
    expect(
      computer['inputs'],
      containsPair('negative_prompt', expected.negativePrompt),
    );
    expect(computer['inputs'], containsPair('width', 832));
    expect(computer['inputs'], containsPair('height', 1216));
    expect(find.text('已加入队列'), findsNothing);
    expect(scope.read(replicationQueueNotifierProvider).tasks, [task]);
    expect(tester.takeException(), isNull);

    await tester.pump(const Duration(seconds: 4));
  });

  for (final fixture in EnqueueFixture.values) {
    testWidgets('${fixture.name} 显示对应入队结果，不带错误原文', (tester) async {
      final storage = _MemoryLocalStorageService({});

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            localStorageServiceProvider.overrideWith((ref) => storage),
            localGenerationProvider.overrideWith(_QueueTestComputer.new),
            replicationQueueNotifierProvider.overrideWith(
              () => _TestReplicationQueueNotifier(
                resultFor: (task) => fixture.resolve([task]),
              ),
            ),
          ],
          child: const MaterialApp(
            locale: Locale('zh'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: _ControllerHarness(showQueueAction: true),
          ),
        ),
      );
      await tester.pump();
      final scope = ProviderScope.containerOf(
        tester.element(find.byType(_ControllerHarness)),
      );
      await scope
          .read(localGenerationProvider)
          .canvas
          .selectCanvas('test-model');
      scope
          .read(generationParamsNotifierProvider.notifier)
          .updatePrompt('queued');
      await tester.pump();

      await tester.tap(find.text('MOBILE_QUEUE'));
      await tester.pump();

      final l10n = lookupAppLocalizations(const Locale('zh'));
      final expected = switch (fixture) {
        EnqueueFixture.saved => '已加入队列',
        EnqueueFixture.full => l10n.onlineGallery_queueFullMax,
        EnqueueFixture.unexpected => l10n.queue_enqueueUnexpectedError,
        _ => enqueueFailureMessage(
          l10n,
          fixture.resolve([ReplicationTask.create(prompt: 'test')]),
        )!,
      };
      expect(
        find.text(expected),
        fixture == EnqueueFixture.saved ? findsNothing : findsOneWidget,
      );
      expect(find.textContaining('private'), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.pump(const Duration(seconds: 4));
    });
  }

  testWidgets('大图参数交给队列落盘，入队后控制器卸载也不丢任务', (tester) async {
    final storage = _MemoryLocalStorageService({});
    final queueNotifier = _TestReplicationQueueNotifier();
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWith((ref) => storage),
        localGenerationProvider.overrideWith(_QueueTestComputer.new),
        replicationQueueNotifierProvider.overrideWith(() => queueNotifier),
      ],
    );
    addTearDown(container.dispose);
    Future<void> pumpHome(Widget home) => tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: home,
        ),
      ),
    );
    await pumpHome(const _ControllerHarness(showQueueAction: true));
    await container
        .read(localGenerationProvider)
        .canvas
        .selectCanvas('test-model');
    final sourceImage = Uint8List.fromList(
      List.generate(128 * 1024, (index) => index & 0xff),
    );
    container.read(generationParamsNotifierProvider.notifier)
      ..updatePrompt('large prompt')
      ..setSourceImage(sourceImage);
    await tester.pump();

    await tester.tap(find.text('MOBILE_QUEUE'));
    await pumpHome(const SizedBox());
    await pumpUntilRealAsync(
      tester,
      () => queueNotifier.addCallCount == 1,
      reason: 'the task should reach the queue after the controller unmounts',
    );

    final snapshot = queueNotifier.addedTask!.generationSnapshot!;
    final media = snapshot[SnapshotBlobSlots.computerMedia] as List;
    expect(media, hasLength(1));
    expect(
      (media.single as Map)[SnapshotBlobSlots.computerBytes],
      isA<PendingSnapshotBlob>().having(
        (blob) => blob.bytes,
        'bytes',
        sourceImage,
      ),
    );
    expect(snapshot['params'], containsPair('prompt', 'large prompt'));
    expect(tester.takeException(), isNull);
  });
}

class _DeferredGestureChat extends AgentChatNotifier {
  final targets = <String?>[];
  final activation = Completer<void>();

  @override
  AgentChatState build() => const AgentChatState(initialized: true);

  @override
  Future<bool> activateTarget(String? target) async {
    targets.add(target);
    await activation.future;
    return true;
  }
}

class _WorkspaceGestureHarness extends ConsumerStatefulWidget {
  const _WorkspaceGestureHarness({required this.childClaimsDrag});

  final bool childClaimsDrag;

  @override
  ConsumerState<_WorkspaceGestureHarness> createState() =>
      _WorkspaceGestureHarnessState();
}

class _WorkspaceGestureHarnessState
    extends ConsumerState<_WorkspaceGestureHarness> {
  late final MobileGenerationController controller;

  @override
  void initState() {
    super.initState();
    controller = MobileGenerationController(ref);
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: ListenableBuilder(
        listenable: controller,
        builder: (context, _) => MobileGenerationGestures(
          onPointerDown: (event) =>
              controller.handleWorkspacePointerDown(context, event),
          onPointerMove: controller.handleWorkspacePointerMove,
          onPointerUp: controller.handleWorkspacePointerUp,
          onPointerCancel: controller.handleWorkspacePointerCancel,
          onScrollNotification: controller.handleWorkspaceScrollNotification,
          onDragClaimNotification:
              controller.handleWorkspaceDragClaimNotification,
          pointerActive: controller.workspacePointerActive,
          dragOffset: controller.workspaceDragFeedback,
          child: Builder(
            builder: (context) => GestureDetector(
              key: const ValueKey('drag-consumer'),
              behavior: HitTestBehavior.opaque,
              onPanStart: (_) {
                if (widget.childClaimsDrag) {
                  const DragClaimNotification().dispatch(context);
                }
              },
              child: const SizedBox.expand(),
            ),
          ),
        ),
      ),
    );
  }
}

class _ControllerHarness extends ConsumerStatefulWidget {
  const _ControllerHarness({
    this.showQueueAction = false,
    this.showDock = false,
  });

  final bool showQueueAction;
  final bool showDock;

  @override
  ConsumerState<_ControllerHarness> createState() => _ControllerHarnessState();
}

class _ControllerHarnessState extends ConsumerState<_ControllerHarness> {
  late final MobileGenerationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = MobileGenerationController(ref);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: widget.showDock
            ? StudioDock(
                controller: _controller,
                data: const MobileGenerationViewData(
                  batchStatus: (
                    isPreparing: false,
                    isGenerating: false,
                    currentImage: 0,
                    totalImages: 0,
                  ),
                  cooldownRemainingSeconds: 0,
                  isPromptMaximized: false,
                  isSelectionMode: false,
                  isFixedTagsOverlayVisible: false,
                  keyboardVisible: false,
                  isGenerating: false,
                  isLauncherGenerating: false,
                  requiresLogin: false,
                  showRandomTools: false,
                  isUpscaleMode: false,
                ),
              )
            : ElevatedButton(
                onPressed: () => unawaited(_controller.generate(context)),
                child: Text(
                  widget.showQueueAction ? 'MOBILE_QUEUE' : 'MOBILE_GENERATE',
                ),
              ),
      ),
    );
  }
}

class _TestReplicationQueueNotifier extends ReplicationQueueNotifier {
  _TestReplicationQueueNotifier({this.resultFor, this.save});

  final EnqueueResult Function(ReplicationTask task)? resultFor;
  final Future<void>? save;
  EnqueueFixture? nextFailure;
  int addCallCount = 0;
  ReplicationTask? addedTask;

  @override
  ReplicationQueueState build() => const ReplicationQueueState();

  @override
  Future<EnqueueResult> addGeneration(
    List<ReplicationTask> tasks, {
    required void Function() validate,
    required void Function(List<ReplicationTask>) onAppending,
  }) async {
    validate();
    final task = tasks.single;
    addCallCount++;
    addedTask = task;
    if (save case final wait?) await wait;
    if (nextFailure case final failure?) {
      nextFailure = null;
      return failure.resolve(tasks);
    }
    if (resultFor case final resultFor?) return resultFor(task);
    state = state.copyWith(tasks: [...state.tasks, task]);
    return EnqueueResult.saved([task.id]);
  }
}

class _ManualQueueExecution extends QueueExecutionNotifier {
  @override
  QueueExecutionState build() => const QueueExecutionState();

  @override
  bool scheduleGeneration(List<ReplicationTask> saved) => false;
}

class _MemoryLocalStorageService extends LocalStorageService {
  _MemoryLocalStorageService(this.values);

  final Map<String, Object?> values;

  @override
  T? getSetting<T>(String key, {T? defaultValue}) {
    return values.containsKey(key) ? values[key] as T? : defaultValue;
  }

  @override
  Future<void> setSetting<T>(String key, T value) async {
    values[key] = value;
  }
}

class _QueueTestComputer extends LocalGenerationController
    with FixtureComputerConnection {
  _QueueTestComputer(super.ref);

  @override
  bool get connected => true;

  @override
  String? get pairingTarget => 'pc';

  @override
  Future<void> persistCanvasSelection(String selection) async {}

  @override
  final models = [
    for (final op in ['txt2img', 'img2img'])
      LocalImageModel.fromJson({
        'id': 'test-model:$op',
        'model_id': 'test-model',
        'operation': op,
        'name': 'Test $op',
        'description': '',
        'canvas': {
          'model': 'test-model',
          'name': 'Test Model',
          'operation': op,
          'bindings': {
            'prompt': 'prompt',
            'negative_prompt': 'negative_prompt',
            if (op == 'img2img') 'image': 'image',
          },
        },
        'composition': {
          'revision': 'v1',
          'model_id': 'test-model',
          'operation': op,
          'family': 'sdxl',
          'references': {'max_count': 0, 'roles': []},
          'loras': {'max_count': 0, 'items': []},
        },
        'inputs': [
          {'id': 'prompt', 'name': 'Prompt', 'type': 'text', 'required': false},
          {
            'id': 'negative_prompt',
            'name': 'Negative',
            'type': 'text',
            'required': false,
          },
          {
            'id': 'width',
            'name': 'Width',
            'type': 'integer',
            'default': 832,
            'required': false,
          },
          {
            'id': 'height',
            'name': 'Height',
            'type': 'integer',
            'default': 1216,
            'required': false,
          },
          if (op == 'img2img')
            {'id': 'image', 'name': 'Image', 'type': 'image', 'required': true},
        ],
        'outputs': [
          {'id': 'result', 'name': 'Image', 'type': 'image', 'default': true},
        ],
      }),
  ];
}
