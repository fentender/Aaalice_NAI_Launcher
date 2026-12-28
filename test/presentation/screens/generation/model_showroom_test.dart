import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mocktail/mocktail.dart';
import 'package:nai_launcher/features/agent/agent/agent.dart';
import 'package:nai_launcher/features/agent/agent/agent_loop.dart';
import 'package:nai_launcher/features/agent/agent/audit/audit_sink.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/agent_tool_permission_controller.dart';
import 'package:nai_launcher/features/library/database/datasources/gallery_data_source.dart';
import 'package:nai_launcher/app/composition/database/database_manager.dart';
import 'package:nai_launcher/app/composition/database/database_providers.dart';
import 'package:nai_launcher/features/agent/agent/permissions/permissions.dart';
import 'package:nai_launcher/features/creation/agent_chat/services/canvas_command.dart';
import 'package:nai_launcher/features/creation/application/canvas_model_operations.dart';
import 'package:nai_launcher/features/creation/application/canvas_generation.dart';
import 'package:nai_launcher/features/generation/application/generation_plan.dart';
import 'package:nai_launcher/features/queue/application/generation_dispatch.dart';
import 'package:nai_launcher/features/creation/application/image_workflow_controller.dart';
import 'package:nai_launcher/features/queue/agent_chat/services/queue_toolbox.dart';
import 'package:nai_launcher/features/queue/data/computer_queue_snapshot.dart';
import 'package:nai_launcher/features/queue/providers/replication_queue_provider.dart';
import 'package:nai_launcher/features/queue/providers/queue_execution_provider.dart';
import 'package:nai_launcher/features/queue/storage/queue_state_storage.dart';
import 'package:nai_launcher/features/queue/storage/replication_queue_storage.dart';
import 'package:nai_launcher/features/queue/data/models/queue/replication_task.dart';
import 'package:nai_launcher/features/settings/providers/notification_settings_provider.dart';
import 'package:image/image.dart' as img;
import 'package:nai_launcher/features/agent/agent_chat/providers/agent_chat_notifier.dart';
import 'package:nai_launcher/features/agent/agent_chat/widgets/agent_chat_tool_widgets.dart';
import 'package:nai_launcher/features/agent/agent_settings/providers/agent_settings_provider.dart';
import 'package:nai_launcher/features/agent/data/models/agent/agent_settings.dart';
import 'package:nai_launcher/features/agent/memory/agent_memory_store.dart';
import 'package:nai_launcher/features/agent/prompt_assistant/models/agent_protocol.dart';
import 'package:nai_launcher/features/prompt/prompt_assistant/providers/prompt_assistant_config_provider.dart';
import 'package:nai_launcher/features/artwork/screens/generation/studio_editor.dart';
import 'package:nai_launcher/features/creation/agent_chat/services/creation_command.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/agent_resource_resolver.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/agent_tool_registry_builder.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/agent_user_question_controller.dart';
import 'package:nai_launcher/features/prompt/data/models/prompt_assistant/prompt_assistant_models.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/generation_image_read_contract.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/generation_workspace_path_resolver.dart';
import 'package:nai_launcher/features/generation/agent_chat/services/local_generation_toolbox.dart';
import 'package:nai_launcher/features/model_catalog/model_recommendations.dart';
import 'package:nai_launcher/features/model_catalog/model_selection.dart';
import 'package:nai_launcher/features/artwork/artwork_repository.dart';
import 'package:nai_launcher/features/prompt/domain/studio_draft.dart';
import 'package:nai_launcher/features/artwork/creation_store.dart';
import 'package:nai_launcher/features/generation/providers/generation/local_workflow_draft.dart';
import 'package:nai_launcher/features/creation/domain/creation_parameters.dart';
import 'package:nai_launcher/features/library/storage/generation_history_box_storage.dart';
import 'dart:typed_data';
import 'package:nai_launcher/features/model_catalog/model_catalog.dart';
import 'package:nai_launcher/features/generation/providers/generation/preview_selection_provider.dart';
import 'package:nai_launcher/features/model_catalog/screens/showroom_sample.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hive_ce_flutter/hive_ce_flutter.dart';
import 'package:nai_launcher/core/constants/storage_keys.dart';
import 'package:nai_launcher/core/constants/api_constants.dart';
import 'package:nai_launcher/features/library/data/models/gallery/nai_image_metadata.dart';
import 'package:nai_launcher/features/library/services/generation_history_storage_service.dart';
import 'package:nai_launcher/infrastructure/storage/local_storage_service.dart';
import 'package:nai_launcher/infrastructure/gateway/local_image_api.dart';
import 'package:nai_launcher/infrastructure/gateway/local_model_resource.dart';
import 'package:nai_launcher/infrastructure/gateway/local_composition.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';

import 'package:nai_launcher/features/generation/providers/generation/local_generation_controller.dart';
import 'package:nai_launcher/features/generation/providers/image_generation_provider.dart';
import 'package:nai_launcher/features/model_catalog/screens/model_showroom.dart';
import '../../../helpers/memory_local_storage.dart';
import '../../../helpers/memory_queue_blob_store.dart';
import '../../../helpers/queue_execution_harness.dart'
    show
        memoryQueueStorageOverrides,
        DisabledNotificationSettingsNotifier,
        MemoryQueueStateStorage,
        MemoryReplicationQueueStorage;
import 'package:nai_launcher/features/queue/storage/replication_queue_blob_store_provider.dart';
import '../../../helpers/approve_agent_tool.dart';
import '../../../helpers/agent_provider_wait.dart';
import '../../../core/agent/agent_loop_test.dart'
    show ScriptedResponse, ScriptedStreamFn;
import '../../../helpers/artwork_chat_capture.dart';
import '../../../helpers/image_generation_test_environment.dart'
    show FixtureComputerConnection;

final _refProvider = Provider<Ref>((ref) => ref);

Ref _makeRef(ProviderContainer container) => container.read(_refProvider);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Hive.openBox<dynamic>(StorageKeys.settingsBox, bytes: Uint8List(0));
  });
  tearDownAll(() async {
    await Hive.close();
  });

  test('作品新版本采用受理时的原图和参考，重开时回执不含媒体', () async {
    final box = _WorkBox();
    final store = CreationStore(box, enabled: true);
    final image = GeneratedImage(
      id: 'parent',
      bytes: _showroomPng,
      width: 1,
      height: 1,
    );
    const origin = LocalImageOrigin(
      'parent',
      'source',
      '',
      false,
      project: 'project',
      revision: 0,
    );
    final canvas = LocalCanvasOperation.fromJson({
      'model': 'm',
      'name': 'M',
      'operation': 'img2img',
      'bindings': {'image': 'image', 'prompt': 'prompt'},
    });
    final reference = Uint8List.fromList([7, 8, 9]);
    final request = LocalWorkflowRequest(
      workflow: 'redraw',
      version: (model: 'm', operation: 'img2img', revision: 'v1'),
      strictMask: false,
      inputs: {'image': _showroomPng, 'prompt': 'submitted'},
      outputs: ['result'],
      conditions: LocalConditions(
        references: [LocalReference('r1', 'style', 0.6, reference)],
      ),
    );
    await store.accept(image, 'project');
    await store.saveSubmission(origin, request, canvas);
    await store.save(
      image,
      CreationProgress(StudioDraft(['edited', '']).encoded),
      CreationEdit.prompt,
    );
    reference[0] = 0;
    final receipt = LocalGenerationReceipt.fromJson({
      'workflow': 'redraw',
      'canvas': canvas.toJson(),
      'inputs': {'prompt': 'submitted'},
      'studioOrigin': origin.toJson(),
      'output_names': {'result': 'Result'},
      'composition': {
        'revision': 'v1',
        'references': [
          {'id': 'r1', 'role': 'style', 'strength': 0.6},
        ],
        'loras': [],
      },
    });
    await store.append('parent', 'project', 0, [
      GeneratedImage(
        id: 'child',
        bytes: _showroomPng,
        width: 1,
        height: 1,
        computerReceipt: receipt,
      ),
    ]);
    final reopened = CreationStore(box, enabled: true);
    final child = (await reopened.progress('child'))!;
    expect(child.operationVersion, request.version);
    expect(child.reference, _showroomPng);
    expect(child.conditions!.references.single.image, [7, 8, 9]);
    expect(StudioDraft.decode(child.prompt).fields.first, 'submitted');
    expect(reopened.find('parent')!.current, 'parent');
    expect(
      (await reopened.image(
        'child',
      )).computerReceipt!.conditions.references.single.image,
      isNull,
    );
  });

  test('作品按电脑回执身份匹配，排除旧云端来源和失败预览', () {
    const cloud = ImageModels.animeDiffusionV4Full;
    GeneratedImage work({
      String? model,
      String? software,
      bool failed = false,
    }) => GeneratedImage(
      id: 'x',
      bytes: Uint8List(0),
      width: 4,
      height: 4,
      kind: failed
          ? GeneratedImageKind.failedStreamSnapshot
          : GeneratedImageKind.completed,
      metadata: NaiImageMetadata(software: software, model: cloud),
      computerReceipt: model == null
          ? null
          : LocalGenerationReceipt.fromJson({
              'workflow': 'primary',
              'inputs': <String, dynamic>{},
              'output_names': <String, String>{},
              'canvas': {
                'model': model,
                'name': 'Same name',
                'operation': 'txt2img',
                'bindings': {'prompt': 'prompt'},
              },
            }),
    );
    final pc = work(model: 'abc', software: 'NovelAI');
    expect(showroomMatches(pc, 'abc'), isTrue);
    expect(showroomMatches(pc, 'def'), isFalse);
    expect(showroomMatches(pc, ''), isFalse);
    expect(showroomMatches(work(model: 'abc', failed: true), 'abc'), isFalse);
    expect(showroomMatches(work(), ''), isFalse);
    final nai = work(software: 'NovelAI');
    expect(showroomMatches(nai, ''), isFalse);
    expect(showroomMatches(nai, 'abc'), isFalse);
  });

  test('外部图选择模型后按项目复开，实际请求携带原图，旧快照不再提交', () async {
    final storage = _WorkStorage();
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        imageGenerationNotifierProvider.overrideWith(_History.new),
        localGenerationProvider.overrideWith(_ShowroomComputer.new),
        generationHistoryStorageServiceProvider.overrideWithValue(storage),
      ],
    );
    addTearDown(container.dispose);
    final pc = container.read(localGenerationProvider) as _ShowroomComputer;
    final photo = GeneratedImage(
      id: 'external',
      width: 64,
      height: 64,
      bytes: Uint8List.fromList([1, 2, 3]),
    );
    final draft = StudioDraft(['trees', 'fog']);
    final work = StudioWork(photo, null, draft, draft);
    expect(work.selected, isNull);
    expect(work.version(draft, pc).available(pc), isFalse);
    final repository = container.read(artworkRepositoryProvider);
    await repository.save(
      work,
      CreationProgress(
        draft.encoded,
        binding: (model: 'illustrious', workflow: 'redraw'),
      ),
      CreationEdit.parameters,
    );
    final saved = await storage.creations.progress(photo.id);
    final reopened = StudioWork(photo, null, draft, draft, progress: saved);
    final version = reopened.version(draft, pc);
    expect(version.workflow!.id, 'illustrious:img2img');
    expect(reopened.model, isEmpty);
    expect(reopened.image.computerReceipt, isNull);
    var accepted = 0;
    Future<GenerationOutcome> submit() =>
        version.submit(container, onSubmitted: () => accepted++);
    expect(await submit(), isA<GenerationRunCompleted>());
    expect(accepted, 1);
    expect(pc.last!.version?.model, 'illustrious');
    expect(pc.last!.version?.operation, 'img2img');
    expect(pc.last!.inputs['image'], photo.bytes);
    expect(pc.last!.inputs['text_1'], 'trees');
    expect(pc.canvas.selection, isNull);
    await repository.save(
      reopened,
      CreationProgress(
        draft.encoded,
        binding: (model: ImageModels.animeDiffusionV4Full, workflow: null),
      ),
      CreationEdit.parameters,
    );
    expect(await submit(), isA<GenerationBusy>());
    expect(accepted, 1);
    final unavailable = reopened.version(draft, pc);
    expect(unavailable.workflow, isNull);
    expect(unavailable.available(pc), isFalse);
    expect(pc.last!.version?.operation, 'img2img');
    expect(pc.canvas.selection, isNull);
  });

  test('助手候选仅显示当前可用资料，点名切换遵从锁，生成只受理一次', () async {
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        localGenerationProvider.overrideWith(_ShowroomComputer.new),
      ],
    );
    addTearDown(container.dispose);
    final pc = container.read(localGenerationProvider) as _ShowroomComputer;
    pc.publish();
    final options = ModelOptions(pc, 'txt2img');
    var current = true;
    final applied = <String>[];
    var generated = 0;
    List<SuggestedModel> cards = [];
    CreationCommand command(String instruction) => CreationCommand(
      instruction: instruction,
      current: () => current,
      parameters: () =>
          CreationParameters.local(pc.models.first, const {}, locks: {'model'}),
      options: options,
      recommend: (items) => cards = items,
      describe: () => {},
      apply: (_) async => true,
      editPrompt: (_, _) async => true,
      selectModel: (id) async {
        applied.add(id);
        return true;
      },
      generate: (_) async {
        generated++;
        return const GenerationRunCompleted();
      },
    );
    final tools = {for (final t in command("推荐适合角色的插画模型").tools()) t.name: t};
    final preview = tools['preview_generation_models']!;
    expect(
      describeAgentToolPermission(preview.name).operation,
      AgentPermissionOperation.read,
    );
    expect(
      describeAgentToolPermission('update_generation_target').operation,
      AgentPermissionOperation.update,
    );
    expect(
      describeAgentToolPermission('submit_generation_target').mayConsumeAnlas,
      isFalse,
    );
    await preview.execute('1', {
      'items': [
        {'id': 'unknown', 'reason': '不存在'},
        {'id': 'illustrious', 'reason': '支持角色插画', 'theme': 'city'},
        {'id': 'illustrious', 'reason': '重复'},
      ],
    });
    expect(cards.single.sample, 'city-thumb');
    expect(cards.single.model.averageMs, 4000);
    expect(applied, isEmpty);
    expect(generated, 0);
    expect(
      (await tools['submit_generation_target']!.execute('advice', {})).isError,
      isTrue,
    );
    expect(generated, 0);
    final actions = {
      for (final t in command("切至 illustrious 并生成").tools()) t.name: t,
    };
    final update = actions['update_generation_target']!;
    await update.execute('2', {'model': 'illustrious'});
    expect(applied, isEmpty);
    const desired = {
      'model': 'illustrious',
      'explicit_locked': ['model'],
    };
    expect((await update.execute('forged', desired)).isError, isTrue);
    expect(applied, isEmpty);
    expect(
      (await executeApprovedAgentTool(update, '3', desired)).isError,
      isFalse,
    );
    expect(applied, ['illustrious']);
    expect(generated, 0);
    final submit = actions['submit_generation_target']!;
    await submit.execute('4', {});
    await submit.execute('5', {});
    expect(generated, 1);
    current = false;
    expect((await preview.execute('6', {'items': []})).isError, isTrue);
  });

  test('普通助手提交已确认快照，同时保留提交后用户修改的提示词', () async {
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        localGenerationProvider.overrideWith(_SharedCanvasComputer.new),
      ],
    );
    addTearDown(container.dispose);
    final ref = _makeRef(container);
    final params = container.read(generationParamsNotifierProvider.notifier);
    params.updatePrompt('旧正向');
    params.updateNegativePrompt('旧负向');
    final flow = container.read(imageWorkflowControllerProvider.notifier);
    expect(await flow.loadSourceImage((_) async => _showroomPng), isTrue);
    final computer =
        container.read(localGenerationProvider) as _SharedCanvasComputer;
    await _connectSharedCanvas(computer);
    computer.externalPromptDuringSelection = '用户并发提示词';
    final toolbox = LocalGenerationToolbox(
      ref,
      activeSessionId: () => 'shared-canvas-test',
      onPairingRejected: (_) async {},
      resolver: AgentResourceResolver(ref),
      readAttachedImage: (_) => null,
      readContract: GenerationImageReadContract(
        GenerationWorkspacePathResolver(),
      ),
    );
    final run = toolbox.tools().firstWhere(
      (tool) => tool.name == 'run_local_generation',
    );

    const inputs = {
      'model_id': 'illustrious',
      'operation': 'txt2img',
      'revision': 'example',
      'inputs': {'text_1': '新正向', 'text_2': '新负向'},
    };
    expect(
      (await run.execute('unapproved-source-suspension', inputs)).isError,
      isTrue,
    );
    expect(
      (await run.execute('independent-fallback', {
        ...inputs,
        'target': 'independent',
      })).isError,
      isTrue,
    );
    expect(computer.submissions, isEmpty);
    final result = await executeApprovedAgentTool(
      run,
      'shared-canvas-prompts',
      inputs,
    );

    expect(result.isError, isFalse, reason: result.details.toString());
    expect(computer.submissions, hasLength(1));
    expect(computer.submissions.single['text_1'], '新正向');
    expect(computer.submissions.single['text_2'], '新负向');
    expect(container.read(generationParamsNotifierProvider).prompt, '用户并发提示词');
    expect(
      container.read(imageWorkflowControllerProvider).sourceSuspended,
      isTrue,
    );
    expect(
      container.read(generationParamsNotifierProvider).sourceImage,
      _showroomPng,
    );

    final deliver = toolbox.tools().firstWhere(
      (tool) => tool.name == 'deliver_local_generation_images',
    );
    const candidates = ['second-output', 'first-output'];
    final failure = await deliver.execute('deliver-original', {
      'resources': candidates,
    });
    expect(failure.isError, isTrue);
    expect(failure.details['resources'], candidates);
    final retryId = failure.details['retry_delivery_id'];
    expect(retryId, isA<String>());
    final rejected = await deliver.execute('deliver-replaced', {
      'retry_delivery_id': retryId,
      'resources': ['different-output'],
    });
    expect(rejected.isError, isTrue);
    expect(computer.deliveries, hasLength(1));
    final retried = await deliver.execute('deliver-new-call', {
      'retry_delivery_id': retryId,
    });
    expect(retried.isError, isFalse);
    expect(computer.deliveries, hasLength(2));
    expect(computer.deliveries.last.$1, computer.deliveries.first.$1);
    expect(computer.deliveries.last.$2, candidates);
    expect(computer.submissions, hasLength(1));
    final independent = await run.execute('independent-redraw', {
      'model_id': 'illustrious',
      'operation': 'img2img',
      'revision': 'example',
      'target': 'independent',
      'inputs': {
        'text_1': '处理候选',
        'image': {'resource': 'original-candidate'},
      },
    });
    expect(
      independent.isError,
      isFalse,
      reason: independent.details.toString(),
    );
    expect(computer.independentInputs.single['image'], {
      'resource': 'original-candidate',
    });
    expect(container.read(generationParamsNotifierProvider).prompt, '用户并发提示词');
  });

  test('Agent 入队审批冻结原请求，等待期间编辑不替换快照', () async {
    final queue = _CaptureAgentQueue();
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        localGenerationProvider.overrideWith(_SharedCanvasComputer.new),
        replicationQueueNotifierProvider.overrideWith(() => queue),
      ],
    );
    addTearDown(container.dispose);
    final computer =
        container.read(localGenerationProvider) as _SharedCanvasComputer;
    await _connectSharedCanvas(computer);
    await computer.canvas.selectCanvas('illustrious');
    final prompts = container.read(generationParamsNotifierProvider.notifier);
    prompts.updatePrompt('first canvas prompt');
    computer.canvas.editConditions(
      const LocalConditions(loras: [LocalLora('detail', .6, .5)]),
    );
    final tool = QueueToolbox(
      _makeRef(container),
      QueueControlRuntime(),
      activeSessionId: () => 'queue-approval-session',
    ).enqueueCurrentCanvas();
    expect((await tool.execute('unapproved', {})).isError, isTrue);
    expect(queue.accepted, isEmpty);
    final declined = await executeApprovedAgentTool(
      tool,
      'declined',
      {},
      approve: false,
    );
    expect(declined.isError, isTrue);
    expect(queue.accepted, isEmpty);
    Map<String, dynamic>? approved;
    final result = await executeApprovedAgentTool(
      tool,
      'snapshot',
      {},
      onApproval: (request) {
        approved = request.args;
        prompts.updatePrompt('second canvas prompt');
        computer.canvas.editConditions(
          const LocalConditions(loras: [LocalLora('detail', .9, .8)]),
        );
      },
    );
    expect(result.isError, isFalse, reason: result.details.toString());
    final task = queue.accepted.single.task;
    final frozen = queuedComputerSnapshot(task.generationSnapshot)!;
    expect(approved!.containsKey('workflow'), isFalse);
    expect(approved!['model'], 'Illustrious');
    expect(approved!['computer'], computer.pairingTarget);
    expect(approved!['inputs'], frozen['inputs']);
    expect(approved!['version'], frozen['version']);
    expect(approved!['definition_revision'], frozen['definitionRevision']);
    expect(approved!['conditions'], frozen['conditions']);
    expect(frozen['conditions']['loras'], [
      {'id': 'detail', 'strength_model': .6, 'strength_clip': .5},
    ]);
    expect(computer.canvas.conditions.loras.single.model, .9);
    expect(frozen['inputs']['text_1'], 'first canvas prompt');
    expect(
      container.read(generationParamsNotifierProvider).prompt,
      'second canvas prompt',
    );
    expect(result.details['task_id'], task.id);
  });

  test('非连续批次精确组合，不足时不多发也不少发', () {
    expect(splitImageCount(6, {3, 4}.contains), [3, 3]);
    expect(() => splitImageCount(3, {2}.contains), throwsFormatException);
    expect(() => splitImageCount(51, (_) => true), throwsFormatException);
  });

  for (final (mode, variant, denied) in [
    (AgentPermissionMode.askBeforeSensitiveActions, 'count', false),
    (AgentPermissionMode.askBeforeSensitiveActions, 'plans', false),
    (AgentPermissionMode.autopilot, 'defer', false),
    (AgentPermissionMode.safe, 'count', true),
    (AgentPermissionMode.askBeforeSensitiveActions, 'readOnly', true),
    (AgentPermissionMode.autopilot, 'confirmQueue', true),
    (AgentPermissionMode.askBeforeSensitiveActions, 'artwork', true),
  ]) {
    testWidgets('画板统一裁决 $mode $variant', (tester) async {
      final container = ProviderContainer(
        overrides: [
          ...memoryQueueStorageOverrides(),
          notificationSettingsNotifierProvider.overrideWith(
            DisabledNotificationSettingsNotifier.new,
          ),
          replicationQueueBlobStoreProvider.overrideWithValue(
            memoryQueueBlobStore(),
          ),
          localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
          localGenerationProvider.overrideWith(_BatchComputer.new),
        ],
      );
      addTearDown(container.dispose);
      final pc = container.read(localGenerationProvider) as _BatchComputer;
      await tester.runAsync(() async {
        await _connectSharedCanvas(pc);
        await pc.canvas.selectCanvas('illustrious');
      });
      late WidgetRef scope;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: Consumer(
            builder: (_, ref, _) {
              scope = ref;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.runAsync(() async {
        if (variant == 'artwork') {
          container
              .read(generationParamsNotifierProvider.notifier)
              .updatePrompt('existing draft');
        }
        final command = canvasCommand(
          scope,
          '生成',
          mounted: () => scope.context.mounted,
          updated: () {},
        )!;
        final ref = _makeRef(container);
        final registry =
            AgentToolRegistryBuilder(
              ref: ref,
              workspaceDir: Directory.current.path,
              skills: const {},
              skillDiagnostics: const [],
              reloadSkills: () async => 0,
              resourceResolver: AgentResourceResolver(ref),
              queueRuntime: QueueControlRuntime(),
              activeSessionId: () => 'canvas-permission',
              isMounted: () => scope.context.mounted,
              messages: () => const [],
              questionController: AgentUserQuestionController(
                onChanged: (_) {},
              ),
            ).build(
              creation: command,
              permissionMode: mode,
              artwork: variant == 'artwork',
              domainOverrides: {
                if (variant == 'readOnly')
                  AgentPermissionDomain.generationQueue:
                      AgentAccessMode.readOnly,
                if (variant == 'confirmQueue')
                  AgentPermissionDomain.generationQueue:
                      AgentAccessMode.askBeforeWrite,
              },
            );
        final tools = {
          for (final tool in registry.dispatchTools) tool.name: tool,
        };
        var approvals = 0;
        Future<bool> call(
          String name,
          String id,
          Map<String, dynamic> args,
        ) async {
          final result = await executeApprovedAgentTool(
            tools[name]!,
            id,
            args,
            registry: registry,
            approve: false,
            onApproval: (_) => approvals++,
          );
          return result.isError;
        }

        expect(
          await call('set_creation_prompt', 'edit', {'positive': 'base'}),
          mode == AgentPermissionMode.safe || variant == 'artwork',
        );
        final args = variant == 'plans'
            ? {
                'plans': [
                  {'positive': 'A', 'count': 2},
                  {'positive': 'B', 'count': 2},
                ],
              }
            : {'count': 4, if (variant == 'defer') 'defer': true};
        expect(await call('submit_generation_target', 'submit', args), denied);
        expect(approvals, switch (variant) {
          'artwork' => 2,
          'confirmQueue' => 1,
          _ => 0,
        });
        if (!denied && variant != 'defer') {
          await pc.settled.future.timeout(const Duration(seconds: 3));
          expect(
            pc.received.map((input) => input['text_1']),
            variant == 'plans' ? ['A', 'A', 'B', 'B'] : List.filled(4, 'base'),
          );
        } else {
          expect(pc.received, isEmpty);
          expect(
            container.read(replicationQueueNotifierProvider).count,
            denied ? 0 : 4,
          );
        }
        if (!denied) {
          expect(
            await call('submit_generation_target', 'repeat', args),
            isTrue,
          );
        }
      });
    });
  }

  testWidgets('模型看到独立方案、草稿及长期记忆各自的范围', (tester) async {
    final workspace = Directory('tool/.tmp')..createSync(recursive: true);
    final support = workspace.createTempSync('canvas-prompt-context-');
    final requests = <AgentChatRequest>[];
    final replies = <AgentWireToolCallDone>[
      const AgentWireToolCallDone(
        id: 'variants',
        name: 'submit_generation_target',
        arguments: {
          'defer': true,
          'plans': [
            {'positive': 'B'},
            {'positive': 'C'},
          ],
        },
      ),
      const AgentWireToolCallDone(
        id: 'edit',
        name: 'set_creation_prompt',
        arguments: {'positive': 'D'},
      ),
      const AgentWireToolCallDone(
        id: 'inherit',
        name: 'submit_generation_target',
        arguments: {
          'defer': true,
          'plans': [
            {},
            {'positive': 'E'},
          ],
        },
      ),
    ];
    var turn = 0;
    final container = ProviderContainer(
      overrides: [
        ...memoryQueueStorageOverrides(),
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        localGenerationProvider.overrideWith(_BatchComputer.new),
        agentSettingsProvider.overrideWith(
          () => AgentSettingsNotifier(
            supportDirectory: support,
            workspaceDirectory: support,
            environment: const {},
          ),
        ),
        agentChatNotifierProvider.overrideWith(
          () => AgentChatNotifier(
            supportDir: support,
            workspaceDir: support,
            presetSkills: const [],
            completeRequest: (request) async* {
              requests.add(request);
              if (requests.length.isOdd) {
                yield replies[turn++];
                yield const AgentWireFinish(stopReason: StopReason.toolUse);
              } else {
                yield const AgentWireTextDelta('Done');
                yield const AgentWireFinish(stopReason: StopReason.stop);
              }
            },
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    late WidgetRef scope;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: Consumer(
          builder: (_, ref, _) {
            scope = ref;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    await tester.runAsync(() async {
      final pc = container.read(localGenerationProvider) as _BatchComputer;
      await _connectSharedCanvas(pc);
      await pc.canvas.selectCanvas('illustrious');
      final prompts = container.read(generationParamsNotifierProvider.notifier);
      prompts.updatePrompt('A');
      final chat = container.read(agentChatNotifierProvider.notifier);
      await waitForChatAndSettings(container, agentChatNotifierProvider);
      final config = container.read(promptAssistantConfigProvider.notifier);
      await config.upsertProvider(ProviderPreset.deepseek.createConfig());
      await config.upsertModel(
        const ModelConfig(
          providerId: 'deepseek',
          name: 'deepseek-chat',
          displayName: 'DeepSeek Chat',
          forTask: AssistantTaskType.chat,
        ),
      );
      final settings = container.read(agentSettingsProvider.notifier);
      await settings.setModelReference(
        const AgentModelReference(
          providerId: 'deepseek',
          model: 'deepseek-chat',
        ),
      );
      await chat.setPermissionMode(AgentPermissionMode.autopilot);
      for (final request in ['保存 B 和 C 两套方案', '只把草稿改成 D', '保存草稿方案及独立方案 E']) {
        expect(
          await chat.sendCreation(
            canvasCommand(
              scope,
              request,
              mounted: () => scope.context.mounted,
              updated: () {},
            )!,
          ),
          isTrue,
        );
      }
      expect(requests, hasLength(6));
      Map<String, dynamic> target(AgentChatRequest request) {
        const prefix = 'Target data: ';
        final line = request.messages
            .whereType<UserMessage>()
            .last
            .text
            .split('\n')
            .singleWhere((line) => line.startsWith(prefix));
        return jsonDecode(line.substring(prefix.length))
            as Map<String, dynamic>;
      }

      final targets = [
        for (final index in [0, 2, 4]) target(requests[index]),
      ];
      expect(targets.map((data) => data['positive']), ['A', 'A', 'D']);
      final edit = requests[3].messages.whereType<ToolResultMessage>().last;
      expect(edit.details, containsPair('positive', 'D'));
      final queue = container.read(replicationQueueNotifierProvider).tasks;
      expect(queue.map((task) => task.prompt), ['B', 'C', 'D', 'E']);
      expect(container.read(generationParamsNotifierProvider).prompt, 'D');
      expect(
        container.read(agentMemoryStoreAtProvider(support.path)).list(''),
        isEmpty,
      );
      final tools = {for (final tool in requests.first.tools) tool.name: tool};
      expect(tools.keys, contains('search_memory'));
      expect(
        targets.first['positive_context'],
        contains('before prompt expansion'),
      );
      expect(
        tools['set_creation_prompt']!.description,
        contains('Queued tasks'),
      );
      expect(
        tools['submit_generation_target']!.description,
        contains('only to their plan'),
      );
    });
  });

  testWidgets('画板提交拒绝原因同时出现在模型消息和展开的结果卡片', (tester) async {
    final workspace = Directory('tool/.tmp')..createSync(recursive: true);
    final support = workspace.createTempSync('canvas-submit-');
    addTearDown(() => support.deleteSync(recursive: true));
    late ProviderContainer container;
    final results = <String, ToolResultMessage>{};
    const calls = [
      'preview-first',
      'preview-repeat',
      null,
      'draft-first',
      null,
      'parameter-first',
      null,
      'normal',
      'normal-repeat',
      null,
    ];
    var reply = 0;
    container = ProviderContainer(
      overrides: [
        ...memoryQueueStorageOverrides(),
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        localGenerationProvider.overrideWith(_BatchComputer.new),
        agentSettingsProvider.overrideWith(
          () => AgentSettingsNotifier(
            supportDirectory: support,
            workspaceDirectory: support,
            environment: const {},
          ),
        ),
        agentChatNotifierProvider.overrideWith(
          () => AgentChatNotifier(
            supportDir: support,
            workspaceDir: support,
            presetSkills: const [],
            completeRequest: (request) async* {
              for (final item
                  in request.messages.whereType<ToolResultMessage>()) {
                results[item.toolCallId] = item;
              }
              final id = calls[reply++];
              if (id == 'preview-first') {
                container
                    .read(generationPreviewSelectionProvider.notifier)
                    .select('another-preview');
              }
              if (id == 'draft-first') {
                container
                    .read(generationParamsNotifierProvider.notifier)
                    .updatePrompt('private fixture draft');
              }
              if (id == 'parameter-first') {
                container
                    .read(generationParamsNotifierProvider.notifier)
                    .updateSeed(24680);
              }
              if (id != null) {
                yield AgentWireToolCallDone(
                  id: id,
                  name: 'submit_generation_target',
                  arguments: const {'defer': true},
                );
                yield const AgentWireFinish(stopReason: StopReason.toolUse);
              } else {
                yield const AgentWireTextDelta('Done');
                yield const AgentWireFinish(stopReason: StopReason.stop);
              }
            },
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    late WidgetRef scope;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: Consumer(
          builder: (_, ref, _) {
            scope = ref;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    await tester.runAsync(() async {
      final pc = container.read(localGenerationProvider) as _BatchComputer;
      await _connectSharedCanvas(pc);
      await pc.canvas.selectCanvas('illustrious');
      container
          .read(generationParamsNotifierProvider.notifier)
          .updatePrompt('opening draft');
      final chat = container.read(agentChatNotifierProvider.notifier);
      await waitForChatAndSettings(container, agentChatNotifierProvider);
      final config = container.read(promptAssistantConfigProvider.notifier);
      await config.upsertProvider(ProviderPreset.deepseek.createConfig());
      await config.upsertModel(
        const ModelConfig(
          providerId: 'deepseek',
          name: 'deepseek-chat',
          displayName: 'DeepSeek Chat',
          forTask: AssistantTaskType.chat,
        ),
      );
      await container
          .read(agentSettingsProvider.notifier)
          .setModelReference(
            const AgentModelReference(
              providerId: 'deepseek',
              model: 'deepseek-chat',
            ),
          );
      await chat.setPermissionMode(AgentPermissionMode.autopilot);
      for (final count in [0, 0, 0, 1]) {
        final command = canvasCommand(
          scope,
          '保存画板方案',
          mounted: () => scope.context.mounted,
          updated: () {},
        )!;
        expect(await chat.sendCreation(command), isTrue);
        expect(container.read(replicationQueueNotifierProvider).count, count);
      }
      expect(pc.received, isEmpty);
    });
    Map<String, dynamic> payload(String id) =>
        jsonDecode(
              results[id]!.content
                  .whereType<ToolResultTextContent>()
                  .single
                  .text,
            )
            as Map<String, dynamic>;
    expect(results['normal']!.isError, isFalse);
    expect(payload('normal')['accepted'], isTrue);
    expect(payload('preview-first')['code'], 'canvas_preview_changed');
    expect(payload('preview-repeat')['code'], 'canvas_submission_blocked');
    expect(
      payload('preview-repeat')['previous_code'],
      'canvas_preview_changed',
    );
    expect(payload('draft-first')['code'], 'canvas_prompt_changed');
    expect(payload('parameter-first')['code'], 'canvas_parameters_changed');
    expect(
      payload('draft-first')['message'],
      isNot(contains('private fixture draft')),
    );
    expect(payload('normal-repeat')['code'], 'canvas_already_submitted');
    for (final id in [
      'preview-first',
      'preview-repeat',
      'draft-first',
      'parameter-first',
      'normal-repeat',
    ]) {
      final cardResult = container
          .read(agentChatNotifierProvider)
          .messages
          .whereType<ToolResultMessage>()
          .singleWhere((item) => item.toolCallId == id);
      expect(cardResult.isError, isTrue);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: AgentChatToolResultTile(
              key: ValueKey(id),
              result: cardResult,
              nested: true,
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(ValueKey('agent-tool-result-$id')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(ValueKey('agent-tool-result-details-$id')),
          matching: find.textContaining(
            payload(id)['message'] as String,
            findRichText: true,
          ),
        ),
        findsOneWidget,
      );
    }
  });

  testWidgets('模型收到计划预检错误后修正，整组只入队一次', (tester) async {
    final container = ProviderContainer(
      overrides: [
        ...memoryQueueStorageOverrides(),
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        localGenerationProvider.overrideWith(_BatchComputer.new),
      ],
    );
    addTearDown(container.dispose);
    final pc = container.read(localGenerationProvider) as _BatchComputer;
    pc.positiveOnlyAvailable = true;
    await tester.runAsync(() async {
      await _connectSharedCanvas(pc);
      await pc.canvas.selectCanvas('illustrious');
    });
    late WidgetRef scope;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: Consumer(
          builder: (_, ref, _) {
            scope = ref;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    await tester.runAsync(() async {
      CreationCommand newCommand() =>
          canvasCommand(scope, '保存两套方案', mounted: () => true, updated: () {})!;
      final ref = _makeRef(container);
      final builder = AgentToolRegistryBuilder(
        ref: ref,
        workspaceDir: Directory.current.path,
        skills: const {},
        skillDiagnostics: const [],
        reloadSkills: () async => 0,
        resourceResolver: AgentResourceResolver(ref),
        queueRuntime: QueueControlRuntime(),
        activeSessionId: () => 'plan-correction',
        isMounted: () => true,
        messages: () => const [],
        questionController: AgentUserQuestionController(onChanged: (_) {}),
      );
      final command = newCommand();
      final registry = builder.build(
        creation: command,
        permissionMode: AgentPermissionMode.autopilot,
      );
      final audit = MemoryAgentAuditSink();
      final permission = AgentToolPermissionController(
        auditSink: audit,
        estimateAnlas: (_, _) async => null,
        describeFileTargets: (_, _) => const [],
        chargeConfirmThreshold: () => null,
        isMounted: () => true,
        onApprovalChanged: (request) => expect(request, isNull),
      )..configure(registry);
      addTearDown(permission.dispose);
      ToolCallContent call(
        String id, {
        Map<String, Object> overrides = const {},
      }) => ToolCallContent(
        id: id,
        name: 'submit_generation_target',
        arguments: {
          'defer': true,
          'plans': [
            {'positive': 'A', 'negative': ''},
            {'model': 'positive-only', 'positive': 'B', ...overrides},
          ],
        },
      );
      final scripted = ScriptedStreamFn([
        ScriptedResponse(
          stopReason: StopReason.toolUse,
          toolCalls: [
            call('invalid', overrides: {'negative': 'blur'}),
          ],
        ),
        ScriptedResponse(
          stopReason: StopReason.toolUse,
          toolCalls: [
            call('empty', overrides: {'positive': ''}),
          ],
        ),
        ScriptedResponse(
          stopReason: StopReason.toolUse,
          toolCalls: [
            call(
              'scalar',
              overrides: {
                'values': {'steps': 99},
              },
            ),
          ],
        ),
        ScriptedResponse(
          stopReason: StopReason.toolUse,
          toolCalls: [
            call(
              'lora',
              overrides: {
                'loras': [
                  {'id': 'unpublished', 'strength_model': 1},
                ],
              },
            ),
          ],
        ),
        ScriptedResponse(
          stopReason: StopReason.toolUse,
          toolCalls: [
            call(
              'batch-field',
              overrides: {
                'values': {'batch_size': 2},
              },
            ),
          ],
        ),
        ScriptedResponse(
          stopReason: StopReason.toolUse,
          toolCalls: [
            call('schema-count', overrides: {'count': 0}),
          ],
        ),
        ScriptedResponse(
          stopReason: StopReason.toolUse,
          toolCalls: [
            call('schema-type', overrides: {'negative': false}),
          ],
        ),
        ScriptedResponse(
          stopReason: StopReason.toolUse,
          toolCalls: [
            call('schema-key', overrides: {'unknown': 1}),
          ],
        ),
        ScriptedResponse(
          stopReason: StopReason.toolUse,
          toolCalls: [call('corrected')],
        ),
        ScriptedResponse(
          stopReason: StopReason.toolUse,
          toolCalls: [call('duplicate')],
        ),
        ScriptedResponse(),
      ]);
      final queueSizes = <int>[];
      final modelMessages = <List<ToolResultMessage>>[];
      Future<void> run(
        CreationCommand active,
        AgentToolRegistry tools,
        ScriptedStreamFn model,
      ) => runAgentLoop(
        [UserMessage.text(active.instruction)],
        AgentContext(
          systemPrompt: '',
          messages: [],
          tools: tools.dispatchTools,
        ),
        AgentLoopConfig(
          model: const Model(
            id: 'test',
            name: 'test',
            api: 'test',
            provider: 'test',
          ),
          convertToLlm: (messages) async => messages,
          beforeToolCall: permission.beforeToolCall,
        ),
        (event) async {
          active.observeEdit(event);
          if (event is AgentEventToolExecutionEnd) {
            queueSizes.add(
              container.read(replicationQueueNotifierProvider).count,
            );
          }
        },
        null,
        (llm, context, [options]) {
          modelMessages.add(
            context.messages.whereType<ToolResultMessage>().toList(),
          );
          return model.fn(llm, context, options);
        },
      );
      await run(command, registry, scripted);
      final error = modelMessages[1].singleWhere(
        (m) => m.toolCallId == 'invalid',
      );
      expect(error.isError, isTrue);
      expect(
        jsonDecode((error.content.single as ToolResultTextContent).text),
        containsPair('plan_index', 2),
      );
      expect(
        error.details,
        allOf(
          containsPair('code', 'unsupported_parameter'),
          containsPair('model', 'positive-only'),
          containsPair('operation', 'txt2img'),
          containsPair('field', 'negative'),
          containsPair('accepted', false),
          containsPair('retryable', true),
        ),
      );
      final empty = modelMessages[2].singleWhere(
        (m) => m.toolCallId == 'empty',
      );
      expect(
        empty.details,
        allOf(
          containsPair('field', 'positive'),
          containsPair('accepted', false),
          containsPair('retryable', true),
        ),
      );
      for (final (index, id, field) in [
        (3, 'scalar', 'steps'),
        (4, 'lora', 'loras'),
        (5, 'batch-field', 'values.batch_size'),
      ]) {
        final rejected = modelMessages[index].singleWhere(
          (m) => m.toolCallId == id,
        );
        expect(
          rejected.details,
          allOf(
            containsPair('field', field),
            containsPair('plan_index', 2),
            containsPair('accepted', false),
            containsPair('retryable', true),
          ),
        );
      }
      for (final (index, id, path, constraint) in [
        (6, 'schema-count', 'plans[1].count', {'minimum': 1}),
        (7, 'schema-type', 'plans[1].negative', {'type': 'string'}),
        (8, 'schema-key', 'plans[1].unknown', {'additionalProperties': false}),
      ]) {
        final rejected = modelMessages[index].singleWhere(
          (m) => m.toolCallId == id,
        );
        expect(rejected.isError, isTrue);
        final payload = jsonDecode(
          (rejected.content.single as ToolResultTextContent).text,
        );
        expect(payload, containsPair('code', 'invalid_tool_arguments'));
        expect(payload, containsPair('field', path));
        expect(payload, containsPair('plan_index', 2));
        expect(payload, containsPair('constraint', constraint));
        expect(payload, containsPair('accepted', false));
        expect(payload, containsPair('retryable', true));
      }
      expect(queueSizes, [0, 0, 0, 0, 0, 0, 0, 0, 2, 2]);
      final tasks = container.read(replicationQueueNotifierProvider).tasks;
      final inputs = await Future.wait([
        for (final task in tasks)
          decodeComputerQueueSnapshot(
            task.generationSnapshot!,
            container.read(replicationQueueBlobStoreProvider),
          ),
      ]);
      expect(inputs.first.inputs, containsPair('text_2', ''));
      expect(inputs.last.inputs, isNot(contains('text_2')));
      expect(
        audit.events.map((event) => event.id),
        isNot(contains('schema-count.decision')),
      );

      for (final caseName in ['same-batch', 'same-id', 'hidden']) {
        final active = newCommand();
        final scopedRegistry = builder.build(
          creation: active,
          permissionMode: caseName == 'hidden'
              ? AgentPermissionMode.safe
              : AgentPermissionMode.autopilot,
        );
        permission.configure(scopedRegistry);
        final invalid = call(caseName, overrides: {'count': 0});
        final followup = call(
          caseName == 'same-id' ? caseName : '$caseName-next',
        );
        modelMessages.clear();
        queueSizes.clear();
        await run(
          active,
          scopedRegistry,
          ScriptedStreamFn([
            ScriptedResponse(
              stopReason: StopReason.toolUse,
              toolCalls: [invalid, if (caseName == 'same-batch') followup],
            ),
            if (caseName != 'same-batch')
              ScriptedResponse(
                stopReason: StopReason.toolUse,
                toolCalls: [followup],
              ),
            ScriptedResponse(),
          ]),
        );
        final results = modelMessages.last;
        expect(results.last.isError, isTrue, reason: caseName);
        if (caseName == 'hidden') {
          expect(results.first.details, isNot(contains('retryable')));
          expect(
            audit.events.map((event) => event.id),
            contains('hidden.decision'),
          );
        } else {
          expect(
            results.last.details,
            containsPair('code', 'duplicate_submission'),
          );
        }
        expect(queueSizes, [2, 2], reason: caseName);
      }
      expect(pc.received, isEmpty);
    });
  });

  for (final action in ['追加', '暂停', '取消当前', '取消剩余', '仅保存', '编辑待执行', '混合追加']) {
    test('手动生成两张，执行时编辑并用智能体$action', () async {
      final container = ProviderContainer(
        overrides: [
          ...memoryQueueStorageOverrides(),
          notificationSettingsNotifierProvider.overrideWith(
            DisabledNotificationSettingsNotifier.new,
          ),
          replicationQueueBlobStoreProvider.overrideWithValue(
            memoryQueueBlobStore(),
          ),
          localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
          localGenerationProvider.overrideWith(_BatchComputer.new),
        ],
      );
      addTearDown(container.dispose);
      final pc = container.read(localGenerationProvider) as _BatchComputer;
      await _connectSharedCanvas(pc);
      await pc.canvas.selectCanvas('illustrious');
      final prompts = container.read(generationParamsNotifierProvider.notifier);
      prompts.updatePrompt('first');
      final ops = container.read(canvasModelOperationsProvider);
      final dispatch = container.read(generationDispatchProvider);
      final engine = container.read(queueExecutionNotifierProvider.notifier);
      final mixed = action == '混合追加';
      final first = await ops.prepareManual(
        ops.beginEdit(),
        mixed ? 3 : 2,
        () => true,
      );
      final queue = container.read(replicationQueueNotifierProvider.notifier);
      final done = Completer<void>();
      container.listen(queueExecutionNotifierProvider, (_, run) {
        if (run.isCompleted && !done.isCompleted) done.complete();
      });
      pc.insert = () async {
        prompts.updatePrompt('new draft');
        if (action == '暂停') await engine.pause();
        if (action == '取消当前') pc.cancelFirst = true;
        final second = ops.prepareVariant(
          ops.beginEdit(),
          const GenerationIntent(count: 2, positive: 'second'),
        );
        final receipt = await dispatch.submit(
          [second],
          agent: true,
          current: () => true,
          defer: action == '仅保存',
        );
        expect(receipt.scheduled, action != '暂停');
        if (mixed) {
          ReplicationTask gallery(String prompt) => queue.preparePromptTask(
            ReplicationTask.create(prompt: prompt, negativePrompt: ''),
          );
          expect((await queue.add(gallery('gallery-single'))).accepted, 1);
          expect(
            (await queue.addAll([
              gallery('gallery-a'),
              gallery('gallery-b'),
            ])).accepted,
            2,
          );
        }
        if (action == '取消剩余') await engine.cancelPending();
        if (action == '编辑待执行') {
          final task = container
              .read(replicationQueueNotifierProvider)
              .tasks[1];
          await container
              .read(replicationQueueNotifierProvider.notifier)
              .updateTask(task.copyWith(prompt: 'changed'));
        }
      };
      await dispatch.submit([first], agent: false, current: () => true);
      if (action == '暂停') {
        await pc.firstSettled.future.timeout(const Duration(seconds: 3));
        expect(container.read(queueExecutionNotifierProvider).isPaused, isTrue);
        expect(pc.received, hasLength(1));
        await engine.resume();
      }
      await done.future.timeout(const Duration(seconds: 3));
      expect(pc.received.map((r) => r['text_1']), [
        'first',
        if (action != '取消剩余') action == '编辑待执行' ? 'changed' : 'first',
        if (mixed) 'first',
        if (action != '取消剩余') ...['second', 'second'],
        if (mixed) ...['gallery-single', 'gallery-a', 'gallery-b'],
      ]);
      expect(container.read(replicationQueueNotifierProvider).count, 0);
      if (action == '取消当前') {
        expect(
          container.read(replicationQueueNotifierProvider).failedTasks,
          isEmpty,
        );
        expect(container.read(queueExecutionNotifierProvider).skippedCount, 1);
        expect(
          container.read(queueExecutionNotifierProvider).completedCount,
          3,
        );
      }
      expect(
        container.read(generationParamsNotifierProvider).prompt,
        'new draft',
      );
    });
  }

  for (final failSave in [false, true]) {
    test('最后一个任务结算时等待追加落盘（失败：$failSave）', () async {
      final storage = _ObservedQueueStorage();
      final container = ProviderContainer(
        overrides: [
          replicationQueueStorageProvider.overrideWithValue(storage),
          queueStateStorageProvider.overrideWithValue(
            MemoryQueueStateStorage(),
          ),
          notificationSettingsNotifierProvider.overrideWith(
            DisabledNotificationSettingsNotifier.new,
          ),
          replicationQueueBlobStoreProvider.overrideWithValue(
            memoryQueueBlobStore(),
          ),
          localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
          localGenerationProvider.overrideWith(_BatchComputer.new),
        ],
      );
      addTearDown(container.dispose);
      final pc = container.read(localGenerationProvider) as _BatchComputer;
      await _connectSharedCanvas(pc);
      await pc.canvas.selectCanvas('illustrious');
      final queue = container.read(replicationQueueNotifierProvider.notifier);
      final dispatch = container.read(generationDispatchProvider);
      final ops = container.read(canvasModelOperationsProvider);
      final existing = queue.preparePromptTask(
        ReplicationTask.create(prompt: 'older'),
      );
      expect((await queue.add(existing)).accepted, 1);
      expect(container.read(queueExecutionNotifierProvider).isIdle, isTrue);
      expect(pc.received, isEmpty);
      final save = Completer<void>();
      addTearDown(() {
        if (!save.isCompleted) save.complete();
      });
      final done = Completer<void>();
      final waiting = Completer<void>();
      Future<EnqueueResult>? adding;
      container.listen(queueExecutionNotifierProvider, (_, run) {
        if (run.completedCount == 2 && adding == null) {
          storage.beforeFirstSave = () async {
            await save.future;
          };
          if (failSave) {
            storage.rejectSave = (tasks) =>
                tasks.any((task) => task.prompt == 'last');
          }
          final extra = queue.preparePromptTask(
            ReplicationTask.create(prompt: 'last'),
          );
          adding = queue.add(extra);
        }
        if (adding != null &&
            run.isReady &&
            run.currentTaskId == null &&
            !waiting.isCompleted) {
          waiting.complete();
        }
        if (run.isCompleted && !done.isCompleted) done.complete();
      });
      final plan = ops.prepareVariant(
        ops.beginEdit(),
        const GenerationIntent(positive: 'new'),
      );
      expect((await dispatch.submit([plan], agent: true)).scheduled, isTrue);
      await waiting.future.timeout(const Duration(seconds: 3));
      expect(pc.received.map((r) => r['text_1']), ['older', 'new']);
      expect(
        container.read(replicationQueueNotifierProvider).unconfirmedEnqueueIds,
        hasLength(1),
      );
      save.complete();
      final result = await adding!.timeout(const Duration(seconds: 3));
      expect(result.queuedTaskIds, hasLength(failSave ? 0 : 1));
      expect(result.startedTaskIds, isEmpty);
      expect(result.withdrawnTaskIds, hasLength(failSave ? 1 : 0));
      await done.future.timeout(const Duration(seconds: 3));
      expect(pc.received.map((r) => r['text_1']), [
        'older',
        'new',
        if (!failSave) 'last',
      ]);
      expect(container.read(replicationQueueNotifierProvider).tasks, isEmpty);
    });
  }

  testWidgets('整组受理前复核无效方案、容量、权限、拒绝和审批后目标变化', (tester) async {
    final container = ProviderContainer(
      overrides: [
        ...memoryQueueStorageOverrides(),
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        localGenerationProvider.overrideWith(_BatchComputer.new),
      ],
    );
    addTearDown(container.dispose);
    final pc = container.read(localGenerationProvider) as _BatchComputer;
    await tester.runAsync(() async {
      await _connectSharedCanvas(pc);
      await pc.canvas.selectCanvas('illustrious');
    });
    late WidgetRef ref;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: Consumer(
          builder: (_, scope, _) {
            ref = scope;
            return const SizedBox();
          },
        ),
      ),
    );
    final prompts = container.read(generationParamsNotifierProvider.notifier);
    prompts.updatePrompt('base');
    for (final scenario in [
      'references',
      'model',
      'capacity',
      'blocked',
      'readOnly',
      'deny',
      'stale',
    ]) {
      final mustAsk = scenario == 'deny' || scenario == 'stale';
      var asked = false;
      final result = await tester.runAsync(() {
        final command = canvasCommand(
          ref,
          '生成方案',
          mounted: () => ref.context.mounted,
          updated: () {},
        )!;
        final tool = command.tools().singleWhere(
          (t) => t.name == 'submit_generation_target',
        );
        return executeApprovedAgentTool(
          tool,
          scenario,
          {
            'plans': [
              {'positive': 'A'},
              {
                'positive': 'B',
                if (scenario == 'references') 'references': [1],
                if (scenario == 'model') 'model': 'missing',
                if (scenario == 'capacity') 'count': 50,
              },
            ],
          },
          domainOverrides: {
            if (scenario == 'blocked')
              AgentPermissionDomain.generationQueue: AgentAccessMode.blocked,
            if (scenario == 'readOnly')
              AgentPermissionDomain.generationQueue: AgentAccessMode.readOnly,
          },
          skipApprovals: !mustAsk,
          approve: scenario != 'deny',
          onApproval: (request) {
            asked = true;
            expect(request.args['batches'], [1, 1]);
            expect((request.args['plans'] as List).map((v) => v['positive']), [
              'A',
              'B',
            ]);
            if (scenario == 'stale') prompts.updatePrompt('later');
          },
        ).timeout(const Duration(seconds: 3));
      });
      expect(asked, mustAsk, reason: scenario);
      expect(result!.isError, isTrue, reason: '$scenario ${result.details}');
      if (scenario == 'stale') {
        expect(result.details['code'], 'canvas_prompt_changed');
        expect(result.details['retryable'], isFalse);
      }
      expect(
        container.read(replicationQueueNotifierProvider).tasks,
        isEmpty,
        reason: scenario,
      );
      expect(pc.received, isEmpty, reason: scenario);
      expect(
        container.read(generationParamsNotifierProvider).prompt,
        scenario == 'stale' ? 'later' : 'base',
      );
    }
  });

  for (final change in [
    '预览刷新',
    '编辑草稿',
    '保存索引时编辑',
    '无变化',
    '取消',
    '换电脑',
    '末项条件失效',
    '媒体落盘时取消',
  ]) {
    testWidgets('一次提交独立方案到电脑，受理期间$change', (tester) async {
      final native = change == '编辑草稿';
      final storage = _ObservedQueueStorage();
      final abort = AbortController();
      final media = _ObservedQueueMedia();
      final blobs = await tester.runAsync(
        () async => memoryQueueBlobStore(media),
      );
      final container = ProviderContainer(
        overrides: [
          queueStateStorageProvider.overrideWithValue(
            MemoryQueueStateStorage(),
          ),
          replicationQueueStorageProvider.overrideWithValue(storage),
          notificationSettingsNotifierProvider.overrideWith(
            DisabledNotificationSettingsNotifier.new,
          ),
          replicationQueueBlobStoreProvider.overrideWithValue(blobs!),
          localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
          localGenerationProvider.overrideWith(
            native ? _NativeComputer.new : _BatchComputer.new,
          ),
        ],
      );
      addTearDown(container.dispose);
      final pc = container.read(localGenerationProvider) as _BatchComputer;
      var catalogReads = 0;
      Future<List<LocalImageModel>?> Function()? beforeModels;
      await tester.runAsync(() async {
        await _connectSharedCanvas(
          pc,
          modelsResponse: () async => await beforeModels?.call() ?? pc.models,
        );
        await pc.canvas.selectCanvas('illustrious');
        if (change == '媒体落盘时取消') {
          final flow = container.read(imageWorkflowControllerProvider.notifier);
          expect(await flow.loadSourceImage((_) async => _showroomPng), isTrue);
          media.beforeWrite = abort.abort;
        }
      });
      late WidgetRef ref;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: Consumer(
            builder: (_, scope, _) {
              ref = scope;
              return const SizedBox();
            },
          ),
        ),
      );
      final prompts = container.read(generationParamsNotifierProvider.notifier);
      prompts.updatePrompt('base');
      final preview = container.read(
        generationPreviewSelectionProvider.notifier,
      );
      preview.select('previous-image');
      if (change == '保存索引时编辑') {
        storage.beforeFirstSave = () => prompts.updatePrompt('E');
      }
      late CreationCommand command;
      final result = await tester.runAsync(() async {
        command = canvasCommand(
          ref,
          '生成不同方案',
          mounted: () => ref.context.mounted,
          updated: () {},
        )!;
        final tools = {for (final tool in command.tools()) tool.name: tool};
        final edit = await executeApprovedAgentTool(
          tools['set_creation_prompt']!,
          'edit',
          {'positive': 'edited', 'negative': 'shared negative'},
          skipApprovals: true,
        );
        expect(edit.isError, isFalse, reason: edit.details.toString());
        beforeModels = () async {
          if (++catalogReads != 1) return null;
          expect(pc.received, isEmpty);
          expect(
            container.read(replicationQueueNotifierProvider).tasks,
            isEmpty,
          );
          expect(
            container.read(generationParamsNotifierProvider).prompt,
            'edited',
          );
          if (change == '编辑草稿') prompts.updatePrompt('E');
          if (change == '预览刷新') preview.clear();
          if (change == '取消') abort.abort();
          if (change == '换电脑') {
            final original = pc.pairingTarget;
            await _connectSharedCanvas(pc);
            expect(pc.pairingTarget, isNot(original));
          }
          if (change == '末项条件失效') {
            return [
              for (final model in pc.models)
                if (model.canvas?.operation == 'txt2img')
                  LocalImageModel.fromJson({
                    ...model.toJson(),
                    'composition': {
                      ...model.composition!.toJson(),
                      'combinations': [{}],
                    },
                  })
                else
                  model,
            ];
          }
          return null;
        };
        final response = await executeApprovedAgentTool(
          tools['submit_generation_target']!,
          'plans',
          {
            'plans': native
                ? [
                    {
                      'positive': 'A',
                      'count': 10,
                      'loras': [
                        {
                          'id': 'detail',
                          'strength_model': 0.7,
                          'strength_clip': 0.7,
                        },
                      ],
                    },
                    {'positive': 'B', 'negative': 'B negative'},
                  ]
                : [
                    for (final value in ['A', 'B', 'C', 'D'])
                      {
                        'positive': value,
                        if (value == 'D' && change == '末项条件失效')
                          'loras': [
                            {
                              'id': 'detail',
                              'strength_model': 0.7,
                              'strength_clip': 0.7,
                            },
                          ],
                      },
                  ],
          },
          skipApprovals: true,
          signal: abort.signal,
        ).timeout(const Duration(seconds: 3));
        if (response.details['status'] == 'scheduled') {
          await pc.settled.future.timeout(
            const Duration(seconds: 3),
            onTimeout: () {
              fail(
                '实际接收 ${pc.received}; ${response.details}; 状态 ${container.read(queueExecutionNotifierProvider).status}',
              );
            },
          );
        }
        return response;
      });
      await tester.pumpAndSettle();
      final rejection = switch (change) {
        '取消' => ('generation_cancelled', 'capabilityCheck', '请求已取消'),
        '换电脑' => ('dispatch_rejected', 'capabilityCheck', '已更换电脑连接'),
        '末项条件失效' => ('dispatch_rejected', 'capabilityCheck', '条件组合不可同时使用'),
        '媒体落盘时取消' => ('generation_cancelled', 'queueSave', '请求已取消'),
        _ => null,
      };
      if (rejection case (final code, final stage, final message)) {
        expect(result!.isError, isTrue, reason: result.details.toString());
        expect(result.details['code'], code);
        expect(result.details['stage'], stage);
        expect(result.details['message'], contains(message));
        expect(container.read(replicationQueueNotifierProvider).tasks, isEmpty);
        expect(pc.received, isEmpty);
        return;
      }
      expect(result!.isError, isFalse, reason: result.details.toString());
      expect(result.details['status'], 'scheduled');
      expect(
        pc.received.map((input) => input['text_1']),
        native ? ['A', 'A', 'A', 'B'] : ['A', 'B', 'C', 'D'],
      );
      expect(
        pc.received.map((input) => input['batch_size']),
        native ? [4, 4, 2, 1] : [null, null, null, null],
      );
      expect(catalogReads, 1, reason: '本次提交只查询一次发布目录');
      expect(pc.received.map((input) => input['text_2']), [
        ...List.filled(native ? 3 : 4, 'shared negative'),
        if (native) 'B negative',
      ]);
      expect(result.details['image_count'], native ? 11 : 4);
      expect(
        container.read(generationParamsNotifierProvider).prompt,
        native || change == '保存索引时编辑' ? 'E' : 'edited',
      );
      expect(result.details['task_ids'], pc.owners);
      expect(
        pc.loras,
        native
            ? ['detail', 'detail', 'detail', null]
            : [null, null, null, null],
      );
      expect(command.available, isFalse);
    });
  }

  test('单张模型一次批准四个不同任务，容量不足或拒绝时整批不入队', () async {
    final container = ProviderContainer(
      overrides: [
        ...memoryQueueStorageOverrides(),
        replicationQueueBlobStoreProvider.overrideWithValue(
          memoryQueueBlobStore(),
        ),
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        localGenerationProvider.overrideWith(_SharedCanvasComputer.new),
      ],
    );
    addTearDown(container.dispose);
    final computer =
        container.read(localGenerationProvider) as _SharedCanvasComputer;
    await _connectSharedCanvas(computer);
    await computer.canvas.selectCanvas('illustrious');
    final prompts = container.read(generationParamsNotifierProvider.notifier);
    prompts.updatePrompt('approved light');
    var session = 'singles';
    final tool = QueueToolbox(
      _makeRef(container),
      QueueControlRuntime(),
      activeSessionId: () => session,
    ).enqueueCurrentCanvas();
    expect(tool.parameters['properties'], contains('task_count'));
    const args = {'task_count': 4};
    final declined = await executeApprovedAgentTool(
      tool,
      'deny',
      args,
      approve: false,
    );
    expect(declined.isError, isTrue);
    final stale = await executeApprovedAgentTool(
      tool,
      'expired',
      args,
      onApproval: (_) {
        session = 'other';
      },
    );
    expect(stale.isError, isTrue);
    expect(container.read(replicationQueueNotifierProvider).tasks, isEmpty);
    var approvals = 0;
    final result = await executeApprovedAgentTool(
      tool,
      'four',
      args,
      onApproval: (request) {
        approvals++;
        expect(request.args['task_count'], 4);
        expect(request.args['batch_size'], 1);
        prompts.updatePrompt('later edit');
      },
    );
    expect(result.isError, isFalse, reason: result.details.toString());
    expect(approvals, 1);
    final tasks = container.read(replicationQueueNotifierProvider).tasks;
    expect(tasks, hasLength(4));
    expect(tasks.map((t) => t.id).toSet(), hasLength(4));
    expect(result.details['task_ids'], tasks.map((t) => t.id).toList());
    expect(result.details['task_count'], 4);
    for (final task in tasks) {
      expect(
        queuedComputerSnapshot(task.generationSnapshot)!['inputs']['text_1'],
        'approved light',
      );
    }
    final overflow = await executeApprovedAgentTool(tool, 'overflow', {
      'task_count': kMaxQueueCapacity,
    });
    expect(overflow.isError, isTrue);
    expect(container.read(replicationQueueNotifierProvider).tasks, tasks);
    final race = await executeApprovedAgentTool(
      tool,
      'race',
      {'task_count': kMaxQueueCapacity - tasks.length},
      onApproval: (_) async {
        await container
            .read(replicationQueueNotifierProvider.notifier)
            .addCurrentCanvas();
      },
    );
    expect(race.isError, isTrue);
    expect(
      container.read(replicationQueueNotifierProvider).tasks,
      hasLength(5),
    );
    expect(computer.submissions, isEmpty);
  });

  for (final scenario in [
    '完全访问',
    '空队列',
    '仅入队',
    '已有任务',
    '已暂停',
    '审批时插入',
    '执行时插入',
  ]) {
    test('画布四张入队并启动：$scenario', () async {
      final container = ProviderContainer(
        overrides: [
          ...memoryQueueStorageOverrides(),
          notificationSettingsNotifierProvider.overrideWith(
            DisabledNotificationSettingsNotifier.new,
          ),
          if (scenario == '已暂停')
            queueExecutionNotifierProvider.overrideWith(_PausedExecution.new),
          replicationQueueBlobStoreProvider.overrideWithValue(
            memoryQueueBlobStore(),
          ),
          localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
          localGenerationProvider.overrideWith(_BatchComputer.new),
        ],
      );
      addTearDown(container.dispose);
      final computer =
          container.read(localGenerationProvider) as _BatchComputer;
      await _connectSharedCanvas(computer);
      await computer.canvas.selectCanvas('illustrious');
      final prompts = container.read(generationParamsNotifierProvider.notifier);
      prompts.updatePrompt('approved light');
      final queue = container.read(replicationQueueNotifierProvider.notifier);
      if (scenario == '已有任务') await queue.addCurrentCanvas();
      final completed = Completer<void>();
      String? inserted;
      container.listen(queueExecutionNotifierProvider, (_, run) {
        if (run.isCompleted && !completed.isCompleted) completed.complete();
      });
      if (scenario == '执行时插入') {
        computer.insert = () async {
          inserted = (await queue.addCurrentCanvas()).queuedTaskIds.single;
        };
      }
      final tool = QueueToolbox(
        _makeRef(container),
        QueueControlRuntime(),
        activeSessionId: () => 'batch',
      ).enqueueCurrentCanvas(allowBatchStart: true, blockedReason: () => null);
      expect(tool.parameters['properties'], contains('start_if_empty'));
      final mayStart = ['完全访问', '空队列', '审批时插入', '执行时插入'].contains(scenario);
      final result = await executeApprovedAgentTool(
        tool,
        'batch',
        {'task_count': 4, if (scenario == '仅入队') 'start_if_empty': false},
        fullAccess: scenario == '完全访问',
        skipApprovals: scenario == '完全访问',
        onApproval: (request) async {
          if (scenario == '完全访问') fail('完全访问不应出现入队或启动审批');
          expect(request.args['start_if_empty'], mayStart);
          expect(computer.owners, isEmpty);
          prompts.updatePrompt('newer edit');
          if (scenario == '审批时插入') await queue.addCurrentCanvas();
        },
      );
      expect(result.isError, isFalse, reason: result.details.toString());
      if (mayStart && scenario != '审批时插入') {
        expect(result.details['status'], 'started');
        await completed.future.timeout(const Duration(seconds: 3));
        expect(computer.owners, [
          ...result.details['task_ids'] as List,
          ?inserted,
        ]);
        expect(
          container.read(queueExecutionNotifierProvider).isCompleted,
          isTrue,
        );
        expect(
          container.read(generationParamsNotifierProvider).prompt,
          scenario == '完全访问' ? 'approved light' : 'newer edit',
        );
        expect(container.read(replicationQueueNotifierProvider).tasks, isEmpty);
      } else {
        expect(result.details['status'], 'queued');
        expect(computer.owners, isEmpty);
        expect(
          container.read(replicationQueueNotifierProvider).tasks,
          hasLength(['已有任务', '审批时插入'].contains(scenario) ? 5 : 4),
        );
      }
    });
  }

  test('隐藏的原生批次默认为两张时，不将四张请求放大成八张', () async {
    final queue = _CaptureAgentQueue();
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        localGenerationProvider.overrideWith(_HiddenBatchComputer.new),
        replicationQueueNotifierProvider.overrideWith(() => queue),
      ],
    );
    addTearDown(container.dispose);
    final computer =
        container.read(localGenerationProvider) as _HiddenBatchComputer;
    await _connectSharedCanvas(computer);
    await computer.canvas.selectCanvas('illustrious');
    container
        .read(generationParamsNotifierProvider.notifier)
        .updatePrompt('light');
    final ops = container.read(canvasModelOperationsProvider);
    final edit = ops.beginEdit();
    final four = ops.prepareVariant(edit, const GenerationIntent(count: 4));
    expect(four.batches, [2, 2]);
    expect(
      four.requests.every((r) => !r.inputs.containsKey('batch_size')),
      isTrue,
    );
    expect(
      () => ops.prepareVariant(edit, const GenerationIntent(count: 3)),
      throwsFormatException,
    );
    final tool = QueueToolbox(
      _makeRef(container),
      QueueControlRuntime(),
      activeSessionId: () => 'hidden',
    ).enqueueCurrentCanvas();
    final single = await executeApprovedAgentTool(
      tool,
      'native',
      {},
      onApproval: (request) {
        expect(request.args['batch_size'], 2);
      },
    );
    expect(single.isError, isFalse, reason: single.details.toString());
    final repeated = await executeApprovedAgentTool(tool, 'repeat', {
      'task_count': 4,
    });
    expect(repeated.isError, isTrue);
    expect(queue.accepted, hasLength(1));
  });

  test('普通助手检测到用户并发改词时拒绝提交且保留用户状态', () async {
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        localGenerationProvider.overrideWith(_SharedCanvasComputer.new),
      ],
    );
    addTearDown(container.dispose);
    final ref = _makeRef(container);
    final computer =
        container.read(localGenerationProvider) as _SharedCanvasComputer;
    await _connectSharedCanvas(computer);
    computer.externalPromptDuringLookup = '用户并发提示词';
    final run = LocalGenerationToolbox(
      ref,
      activeSessionId: () => 'shared-canvas-test',
      onPairingRejected: (_) async {},
      resolver: AgentResourceResolver(ref),
      readAttachedImage: (_) => null,
      readContract: GenerationImageReadContract(
        GenerationWorkspacePathResolver(),
      ),
    ).tools().firstWhere((tool) => tool.name == 'run_local_generation');

    final result = await run.execute('shared-canvas-race', {
      'model_id': 'illustrious',
      'operation': 'txt2img',
      'revision': 'example',
      'inputs': {'text_1': 'Agent prompt'},
    });

    expect(result.isError, isTrue);
    expect(result.details['code'], 'target_changed');
    expect(container.read(generationParamsNotifierProvider).prompt, '用户并发提示词');
    expect(computer.submissions, isEmpty);
  });

  test('共享画布已写入的新提示词在提交失败后仍保留', () async {
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        localGenerationProvider.overrideWith(_SharedCanvasComputer.new),
      ],
    );
    addTearDown(container.dispose);
    final ref = _makeRef(container);
    final computer =
        container.read(localGenerationProvider) as _SharedCanvasComputer;
    await _connectSharedCanvas(computer);
    computer.failSubmission = true;
    final run = LocalGenerationToolbox(
      ref,
      activeSessionId: () => 'shared-canvas-test',
      onPairingRejected: (_) async {},
      resolver: AgentResourceResolver(ref),
      readAttachedImage: (_) => null,
      readContract: GenerationImageReadContract(
        GenerationWorkspacePathResolver(),
      ),
    ).tools().firstWhere((tool) => tool.name == 'run_local_generation');

    final result = await run.execute('shared-canvas-timeout', {
      'model_id': 'illustrious',
      'operation': 'txt2img',
      'revision': 'example',
      'inputs': {'text_1': '超时后仍保留'},
    });

    expect(result.isError, isTrue);
    expect(container.read(generationParamsNotifierProvider).prompt, '超时后仍保留');
  });

  test('切换本地 # 工作流返回实际工作流和参数，不误报 target_changed', () async {
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        localGenerationProvider.overrideWith(_StandaloneComputer.new),
      ],
    );
    addTearDown(container.dispose);
    final operations = container.read(canvasModelOperationsProvider);
    final plan = operations.planCanvasAgentEdit(
      baseline: operations.beginEdit(),
      request: const ModelSwitchRequest(modelId: '#standalone'),
    );
    expect(plan, isA<PreparedCanvasAgentEdit>());
    final result = await operations.applyPreparedCanvasEdit(
      plan as PreparedCanvasAgentEdit,
      current: () => true,
    );

    final outcome = result.outcome;
    expect(outcome.ok, isTrue, reason: outcome.message);
    expect(outcome.modelId, '#standalone');
    expect(outcome.workflowId, 'standalone');
    expect(outcome.parameters, isNotNull);
  });

  testWidgets('画布助手从已确认目标切换，旧轮失效，冲突取消不改配置', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        generationHistoryStorageServiceProvider.overrideWithValue(
          _WorkStorage(),
        ),
        localGenerationProvider.overrideWith(_ShowroomComputer.new),
        imageGenerationNotifierProvider.overrideWith(_History.new),
      ],
    );
    addTearDown(container.dispose);
    final pc = container.read(localGenerationProvider) as _ShowroomComputer;
    pc.seededAvailable = true;
    await pc.canvas.selectCanvas('seeded');
    late WidgetRef ref;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Consumer(
            builder: (_, scope, _) {
              ref = scope;
              return Scaffold(body: ModelSwitcher(openChat: () {}));
            },
          ),
        ),
      ),
    );
    final editor = container.read(generationParamsNotifierProvider.notifier);
    editor.updatePrompt('mountain');
    editor.updateNegativePrompt('fog');
    final prior = container.read(generationParamsNotifierProvider);
    CreationCommand instruct() => canvasCommand(
      ref,
      '换到 Illustrious',
      mounted: () => ref.context.mounted,
      updated: () {},
    )!;
    final old = instruct();
    pc.canvas.toggleModelLock();
    expect(old.available, isFalse);
    final command = instruct();
    final action = command.tools().first;
    final blocked = await action.execute('locked', {'model': 'illustrious'});
    expect(blocked.isError, isTrue);
    expect(pc.canvas.selection, 'seeded');
    const desired = {
      'model': 'illustrious',
      'explicit_locked': ['model'],
    };
    expect((await action.execute('forged', desired)).isError, isTrue);
    expect(pc.canvas.selection, 'seeded');
    final switched = await executeApprovedAgentTool(
      action,
      'explicit',
      desired,
    );
    expect(switched.isError, isFalse, reason: switched.details.toString());
    expect(command.context['model'], 'illustrious');
    expect(command.contextPrefix, contains('writable_prompts'));
    expect(command.contextPrefix, isNot(contains('enqueue_current_canvas')));
    expect(pc.canvas.selection, 'illustrious');
    expect(pc.canvas.canvasLocks, contains('model'));
    expect(container.read(generationParamsNotifierProvider), prior);
    expect(pc.last, isNull);
    await tester.pumpAndSettle();
    pc.canvas.toggleModelLock();
    await pc.canvas.selectCanvas('seeded');
    final draft = pc.canvas.canvasDraft('txt2img')!;
    pc.canvas.applyParameters(draft, draft.parameters.change({'seed': 98}));
    final changed = container.read(generationParamsNotifierProvider);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(ModelSwitcher));
    await tester.pumpAndSettle();
    await tester.tap(find.text('使用').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('种子'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(pc.canvas.selection, 'seeded');
    expect(container.read(generationParamsNotifierProvider), changed);
    expect(draft.parameters.values['seed'], 98);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  });

  testWidgets('无回执图从展厅或助手选型只保存来源版本，切版后旧指令失效，放弃后恢复未知', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final storage = _WorkStorage();
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        generationHistoryStorageServiceProvider.overrideWithValue(storage),
        localGenerationProvider.overrideWith(_ShowroomComputer.new),
        imageGenerationNotifierProvider.overrideWith(_History.new),
        ...memoryQueueStorageOverrides(),
        notificationSettingsNotifierProvider.overrideWith(
          DisabledNotificationSettingsNotifier.new,
        ),
        replicationQueueBlobStoreProvider.overrideWithValue(
          memoryQueueBlobStore(),
        ),
        agentChatNotifierProvider.overrideWith(_ModelAgent.new),
      ],
    );
    addTearDown(container.dispose);
    final store = storage.creations;
    final pc = container.read(localGenerationProvider) as _ShowroomComputer;
    pc.publish();
    final config = container.read(generationParamsNotifierProvider);
    final repo = container.read(artworkRepositoryProvider);
    GeneratedImage photo(String id) => GeneratedImage(
      id: id,
      width: 64,
      height: 64,
      bytes: img.encodePng(img.Image(width: 64, height: 64)),
      metadata: const NaiImageMetadata(prompt: 'sky'),
    );
    final original = photo('A');
    await store.accept(original, 'token');
    final initial = store.find('A')!;
    final work = await repo.load(original);
    expect(work.selected, isNull);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: StudioEditor(work: work, openChat: () {}),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f);
      await tester.pumpAndSettle();
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    final input = find.byKey(const ValueKey('agent-chat-input'));
    Future<CreationCommand> send([String? text]) async {
      if (text != null) {
        await tap(find.byKey(const ValueKey('generation-assistant-action')));
        await tester.enterText(input, text);
      }
      await tap(find.byKey(const ValueKey('agent-chat-send')));
      await tap(find.byKey(const ValueKey('generation-manual-action')));
      return (container.read(agentChatNotifierProvider.notifier) as _ModelAgent)
          .command!;
    }

    Future<void> previewVersion(String name) async {
      await tap(find.byTooltip('更多操作'));
      await tap(find.text('版本记录'));
      await tap(find.widgetWithText(ListTile, name));
    }

    await tap(find.byKey(const ValueKey('generation-assistant-action')));
    await tester.enterText(input, '接下来怎么调整？');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tap(find.byKey(const ValueKey('studio-model')));
    await tap(find.text('使用').first);
    expect(tester.widget<TextField>(input).controller!.text, '接下来怎么调整？');
    final saved = await repo.load(await store.image('A'));
    expect(saved.progress?.binding, (model: 'illustrious', workflow: null));
    expect(saved.draft.encoded, work.record.encoded);
    expect(saved.model, isEmpty);
    expect(store.find('A')!.revision, greaterThan(initial.revision));
    await store.append('A', 'token', initial.revision, [photo('B')]);
    expect(store.find('A')!.current, 'A');
    final old = await send();
    expect(old.context['image'], 'A');
    expect(old.context['model'], 'illustrious');
    expect(old.contextPrefix, isNot(contains('enqueue_current_canvas')));
    await previewVersion('V2');
    expect(old.available, isTrue);
    await tap(find.widgetWithText(FilledButton, '编辑'));
    expect(old.available, isFalse);
    expect(find.text('模型'), findsOneWidget);
    final advice = await send('推荐适合这张图的模型');
    final tools = {for (final t in advice.tools()) t.name: t};
    expect(
      (await tools['submit_generation_target']!.execute('fail', {})).isError,
      isTrue,
    );
    final preview = await tools['preview_generation_models']!.execute(
      'answer',
      {
        'items': [
          {'id': 'illustrious', 'reason': '支持原图重绘'},
        ],
      },
    );
    expect(preview.isError, isFalse);
    await tester.pumpAndSettle();
    expect(find.text('支持原图重绘'), findsOneWidget);
    expect(await store.progress('B'), isNull);
    await tap(find.text('使用'));
    expect((await store.progress('B'))?.binding?.workflow, isNull);
    await previewVersion('原图');
    await tap(find.widgetWithText(FilledButton, '编辑'));
    await tap(find.byTooltip('更多操作'));
    await tap(find.text('放弃修改'));
    await tap(find.text('确定'));
    expect((await repo.load(original)).selected, isNull);
    expect((await store.progress('B'))?.binding?.workflow, isNull);
    final command = await send('使用 Illustrious 重绘');
    final actions = {for (final t in command.tools()) t.name: t};
    expect(
      (await actions['update_generation_target']!.execute('switch', {
        'model': 'illustrious',
      })).isError,
      isFalse,
    );
    expect(pc.last, isNull);
    expect(
      (await actions['submit_generation_target']!.execute(
        'submit',
        {},
      )).isError,
      isFalse,
    );
    await tester.pumpAndSettle();
    expect(pc.last!.inputs['image'], original.bytes);
    expect(pc.last!.version?.model, 'illustrious');
    expect(pc.last!.version?.operation, 'img2img');
    final variants = await send('两套作品方案');
    final submit = variants.tools().singleWhere(
      (t) => t.name == 'submit_generation_target',
    );
    final source = store.find('A')!;
    final receipt = await executeApprovedAgentTool(submit, 'variants', {
      'plans': [
        {'positive': 'day'},
        {'positive': 'night'},
      ],
    }, skipApprovals: true);
    expect(receipt.isError, isFalse, reason: receipt.details.toString());
    await tester.pumpAndSettle();
    final requests = pc.artworkRequests.skip(1).toList();
    expect(requests.map((p) => p.request.inputs['text_1']), ['day', 'night']);
    expect(requests.map((p) => p.origin!.positive), ['day', 'night']);
    for (final p in requests) {
      expect(p.origin!.id, 'A');
      expect(p.origin!.project, source.token);
      expect(p.origin!.revision, source.revision);
      expect(p.request.inputs['image'], original.bytes);
    }
    expect(pc.canvas.selection, isNull);
    expect(container.read(generationParamsNotifierProvider), config);
    await tester.pumpAndSettle();
  });

  testWidgets('展厅重开恢复筛选和可见模型，插入新条目和切换 LoRA 不挤走原卡片', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 720);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        generationHistoryStorageServiceProvider.overrideWithValue(
          _WorkStorage(),
        ),
        localGenerationProvider.overrideWith(_LongShowroom.new),
        imageGenerationNotifierProvider.overrideWith(_History.new),
      ],
    );
    addTearDown(container.dispose);
    final pc = container.read(localGenerationProvider) as _LongShowroom;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: ModelSwitcher(openChat: () {})),
        ),
      ),
    );
    Future<void> tap(Finder target) async {
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await tap(find.byType(ModelSwitcher));
    await tap(find.byTooltip('切换紧凑布局'));
    await tester.enterText(
      find.byKey(const ValueKey('showroom-model-search')),
      'Model',
    );
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    final item = find.byKey(const ValueKey('item-12'));
    await tester.scrollUntilVisible(
      item,
      280,
      scrollable: find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    final y = tester.getTopLeft(item).dy;
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    pc.inserted = 3;
    await tap(find.byType(ModelSwitcher));
    expect(item, findsOneWidget);
    expect(tester.getTopLeft(item).dy, closeTo(y, 1));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    pc.loadingCatalog = true;
    await tap(find.byType(ModelSwitcher));
    expect(item, findsNothing);
    pc.loadingCatalog = false;
    pc.publish();
    await tester.pumpAndSettle();
    expect(item, findsOneWidget);
    expect(tester.getTopLeft(item).dy, closeTo(y, 1));
    final models = find.byType(Tab).first;
    await tap(find.text('LoRA'));
    final lora = find.byKey(const ValueKey('lora-18'));
    await tester.scrollUntilVisible(
      lora,
      300,
      scrollable: find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    final loraY = tester.getTopLeft(lora).dy;
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tap(find.byType(ModelSwitcher));
    expect(tester.getTopLeft(lora).dy, closeTo(loraY, 1));
    await tap(models);
    expect(tester.getTopLeft(item).dy, closeTo(y, 1));
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 3500));
    await tester.pumpAndSettle();
    expect(find.text('Model'), findsOneWidget);
    expect(find.byIcon(Icons.view_agenda_outlined), findsOneWidget);
    await tap(find.text('LoRA'));
    expect(tester.getTopLeft(lora).dy, closeTo(loraY, 1));
    await tap(models);
    expect(find.byKey(const ValueKey('item-0')).hitTestable(), findsOneWidget);
    expect(pc.chosen, isNull);
  });

  testWidgets('展厅按底模搜索，详情和返回不切换模型，选择才生效', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 690);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final directory = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('showroom_personal_cover_'),
    ))!;
    addTearDown(() => directory.delete(recursive: true));
    final storage = LocalStorageService();
    final previousSavePath = storage.getImageSavePath();
    await storage.setImageSavePath(directory.path);
    addTearDown(
      () => previousSavePath == null
          ? storage.deleteSetting(StorageKeys.imageSavePath)
          : storage.setImageSavePath(previousSavePath),
    );
    final database = _MockShowroomDatabase();
    final gallery = _MockShowroomGallery();
    when(() => database.galleryDataSource).thenReturn(gallery);
    when(
      () => gallery.advancedSearch(
        hasGeneration: true,
        model: 'illustrious',
        limit: -1,
      ),
    ).thenAnswer((_) async => []);
    when(() => gallery.getMetadataByImageIds([])).thenAnswer((_) async => {});
    when(() => gallery.getImagesByIds([])).thenAnswer((_) async => []);
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        generationHistoryStorageServiceProvider.overrideWithValue(
          _WorkStorage(),
        ),
        databaseManagerProvider.overrideWith((_) async => database),
        localGenerationProvider.overrideWith(_ShowroomComputer.new),
        imageGenerationNotifierProvider.overrideWith(_History.new),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: ModelSwitcher(openChat: () {})),
        ),
      ),
    );
    final pc = container.read(localGenerationProvider) as _ShowroomComputer;
    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f);
      await tester.pumpAndSettle();
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await tester.longPress(find.byType(ModelSwitcher));
    await tester.pumpAndSettle();
    expect(pc.canvas.canvasLocks, contains('model'));
    expect(find.byIcon(Icons.lock_outline_rounded), findsOneWidget);
    await tester.longPress(find.byType(ModelSwitcher));
    await tester.pumpAndSettle();
    expect(pc.canvas.canvasLocks, isEmpty);
    await tap(find.byType(ModelSwitcher));
    expect(find.text('对比'), findsNothing);
    await tap(find.byTooltip('收藏'));
    final search = find.byKey(const ValueKey('showroom-model-search'));
    await tester.enterText(search, 'sdxl');
    await tester.pumpAndSettle();
    expect(find.text('NovelAI'), findsNothing);
    expect(find.text('电脑尚未发布样片'), findsOneWidget);
    await tap(find.textContaining('Very long model'));
    await tap(find.text('专业资料'));
    expect(find.text('LoRA (1) · 细节增强'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(pc.chosen, isNull);
    await tap(find.text('我的收藏'));
    expect(pc.chosen, isNull);
    final model = ShowroomModel('illustrious', 'test', {
      'samples': [
        for (final entry in [
          ('old', 'standard', 6000),
          ('illustration', 'approved', 4000),
          ('illustration', 'standard', -1),
        ])
          {
            'workflow': entry.$1,
            'source': entry.$2,
            'elapsed_ms': entry.$3,
            'scope': 'general',
          },
      ],
    }, pc.models);
    expect(model.averageMs, isNull);
    await tap(find.descendant(of: search, matching: find.byTooltip('清除')));
    expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
    await tap(find.byTooltip('刷新'));
    await tap(find.text('分类'));
    await tap(find.widgetWithText(ChoiceChip, '生成速度'));
    await tap(find.widgetWithText(ChoiceChip, '插画'));
    await tap(find.widgetWithText(ChoiceChip, 'SDXL'));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('NovelAI'), findsNothing);
    expect(find.text('约 4 秒'), findsOneWidget);
    final name = tester.getRect(find.textContaining('Very long model'));
    final family = tester.getRect(find.text('SDXL · Illustrious'));
    final style = tester.getRect(find.text('插画'));
    final duration = tester.getRect(find.text('约 4 秒'));
    final heart = tester.getRect(find.byTooltip('收藏'));
    final works = tester.getRect(find.byTooltip('我的作品'));
    final use = tester.getRect(find.text('使用'));
    expect(name.bottom, lessThanOrEqualTo(family.top));
    expect(family.bottom, lessThanOrEqualTo(style.top));
    expect(style.center.dy, closeTo(duration.center.dy, 2));
    expect(style.right, lessThan(duration.left));
    expect(heart.center.dy, closeTo(works.center.dy, 1));
    expect(heart.center.dy, lessThan(family.top));
    expect(use.center.dy, greaterThan(heart.bottom));
    expect(use.left, greaterThan(duration.right));
    await tap(find.byTooltip('我的作品'));
    expect(find.text('Very long model name for a small display'), findsNothing);
    expect(find.byTooltip('设为个人封面'), findsNothing);
    expect(find.byTooltip('加入相簿'), findsNothing);
    expect(find.byTooltip('设为模型展图'), findsNothing);
    const coverKey = 'studio.cover.illustrious';
    final prefs = await SharedPreferences.getInstance();
    GeneratedImage work() => container
        .read(imageGenerationNotifierProvider)
        .findImageById('personal')!;
    final unsaved = work();
    expect(unsaved.filePath, isNull);
    expect(prefs.getString(coverKey), isNull);
    final moreButton = find.byTooltip('更多操作');
    Future<String> setCover() async {
      expect(moreButton.hitTestable(), findsOneWidget);
      await tap(moreButton);
      final coverMenu = find.text('设为个人封面');
      expect(coverMenu, findsOneWidget);
      await tester.tap(coverMenu);
      await tester.pumpAndSettle();
      String? path;
      for (var i = 0; i < 30 && path == null; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        path = prefs.getString(coverKey);
      }
      if (path == null) {
        final files = directory
            .listSync(recursive: true)
            .map((f) => f.path)
            .toList();
        fail('cover stayed null; dirFiles=$files; filePath=${work().filePath}');
      }
      await tester.pumpAndSettle();
      return path;
    }

    final savedPath = await setCover();
    expect(work(), isNot(same(unsaved)));
    expect(work().filePath, savedPath);
    expect(unsaved.filePath, isNull);
    expect(File(savedPath).existsSync(), isTrue);
    await tap(moreButton);
    await tap(find.text('恢复公共封面'));
    expect(prefs.getString(coverKey), isNull);
    expect(await setCover(), savedPath);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byTooltip('个人封面'), findsOneWidget);
    expect(find.text('约 4 秒'), findsOneWidget);
    await tap(find.byTooltip('我的作品'));
    await tap(moreButton);
    await tap(find.text('恢复公共封面'));
    expect(prefs.getString(coverKey), isNull);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byTooltip('个人封面'), findsNothing);
    Finder visibleSample(String resource) => find
        .byWidgetPredicate(
          (widget) => widget is ShowroomSample && widget.resource == resource,
        )
        .hitTestable();
    final deck = find.byType(PageView);
    expect(find.byKey(const ValueKey('showroom.pageIndicator')), findsNothing);
    expect(deck, findsNothing);
    expect(
      tester.getSize(visibleSample('portrait-thumb')).width,
      greaterThan(tester.getSize(visibleSample('landscape-thumb')).width),
    );
    await tap(visibleSample('landscape-thumb'));
    final sampleViewer = find.byType(SampleViewer);
    expect(tester.widget<SampleViewer>(sampleViewer).resources, [
      'portrait',
      'landscape',
      'city',
    ]);
    expect(find.text('2 / 3'), findsOneWidget);
    final viewerPages = find.descendant(of: sampleViewer, matching: deck);
    await tester.drag(viewerPages, const Offset(-260, 0));
    await tester.pumpAndSettle();
    expect(find.text('3 / 3'), findsOneWidget);
    await tester.drag(viewerPages, const Offset(0, 360));
    await tester.pumpAndSettle();
    expect(find.byType(SampleViewer), findsNothing);
    await tap(find.text('分类'));
    await tap(find.text('城市'));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(ShowroomSample), findsOneWidget);
    expect(find.text('约 4 秒'), findsOneWidget);
    await tap(find.text('使用'));
    expect(pc.chosen, 'illustrious');
    await tap(find.byType(ModelSwitcher));
    await tap(find.text('最近使用'));
    expect(find.text('NovelAI'), findsNothing);
    await tap(find.byTooltip('我的作品'));
    await tap(
      find.descendant(
        of: find.byType(SliverGrid),
        matching: find.byType(Image),
      ),
    );
    expect(container.read(generationPreviewSelectionProvider), 'personal');
    expect(find.byType(ModelSwitcher), findsOneWidget);
  });

  testWidgets('展厅顶栏切换紧凑布局，筛选弹层含显示范围两选一与动态计数及重置', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        generationHistoryStorageServiceProvider.overrideWithValue(
          _WorkStorage(),
        ),
        localGenerationProvider.overrideWith(_ShowroomComputerWithOther.new),
        imageGenerationNotifierProvider.overrideWith(_History.new),
      ],
    );
    addTearDown(container.dispose);
    final pc =
        container.read(localGenerationProvider) as _ShowroomComputerWithOther;
    pc.seededAvailable = true;
    pc.publish();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: ModelSwitcher(openChat: () {})),
        ),
      ),
    );
    await tester.tap(find.byType(ModelSwitcher));
    await tester.pumpAndSettle();

    // 顶栏直接切换紧凑布局。
    expect(find.byTooltip('切换紧凑布局'), findsOneWidget);
    expect(find.byIcon(Icons.view_list_outlined), findsOneWidget);
    await tester.tap(find.byTooltip('切换紧凑布局'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.view_agenda_outlined), findsOneWidget);

    // 打开筛选弹层：顶栏无紧凑按钮和无底色全部按钮，仅保留标题与关闭图标。
    await tester.tap(find.byTooltip('筛选'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('切换紧凑布局'), findsOneWidget);
    expect(find.byType(SwitchListTile), findsNothing);
    expect(find.text('显示范围'), findsOneWidget);
    expect(find.text('常用模型'), findsOneWidget);
    expect(find.text('其他能力'), findsOneWidget);
    expect(find.text('其他能力为未绑定画布模型的电脑独立生成能力'), findsOneWidget);
    expect(find.text('查看 2 个模型'), findsOneWidget);

    // 未筛选时重置禁用。
    final resetFinder = find.widgetWithText(OutlinedButton, '重置');
    expect(tester.widget<OutlinedButton>(resetFinder).onPressed, isNull);

    // 切换到「其他能力」后数量与重置状态更新。
    final otherChip = find.widgetWithText(ChoiceChip, '其他能力');
    await tester.ensureVisible(otherChip);
    await tester.pumpAndSettle();
    await tester.tap(otherChip);
    await tester.pumpAndSettle();
    expect(find.text('查看 1 个模型'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(resetFinder).onPressed, isNotNull);

    // 点击重置回到常用模型与默认计数。
    await tester.tap(resetFinder);
    await tester.pumpAndSettle();
    expect(find.text('查看 2 个模型'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(resetFinder).onPressed, isNull);

    // 选定 SDXL 后点击主按钮关闭弹层。
    final sdxlChip = find.widgetWithText(ChoiceChip, 'SDXL');
    await tester.ensureVisible(sdxlChip);
    await tester.pumpAndSettle();
    await tester.tap(sdxlChip);
    await tester.pumpAndSettle();
    expect(find.text('查看 1 个模型'), findsOneWidget);
    await tester.tap(find.text('查看 1 个模型'));
    await tester.pumpAndSettle();
    expect(find.text('NovelAI'), findsNothing);
  });

  testWidgets('我的作品删除后更新为空态并解除个人封面绑定', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({
      'studio.cover.illustrious': 'personal',
    });
    final database = _MockShowroomDatabase();
    final gallery = _MockShowroomGallery();
    when(() => database.galleryDataSource).thenReturn(gallery);
    when(
      () => gallery.advancedSearch(
        hasGeneration: true,
        model: 'illustrious',
        limit: -1,
      ),
    ).thenAnswer((_) async => []);
    when(() => gallery.getMetadataByImageIds([])).thenAnswer((_) async => {});
    when(() => gallery.getImagesByIds([])).thenAnswer((_) async => []);
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        generationHistoryStorageServiceProvider.overrideWithValue(
          _WorkStorage(),
        ),
        databaseManagerProvider.overrideWith((_) async => database),
        localGenerationProvider.overrideWith(_ShowroomComputerWithDisplay.new),
        imageGenerationNotifierProvider.overrideWith(_History.new),
      ],
    );
    addTearDown(container.dispose);
    (container.read(localGenerationProvider) as _ShowroomComputerWithDisplay)
        .publish();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: ModelSwitcher(openChat: () {})),
        ),
      ),
    );
    await tester.tap(find.byType(ModelSwitcher));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('我的作品').first);
    await tester.pumpAndSettle();

    // 确认一级 + 展图 按钮可见，以及菜单顺序（加入相簿 / 恢复公共封面 / 场景位 / 删除）。
    expect(find.text('展图'), findsOneWidget);
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    final albumY = tester.getTopLeft(find.text('加入相簿')).dy;
    final coverY = tester.getTopLeft(find.text('恢复公共封面')).dy;
    final displayY = tester.getTopLeft(find.text('1 · 人像').last).dy;
    final deleteY = tester.getTopLeft(find.text('删除')).dy;
    expect(albumY, lessThan(coverY));
    expect(coverY, lessThan(displayY));
    expect(displayY, lessThan(deleteY));

    // 删除作品并确认弹窗。
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(find.text('确认删除'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();

    // 列表变为居中空态且个人封面已解除。
    expect(find.byType(SliverFillRemaining), findsOneWidget);
    expect(find.text('这里还没有图片'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('studio.cover.illustrious'), isNull);
  });

  testWidgets('设置模型展图弹层精简标题、槽位选中后启用同步且管理态次按钮清晰', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        generationHistoryStorageServiceProvider.overrideWithValue(
          _WorkStorage(),
        ),
        localGenerationProvider.overrideWith(_ShowroomComputerWithDisplay.new),
        imageGenerationNotifierProvider.overrideWith(_History.new),
      ],
    );
    addTearDown(container.dispose);
    final pc =
        container.read(localGenerationProvider) as _ShowroomComputerWithDisplay;
    pc.publish();
    final work = container
        .read(imageGenerationNotifierProvider)
        .findImageById('personal')!;
    final target = displayTarget(pc, work)!;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  TextButton(
                    onPressed: () =>
                        editModelDisplay(context, target, image: work),
                    child: const Text('open-set'),
                  ),
                  TextButton(
                    onPressed: () =>
                        editModelDisplay(context, target, works: [work]),
                    child: const Text('open-manage'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    // 设置模式：无模型名行，初始同步按钮禁用，点选槽位后启用。
    await tester.tap(find.text('open-set'));
    await tester.pumpAndSettle();
    expect(find.text('设置模型展图'), findsOneWidget);
    expect(find.text('Illustration'), findsNothing);
    final syncBtn = find.widgetWithText(FilledButton, '同步到电脑');
    expect(tester.widget<FilledButton>(syncBtn).onPressed, isNull);
    expect(find.widgetWithText(OutlinedButton, '取消'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('display.slot.1')));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(syncBtn).onPressed, isNotNull);
    await tester.tap(find.widgetWithText(OutlinedButton, '取消'));
    await tester.pumpAndSettle();

    // 管理模式：直达「展图与作品」一体化页面，展示前 3 场景位与默认角标。
    await tester.tap(find.text('open-manage'));
    await tester.pumpAndSettle();
    expect(find.text('展图与作品'), findsOneWidget);
    expect(find.text('1 · 人像'), findsOneWidget);
    expect(find.text('2 · 风景'), findsOneWidget);
    expect(find.text('3 · 城市'), findsOneWidget);
    expect(find.text('展图'), findsOneWidget);
    final pageSync = find.widgetWithText(FilledButton, '同步到电脑');
    expect(tester.widget<FilledButton>(pageSync).onPressed, isNull);
    await tester.tap(find.byKey(const ValueKey('display.slot.0')));
    await tester.pumpAndSettle();
    expect(find.text('恢复此位置'), findsOneWidget);
    expect(find.text('替换'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('display.slot.0')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('展图'));
    await tester.pumpAndSettle();
    expect(find.text('展图 4'), findsOneWidget);
    expect(tester.widget<FilledButton>(pageSync).onPressed, isNotNull);
  });
}

class _ModelAgent extends AgentChatNotifier with ArtworkChatCapture {
  @override
  AgentChatState build() => const AgentChatState(
    initialized: true,
    routeReady: true,
    activeSessionId: 'artwork-session',
  );
  @override
  Future<void> ensureInitialized() async {}
  @override
  Future<bool> sendCreation(CreationCommand value) async {
    command = value;
    return true;
  }
}

class _WorkStorage extends GenerationHistoryStorageService {
  _WorkStorage() : super(boxStorage: _WorkBox());
}

class _WorkBox extends GenerationHistoryBoxStorage {
  final values = <String, Object?>{};
  @override
  bool get isOpen => true;
  @override
  List<String> keysWithPrefix(String prefix) =>
      values.keys.where((id) => id.startsWith(prefix)).toList();
  @override
  Future<void> putAll(Map<String, Object?> entries) async =>
      values.addAll(entries);
  @override
  Future<Object?> read(String key) async => values[key];
}

final _showroomPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

class _MockShowroomDatabase extends Mock implements DatabaseManager {}

class _MockShowroomGallery extends Mock implements GalleryDataSource {}

class _History extends ImageGenerationNotifier {
  @override
  ImageGenerationState build() => ImageGenerationState(
    history: [
      GeneratedImage(
        id: 'personal',
        bytes: _showroomPng,
        width: 1,
        height: 1,
        computerReceipt: LocalGenerationReceipt.fromJson({
          'workflow': 'illustration',
          'inputs': <String, dynamic>{},
          'output_names': <String, String>{},
          'canvas': {
            'model': 'illustrious',
            'name': 'Illustration',
            'operation': 'txt2img',
            'bindings': {'prompt': 'text_1'},
          },
        }),
      ),
    ],
  );
}

class _ShowroomComputer extends LocalGenerationController
    with FixtureComputerConnection {
  _ShowroomComputer(super.ref);
  final _model = LocalImageModel.fromJson({
    'id': 'illustration',
    'name': 'Illustration',
    'description': '',
    'composition': {
      'revision': 'example',
      'family': 'sdxl',
      'references': {'max_count': 0, 'roles': []},
      'loras': {
        'max_count': 1,
        'items': [
          {
            'id': 'detail',
            'name': '细节增强',
            'min': -2,
            'max': 2,
            'default': 0.7,
            'clip': true,
            'agent': true,
          },
        ],
      },
    },
    'canvas': {
      'model': 'illustrious',
      'name': 'Illustrious',
      'operation': 'txt2img',
      'bindings': {'prompt': 'text_1', 'negative_prompt': 'text_2'},
    },
    'inputs': [
      {
        'id': 'text_1',
        'name': 'Prompt',
        'type': 'text',
        'required': true,
        'agent': true,
      },
      {
        'id': 'text_2',
        'name': 'Negative',
        'type': 'text',
        'required': false,
        'agent': true,
      },
    ],
    'outputs': [
      {'id': 'result', 'name': 'Image', 'type': 'image', 'default': true},
    ],
  });

  @override
  Future<void> refresh() async => publish();

  var published = false;
  void publish() {
    published = true;
    notifyListeners();
  }

  @override
  Future<Uint8List> sample(String resource) async => _showroomPng;
  String? get chosen => canvas.selection;
  @override
  Map<String, String> get canvasChoices => {
    'illustrious': 'Illustration',
    if (seededAvailable) 'seeded': 'Seeded',
  };
  @override
  List<LocalImageModel> get models => [
    _model,
    _redraw,
    if (seededAvailable) _seeded,
    if (positiveOnlyAvailable) _positiveOnly,
  ];
  bool positiveOnlyAvailable = false;
  late final _positiveOnly = LocalImageModel.fromJson({
    ..._model.toJson(),
    'id': 'positive-only',
    'canvas': {
      ..._model.canvas!.toJson(),
      'model': 'positive-only',
      'bindings': {'prompt': 'text_1'},
    },
    'inputs': [_model.inputs.firstWhere((input) => input['id'] == 'text_1')],
  });
  bool seededAvailable = false;
  late final _seeded = LocalImageModel.fromJson({
    ..._model.toJson(),
    'id': 'seeded',
    'canvas': {..._model.canvas!.toJson(), 'model': 'seeded'},
    'inputs': [
      ..._model.inputs,
      {'id': 'seed', 'name': 'Seed', 'type': 'integer', 'default': -1},
    ],
  });
  @override
  bool get connected => true;
  late final _redraw = LocalImageModel.fromJson({
    ..._model.toJson(),
    'id': 'illustrious:img2img',
    'model_id': 'illustrious',
    'operation': 'img2img',
    'composition': {
      'revision': 'example',
      'model_id': 'illustrious',
      'operation': 'img2img',
      'family': 'sdxl',
      'references': {'max_count': 0, 'roles': []},
      'loras': {'max_count': 0, 'items': []},
    },
    'canvas': {
      ..._model.canvas!.toJson(),
      'operation': 'img2img',
      'bindings': {..._model.canvas!.bindings, 'image': 'image'},
    },
    'inputs': [
      ..._model.inputs,
      {
        'id': 'image',
        'name': 'Image',
        'type': 'image',
        'agent': true,
        'required': true,
      },
    ],
  });
  LocalWorkflowRequest? last;
  final artworkRequests = <PreparedComputerGeneration>[];
  @override
  Future<void> confirmPublishedWorkflow(
    ComputerWorkflowTarget workflow, {
    bool agent = false,
    LocalConditions conditions = const LocalConditions(),
  }) async {
    if (published) return checkWorkflow(workflow);
    return super.confirmPublishedWorkflow(
      workflow,
      agent: agent,
      conditions: conditions,
    );
  }

  @override
  Future<GenerationOutcome> submitPrepared(
    PreparedComputerGeneration prepared, {
    GenerationTask? task,
    bool agent = false,
    bool Function()? stillCurrent,
    String? owner,
    ComputerSettlement? settle,
    ({int count, double interval})? statusRetry,
  }) async {
    if (stillCurrent?.call() == false) {
      return const GenerationCancelledBeforeStart();
    }
    last = prepared.request;
    if (prepared.origin != null) artworkRequests.add(prepared);
    task?.start(id: 'artwork-job');
    if (owner != null) await settle!(owner, const GenerationRunCompleted());
    return const GenerationRunCompleted();
  }

  @override
  Map<String, dynamic>? showcase(String id) => id == 'illustrious'
      ? {
          'operations': ['txt2img'],
          if (published)
            'samples': [
              for (final e in {
                'portrait': 2000,
                'landscape': 6000,
                'city': null,
              }.entries)
                {
                  'theme': e.key,
                  'thumbnail': '${e.key}-thumb',
                  'image': e.key,
                  'scope': 'general',
                  'source': 'standard',
                  'workflow': 'illustration',
                  'elapsed_ms': e.value,
                },
            ],
          'profile': {
            'name': 'Very long model name for a small display',
            'family': 'SDXL',
            'style': '插画',
            'usage': '角色',
            'series': 'Illustrious',
          },
        }
      : null;
  @override
  Future<void> persistCanvasSelection(String selection) async {}
}

Future<void> _connectSharedCanvas(
  _SharedCanvasComputer computer, {
  Future<List<LocalImageModel>> Function()? modelsResponse,
}) async {
  FlutterSecureStorage.setMockInitialValues({});
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen((request) async {
    final models = await modelsResponse?.call() ?? computer.models;
    request.response.headers.contentType = ContentType.json;
    request.response.write(
      jsonEncode({
        'models': [for (final model in models) model.toJson()],
      }),
    );
    await request.response.close();
  });
  await HttpOverrides.runWithHttpOverrides(
    () => computer.connect('http://127.0.0.1:${server.port}', 'test'),
    _ShowroomLoopback(),
  );
}

class _ShowroomLoopback extends HttpOverrides {}

class _ObservedQueueStorage extends MemoryReplicationQueueStorage {
  FutureOr<void> Function()? beforeFirstSave;
  bool Function(List<ReplicationTask>)? rejectSave;

  @override
  Future<void> save(List<ReplicationTask> tasks) async {
    final callback = beforeFirstSave;
    beforeFirstSave = null;
    if (callback != null) await callback();
    if (rejectSave?.call(tasks) == true) {
      throw const FileSystemException('test append failed');
    }
    await super.save(tasks);
  }
}

class _ObservedQueueMedia extends MemoryStorageFileSystem {
  void Function()? beforeWrite;

  @override
  Future<void> writeBytes(String path, Uint8List bytes) async {
    beforeWrite?.call();
    await super.writeBytes(path, bytes);
  }
}

class _CaptureAgentQueue extends ReplicationQueueNotifier {
  final accepted = <PreparedQueueCanvas>[];

  @override
  ReplicationQueueState build() => const ReplicationQueueState();

  @override
  Future<EnqueueResult> enqueuePreparedCanvas(
    PreparedQueueCanvas prepared, {
    void Function(List<ReplicationTask>)? onAppending,
  }) async {
    accepted.add(prepared);
    return EnqueueResult.saved([prepared.task.id]);
  }
}

class _PausedExecution extends QueueExecutionNotifier {
  @override
  QueueExecutionState build() =>
      const QueueExecutionState(status: QueueExecutionStatus.paused);
}

class _BatchComputer extends _SharedCanvasComputer {
  _BatchComputer(super.testRef);
  final owners = <String>[];
  final loras = <String?>[];
  bool occupied = false, cancelFirst = false;
  @override
  bool get busy => occupied || super.busy;
  @override
  bool get hasJob => occupied || super.hasJob;
  final received = <Map<String, dynamic>>[];
  late final firstSettled = Completer<void>();
  late final settled = Completer<void>();
  Future<void> Function()? insert;

  @override
  Future<GenerationOutcome> submitPrepared(
    PreparedComputerGeneration prepared, {
    GenerationTask? task,
    bool agent = false,
    bool Function()? stillCurrent,
    String? owner,
    ComputerSettlement? settle,
    ({int count, double interval})? statusRetry,
  }) async {
    received.add(prepared.request.inputs);
    loras.add(prepared.request.conditions.loras.firstOrNull?.id);
    owners.add(owner ?? 'foreground');
    if (owner == null) return const GenerationRunCompleted();
    occupied = true;
    notifyListeners();
    if (owners.length == 1) await insert?.call();
    final outcome = cancelFirst && owners.length == 1
        ? const GenerationRunCancelled()
        : const GenerationRunCompleted();
    await settle!(owner, outcome);
    occupied = false;
    notifyListeners();
    if (owners.length == 1) firstSettled.complete();
    if (owners.length == 4) settled.complete();
    return outcome;
  }
}

class _NativeComputer extends _BatchComputer {
  _NativeComputer(super.testRef);
  late final _native = LocalImageModel.fromJson({
    ..._model.toJson(),
    'inputs': [
      ..._model.inputs,
      {
        'id': 'batch_size',
        'type': 'integer',
        'name': 'Batch',
        'agent': true,
        'default': 1,
        'min': 1,
        'max': 4,
      },
    ],
  });
  @override
  List<LocalImageModel> get models => [_native, _redraw];
}

class _HiddenBatchComputer extends _SharedCanvasComputer {
  _HiddenBatchComputer(super.testRef);

  late final _batch = LocalImageModel.fromJson({
    ..._model.toJson(),
    'inputs': [
      ..._model.inputs,
      {
        'id': 'batch_size',
        'type': 'integer',
        'name': 'Batch',
        'default': 2,
        'display': 'hidden',
      },
    ],
  });

  @override
  List<LocalImageModel> get models => [_batch, _redraw];
}

class _SharedCanvasComputer extends _ShowroomComputer {
  _SharedCanvasComputer(this.testRef) : super(testRef);

  final Ref testRef;
  String? externalPromptDuringSelection;
  String? externalPromptDuringLookup;
  bool failSubmission = false;

  final submissions = <Map<String, dynamic>>[];
  final independentInputs = <Map<String, dynamic>>[];
  final deliveries = <(String, List<String>)>[];
  final _stored =
      <
        (String, String, String),
        ({List<String> resources, Map<String, dynamic> metadata})
      >{};

  @override
  Future<void> rememberAgentDelivery({
    required String sessionId,
    required String expectedTarget,
    required String deliveryId,
    required List<String> resources,
    Map<String, dynamic> metadata = const {},
  }) async {
    _stored[(sessionId, expectedTarget, deliveryId)] = (
      resources: resources,
      metadata: metadata,
    );
  }

  @override
  Future<({List<String> resources, Map<String, dynamic> metadata})?>
  findAgentDelivery({
    required String sessionId,
    required String expectedTarget,
    required String deliveryId,
  }) async => _stored[(sessionId, expectedTarget, deliveryId)];

  @override
  Future<void> finishAgentDelivery({
    required String sessionId,
    required String expectedTarget,
    required String deliveryId,
  }) async {
    _stored.remove((sessionId, expectedTarget, deliveryId));
  }

  @override
  Future<List<GeneratedImage>> deliverAgentImages(
    List<String> resources, {
    required String deliveryId,
    required String expectedTarget,
    Uint8List? source,
  }) async {
    expect(expectedTarget, pairingTarget);
    deliveries.add((deliveryId, List.of(resources)));
    if (deliveries.length == 1) {
      throw const FileSystemException('Simulated save failure');
    }
    final bytes = Uint8List.fromList(
      img.encodePng(img.Image(width: 2, height: 2)),
    );
    return [
      for (final id in resources)
        GeneratedImage(id: id, bytes: bytes, width: 2, height: 2),
    ];
  }

  @override
  Future<({String target, Object connection, List<LocalImageModel> models})>
  agentCatalog() async {
    final catalog = await HttpOverrides.runWithHttpOverrides(
      super.agentCatalog,
      _ShowroomLoopback(),
    );
    if (externalPromptDuringLookup case final prompt?) {
      testRef
          .read(generationParamsNotifierProvider.notifier)
          .updatePrompt(prompt);
      externalPromptDuringLookup = null;
    }
    return catalog;
  }

  @override
  Future<String> agentSubmitPrepared(
    PreparedComputerGeneration prepared, {
    String? sessionId,
    bool Function()? stillCurrent,
  }) async {
    if (failSubmission) throw const FormatException('simulated timeout');
    submissions.add(Map<String, dynamic>.from(prepared.request.inputs));
    return 'shared-canvas-job';
  }

  @override
  Future<String> agentSubmit(
    LocalImageModel model,
    Map<String, dynamic> inputs, {
    required String expectedTarget,
    required Object expectedConnection,
    List<String>? outputs,
    LocalConditions conditions = const LocalConditions(),
    bool strictMask = false,
    String? sessionId,
    bool Function()? stillCurrent,
  }) async {
    expect(expectedTarget, pairingTarget);
    expect(stillCurrent?.call(), isTrue);
    independentInputs.add(inputs);
    return 'independent-job';
  }

  @override
  Future<void> persistCanvasSelection(String value) async {
    await super.persistCanvasSelection(value);
    final prompt = externalPromptDuringSelection;
    if (prompt != null) {
      testRef
          .read(generationParamsNotifierProvider.notifier)
          .updatePrompt(prompt);
      externalPromptDuringSelection = null;
    }
  }
}

class _StandaloneComputer extends _ShowroomComputer {
  _StandaloneComputer(super.ref);

  late final _standalone = LocalImageModel.fromJson({
    'id': 'standalone',
    'name': 'Standalone',
    'description': '',
    'inputs': [
      {'id': 'prompt', 'name': 'Prompt', 'type': 'text', 'agent': true},
    ],
    'outputs': [
      {'id': 'result', 'name': 'Image', 'type': 'image', 'default': true},
    ],
  });

  @override
  Map<String, String> get canvasChoices => {'#standalone': 'Standalone'};

  @override
  List<LocalImageModel> get models => [_standalone];
}

class _LongShowroom extends _ShowroomComputer {
  _LongShowroom(super.ref);
  int inserted = 0;
  bool loadingCatalog = false;
  @override
  late final List<LocalModelResource> registry = [
    for (var i = 0; i < 40; i++)
      LocalModelResource.fromJson({
        'id': 'lora-$i',
        'name': 'Style $i',
        'kind': 'lora',
        'family': 'SDXL',
        'state': 'ready',
        'reason': '',
        'models': ['item-0'],
      }),
  ];
  @override
  Map<String, String> get canvasChoices => loadingCatalog
      ? {}
      : {for (var i = -inserted; i < 40; i++) 'item-$i': 'Model $i'};
}

class _ShowroomComputerWithOther extends _ShowroomComputer {
  _ShowroomComputerWithOther(super.ref);
  @override
  Map<String, String> get canvasChoices => {
    ...super.canvasChoices,
    '#standalone': 'Standalone Workflow',
  };
}

class _ShowroomComputerWithDisplay extends _ShowroomComputer {
  _ShowroomComputerWithDisplay(super.ref);
  @override
  Map<String, dynamic>? showcase(String id) => id == 'illustrious'
      ? {
          ...?super.showcase(id),
          'version': 'v1',
          'featured': [
            {
              'image': 'portrait',
              'thumbnail': 'portrait-thumb',
              'theme': 'portrait',
            },
            null,
            null,
          ],
        }
      : null;
}
