import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce_flutter/hive_ce_flutter.dart';
import 'package:image/image.dart' as img;
import 'package:nai_launcher/core/constants/api_constants.dart';
import 'package:nai_launcher/core/constants/storage_keys.dart';
import 'package:nai_launcher/features/artwork/artwork_repository.dart';
import 'package:nai_launcher/features/artwork/creation_store.dart';
import 'package:nai_launcher/features/prompt/domain/studio_draft.dart';
import 'package:nai_launcher/features/creation/domain/lora_selection.dart'
    show LoraMemory;
import 'package:nai_launcher/features/generation/data/models/image/image_params.dart';
import 'package:nai_launcher/features/creation/application/image_workflow_controller.dart';
import 'package:nai_launcher/features/creation/application/canvas_prompt_state.dart';
import 'package:nai_launcher/features/creation/application/canvas_model_operations.dart';
import 'package:nai_launcher/features/creation/application/model_edit_locks.dart';
import 'package:nai_launcher/features/model_catalog/model_compatibility.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/agent_resource_resolver.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/generation_image_read_contract.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/generation_workspace_path_resolver.dart';
import 'package:nai_launcher/features/generation/agent_chat/services/local_generation_toolbox.dart';
import 'package:nai_launcher/features/generation/providers/image_generation_provider.dart';
import 'package:nai_launcher/features/generation/providers/generation/local_generation_controller.dart';
import 'package:nai_launcher/features/generation/providers/generation/local_workflow_draft.dart';
import 'package:nai_launcher/features/queue/providers/replication_queue_provider.dart';
import 'package:nai_launcher/infrastructure/gateway/local_composition.dart';
import 'package:nai_launcher/infrastructure/gateway/local_image_api.dart';

import '../../../helpers/approve_agent_tool.dart';

void main() {
  late Directory hiveTempDir;

  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    hiveTempDir = await Directory.systemTemp.createTemp(
      'nai_launcher_workflow_hive_',
    );
    Hive.init(hiveTempDir.path);
    await Hive.openBox(StorageKeys.settingsBox);
  });

  tearDownAll(() async {
    await Hive.close();
    if (await hiveTempDir.exists()) {
      await hiveTempDir.delete(recursive: true);
    }
  });

  group('ImageWorkflowController', () {
    late ProviderContainer container;

    setUp(() async {
      await Hive.box(StorageKeys.settingsBox).clear();
      container = ProviderContainer();
    });

    tearDown(() {
      container.dispose();
    });

    test('入队审批预备只抽词一次，现场变更与任务冻结彼此独立', () async {
      final scoped = ProviderContainer(
        overrides: [
          localGenerationProvider.overrideWith(_NormalLoraComputer.new),
          canvasPromptProvider.overrideWith(_QueueRandomPrompt.new),
          randomPromptModeProvider.overrideWith(_QueueRandomMode.new),
        ],
      );
      addTearDown(scoped.dispose);
      final computer = scoped.read(localGenerationProvider);
      await computer.canvas.selectCanvas('fixture');
      final input = scoped.read(generationParamsNotifierProvider.notifier);
      input.updatePrompt('manual canvas');
      final operations = scoped.read(canvasModelOperationsProvider);
      final prepared = await operations.prepareCanvasRequest();
      final prompts =
          scoped.read(canvasPromptProvider.notifier) as _QueueRandomPrompt;
      expect(prompts.draws, 1);
      expect(
        scoped.read(generationParamsNotifierProvider).prompt,
        'manual canvas',
      );
      expect(prepared.request.inputs['prompt'], 'random draw 1');
      input.updatePrompt('next canvas');
      expect(
        computer
            .validateManualRequest(prepared.request, prepared.workflow)
            .inputs['prompt'],
        'random draw 1',
      );
      expect(prompts.draws, 1);
      final another = await operations.prepareCanvasRequest();
      expect(another.request.inputs['prompt'], 'random draw 2');
      expect(prepared.request.inputs['prompt'], 'random draw 1');
    });

    test('作品版本重开分别投影配对及底模，回执不会替换已保存的暂停选择', () {
      final scoped = ProviderContainer(
        overrides: [
          localGenerationProvider.overrideWith(_NormalLoraComputer.new),
        ],
      );
      addTearDown(scoped.dispose);
      final computer =
          scoped.read(localGenerationProvider) as _NormalLoraComputer;
      final draft = StudioDraft(['blue sky', '']);
      final image = GeneratedImage(
        id: 'artwork-version-a',
        bytes: _validImageBytes(width: 32, height: 32),
        width: 32,
        height: 32,
        computerReceipt: LocalGenerationReceipt.fromJson({
          'workflow': computer.models.first.id,
          'canvas': computer.models.first.canvas!.toJson(),
          'inputs': {'prompt': 'blue sky'},
          'output_names': {'result': 'image'},
          'composition': {
            'revision': 'v1',
            'loras': [const LocalLora('wash', .2, .2).toJson()],
          },
        }),
      );
      final savedMemory = const LoraMemory()
          .remember(computer.target, 'fixture', const [
            LoraSelection(LocalLora('wash', .9, .3), enabled: false),
            LoraSelection(LocalLora('outline', .4, null)),
          ])
          .remember(computer.target, 'other', const [
            LoraSelection(LocalLora('wash', .7, .29)),
          ]);
      final saved = CreationProgress.read(
        CreationProgress(
          draft.encoded,
          binding: (model: 'fixture', workflow: null),
          loraMemory: savedMemory,
          conditions: const LocalConditions(loras: [LocalLora('wash', .2, .2)]),
        ).encode(),
      );
      final work = StudioWork(image, null, draft, draft, progress: saved);
      expect(
        work.version(draft, computer).conditions.loras.map((item) => item.id),
        ['outline'],
      );
      final selected = work.version(
        draft,
        computer,
        candidate: (model: 'other', workflow: null),
      );
      expect(selected.conditions.loras.single.model, .7);
      final editor = ArtworkEditingDraft(draft, saved);
      final remembered = editor.loraSelectionsFor(
        work.version(draft, computer),
      );
      expect(remembered.first.enabled, isFalse);
      expect(remembered.first.clipStrength, .3);
      final independent = StudioWork(image, null, draft, draft);
      expect(
        independent
            .version(
              draft,
              computer,
              candidate: (model: 'fixture', workflow: null),
            )
            .conditions
            .loras,
        isEmpty,
      );
      computer.peer = 'different-workstation';
      expect(work.version(draft, computer).conditions.loras, isEmpty);
    });

    test('LoRA 候选预演需要人物图，参考、权限与现用权重一起校验', () {
      final capability = LocalComposition.fromJson({
        'revision': 'v1',
        'family': 'sdxl',
        'references': {
          'max_count': 2,
          'roles': [
            for (final role in ['subject', 'style'])
              {
                'id': role,
                'name': role,
                'agent': true,
                'default': .5,
                'min': .1,
                'max': 1.0,
                'max_count': 1,
              },
          ],
        },
        'loras': {
          'max_count': 1,
          'items': [
            {
              'id': 'face',
              'name': 'Face',
              'min': .1,
              'max': 1.0,
              'default': .5,
              'agent': true,
              'requires_role': 'subject',
              'resource_id': 'face-asset',
              'resource_version': 'new',
            },
          ],
        },
        'combinations': [
          {
            'references': {
              'max_count': 1,
              'roles': ['subject'],
            },
            'loras': {
              'max_count': 1,
              'items': ['face'],
            },
            'agent_roles': ['subject'],
            'agent_loras': [],
          },
          {
            'references': {
              'max_count': 1,
              'roles': ['style'],
            },
          },
        ],
      });
      CreationLoraChoice choice(
        List<LocalReference> references, {
        bool agent = false,
        List<LoraSelection> selections = const [],
      }) => CreationLoraChoice.evaluate(
        id: 'face',
        capability: capability,
        conditions: LocalConditions(references: references),
        selections: selections,
        agent: agent,
      );
      const subject = LocalReference('s', 'subject', .5, {
        'resource': 'subject',
      });
      const style = LocalReference('d', 'style', .5, {'resource': 'style'});
      expect(choice([]).availability, CreationLoraAvailability.needsCondition);
      expect(choice([]).requiredRole, 'subject');
      expect(choice([subject]).canAdd, isTrue);
      expect(
        choice([subject], agent: true).availability,
        CreationLoraAvailability.incompatible,
      );
      expect(
        choice([subject, style]).availability,
        CreationLoraAvailability.incompatible,
      );
      expect(
        choice(
          [subject],
          selections: const [
            LoraSelection(
              LocalLora('face', .5, null, resourceVersion: 'old'),
              enabled: false,
            ),
          ],
        ).availability,
        CreationLoraAvailability.incompatible,
      );
    });

    test('文生图可停用引用而保留原图和蒙版，重新选图后恢复引用', () {
      final controller = container.read(
        imageWorkflowControllerProvider.notifier,
      );
      final source = _validImageBytes(width: 64, height: 128);
      final mask = _validImageBytes(width: 64, height: 128);
      controller.useForImageToImage(source);
      controller.onMaskChanged(mask);
      controller.suspendSourceForTextGeneration();

      final textWorkflow = container.read(imageWorkflowControllerProvider);
      final textParams = container.read(generationParamsNotifierProvider);
      expect(textWorkflow.sourceSuspended, isTrue);
      expect(textParams.action, ImageGenerationAction.generate);
      expect(textParams.sourceImage, same(source));
      expect(textParams.maskImage, same(mask));

      controller.useForImageToImage(source);
      expect(
        container.read(imageWorkflowControllerProvider).sourceSuspended,
        isFalse,
      );
      final imageParams = container.read(generationParamsNotifierProvider);
      expect(imageParams.action, ImageGenerationAction.img2img);
      expect(imageParams.sourceImage, same(source));
    });

    test('图片管理原子拒绝非法组合，保留暂停原图直到显式恢复', () async {
      final scoped = ProviderContainer(
        overrides: [
          localGenerationProvider.overrideWith(_CanvasWorkflowComputer.new),
        ],
      );
      addTearDown(scoped.dispose);
      final computer = scoped.read(localGenerationProvider);
      await computer.canvas.selectCanvas('fixture');
      final operations = scoped.read(canvasModelOperationsProvider);
      final flow = scoped.read(imageWorkflowControllerProvider.notifier);
      final source = _validImageBytes(width: 64, height: 128);
      final other = _validImageBytes(width: 96, height: 128);
      flow.useForImageToImage(source);
      flow.suspendSourceForTextGeneration();
      final original = operations.beginEdit();
      expect(operations.imageUses(original).allowsSource, isTrue);
      expect(original.operation, 'txt2img');
      final invalid = await operations.applyImages(
        baseline: original,
        current: () => true,
        source: other,
        mask: null,
        references: [LocalReference('ref', 'unsupported', .5, source)],
      );
      expect(invalid.status, CreationEditStatus.rejected);
      expect(operations.beginEdit().input.sourceImage, same(source));
      expect(operations.beginEdit().composition.references, isEmpty);
      expect(
        (await operations.applyImages(
          baseline: original,
          current: () => true,
          source: source,
          mask: null,
          references: const [],
        )).applied,
        isTrue,
      );
      final paused = operations.beginEdit();
      expect(paused.flow.sourceSuspended, isTrue);
      expect(
        (await operations.applyImages(
          baseline: paused,
          current: () => true,
          source: source,
          mask: null,
          references: const [],
          activateSource: true,
        )).applied,
        isTrue,
      );
      expect(operations.beginEdit().operation, 'img2img');
      expect(
        (await operations.applyImages(
          baseline: paused,
          current: () => true,
          source: null,
          mask: null,
          references: const [],
        )).status,
        CreationEditStatus.stale,
      );
      expect(operations.beginEdit().input.sourceImage, same(source));
    });

    test('画布 LoRA 按配对和底模重启恢复，冻结仅采纳启用项', () async {
      FlutterSecureStorage.setMockInitialValues({});
      ProviderContainer open() => ProviderContainer(
        overrides: [
          localGenerationProvider.overrideWith(_NormalLoraComputer.new),
        ],
      );
      final scoped = open();
      addTearDown(scoped.dispose);
      final computer =
          scoped.read(localGenerationProvider) as _NormalLoraComputer;
      final operations = scoped.read(canvasModelOperationsProvider);
      await computer.canvas.restoreLoras();
      await computer.canvas.selectCanvas('fixture');
      scoped
          .read(generationParamsNotifierProvider.notifier)
          .updatePrompt('landscape');
      expect(operations.beginEdit().selectedLoras, isEmpty);
      final skipped = await operations.addLoraFromShowroom(
        baseline: operations.beginEdit(),
        modelId: 'other',
        loraId: 'wash',
        current: () => true,
        confirm: (_) async => false,
      );
      expect(skipped.applied, isFalse);
      expect(computer.canvas.selection, 'fixture');
      expect(computer.canvas.lorasFor('other'), isEmpty);
      final original = operations.beginEdit();
      final saved = await operations.applyLoras(
        baseline: original,
        selections: const [
          LoraSelection(LocalLora('wash', .72, .31), enabled: false),
          LoraSelection(LocalLora('outline', .82, null)),
        ],
        current: () => true,
      );
      expect(saved.applied, isTrue);
      expect(operations.beginEdit().activeLoraCount, 1);
      final frozen = await operations.prepareCanvasRequest();
      expect(frozen.request.conditions.loras.map((item) => item.id), [
        'outline',
      ]);
      await computer.canvas.selectCanvas('other');
      expect(operations.beginEdit().selectedLoras, isEmpty);
      await computer.canvas.selectCanvas('fixture');
      expect(
        (await operations.applyLoras(
          baseline: original,
          selections: const [],
          current: () => true,
        )).status,
        CreationEditStatus.stale,
      );
      computer.peer = 'another-pair';
      computer.canvas.reconcileCatalog();
      expect(operations.beginEdit().selectedLoras, isEmpty);
      final restored = open();
      addTearDown(restored.dispose);
      final fresh = restored.read(localGenerationProvider).canvas;
      await fresh.restoreLoras();
      fresh.reconcileCatalog();
      expect(
        fresh.selectedLoras.map(
          (item) =>
              (item.id, item.enabled, item.modelStrength, item.clipStrength),
        ),
        [('wash', false, .72, .31), ('outline', true, .82, null)],
      );
      final restoredOperations = restored.read(canvasModelOperationsProvider);
      await restoredOperations.applyLoras(
        baseline: restoredOperations.beginEdit(),
        selections: const [],
        current: () => true,
      );
      final reopened = open();
      addTearDown(reopened.dispose);
      final empty = reopened.read(localGenerationProvider).canvas;
      await empty.restoreLoras();
      empty.reconcileCatalog();
      expect(empty.selectedLoras, isEmpty);
    });

    test('创作撤销只恢复当前成功编辑，与迟到任务和新编辑隔离', () async {
      FlutterSecureStorage.setMockInitialValues({});
      final scoped = ProviderContainer(
        overrides: [
          localGenerationProvider.overrideWith(_NormalLoraComputer.new),
        ],
      );
      addTearDown(scoped.dispose);
      final computer = scoped.read(localGenerationProvider);
      await computer.canvas.selectCanvas('fixture');
      final operations = scoped.read(canvasModelOperationsProvider);
      final before = operations.beginEdit();
      const updated = [LoraSelection(LocalLora('outline', .5, null))];
      expect(
        (await operations.applyLoras(
          baseline: before,
          selections: updated,
          current: () => true,
        )).applied,
        isTrue,
      );
      final change = operations.creationChange(
        before,
        operations.beginEdit(),
        attached: () => true,
      );
      expect(change.before.loras, isEmpty);
      expect(change.after.loras.single.id, 'outline');
      expect(await change.undo(), isTrue);
      expect(operations.beginEdit().selectedLoras, isEmpty);
      expect(await change.undo(), isFalse);
      final again = operations.beginEdit();
      await operations.applyLoras(
        baseline: again,
        selections: updated,
        current: () => true,
      );
      final older = operations.creationChange(
        again,
        operations.beginEdit(),
        attached: () => true,
      );
      await operations.applyLoras(
        baseline: operations.beginEdit(),
        selections: const [LoraSelection(LocalLora('outline', .9, null))],
        current: () => true,
      );
      expect(await older.undo(), isFalse);
      expect(operations.beginEdit().selectedLoras.single.modelStrength, .9);
    });

    test('确认后的共享文生图在提交失败后仍是手动和队列的当前模式', () async {
      final scoped = ProviderContainer(
        overrides: [
          localGenerationProvider.overrideWith(_CanvasWorkflowComputer.new),
        ],
      );
      addTearDown(scoped.dispose);
      final pc =
          scoped.read(localGenerationProvider) as _CanvasWorkflowComputer;
      final canvas = pc.canvas;
      await canvas.selectCanvas('fixture');
      final flow = scoped.read(imageWorkflowControllerProvider.notifier);
      final source = _validImageBytes(width: 64, height: 128);
      flow.useForImageToImage(source);
      final params = scoped.read(generationParamsNotifierProvider.notifier);
      params.updatePrompt('old canvas prompt');
      final operations = scoped.read(canvasModelOperationsProvider);
      final baseline = operations.beginEdit();
      expect(baseline.operation, 'img2img');

      final plan =
          operations.planSharedCanvasGeneration(
                baseline: baseline,
                workflow: pc.models.first,
                inputs: {'prompt': 'new canvas prompt'},
              )
              as PreparedCanvasAgentEdit;
      expect(plan.switchesToTextOnly, isTrue);
      final rejected = await operations.applyPreparedCanvasEdit(
        plan,
        current: () => true,
      );
      expect(rejected.outcome.code, 'confirmation_required');
      expect(operations.beginEdit().operation, 'img2img');
      expect(
        scoped.read(generationParamsNotifierProvider).prompt,
        'old canvas prompt',
      );
      expect(pc.sent, isEmpty);

      final committed =
          await operations.applyPreparedCanvasEdit(
                plan,
                current: () => true,
                approveTextOnly: true,
              )
              as CanvasAgentGenerationReady;
      final failure = await pc.submitPrepared(committed.prepared, agent: true);
      expect(failure, isA<GenerationRunFailed>());
      final retry = operations.beginEdit();
      expect(retry.operation, 'txt2img');
      expect(retry.input.prompt, 'new canvas prompt');
      expect(retry.input.sourceImage, same(source));
      final manual = await operations.prepareCanvasRequest(reviewed: retry);
      await pc.submitPrepared(
        pc.prepareGeneration(
          manual.request,
          workflow: manual.workflow,
          source: GenerationSource.canvas,
        ),
      );
      final queued =
          pc.prepareQueuedCanvas(retry.flow, retry.input)['computer'] as Map;
      expect(queued.containsKey('workflow'), isFalse);
      expect(queued['version'], {
        'model': 'fixture',
        'operation': 'txt2img',
        'revision': 'v1',
      });
      expect(queued['inputs'], {'prompt': 'new canvas prompt'});
      expect(pc.sent.map((item) => item.request.version?.operation), [
        'txt2img',
        'txt2img',
      ]);
      expect(pc.sent.last.request.inputs, queued['inputs']);
      expect(
        (await operations.applyPreparedCanvasEdit(
          plan,
          current: () => true,
          approveTextOnly: true,
        )).outcome.code,
        'target_changed',
      );
    });

    test('普通助手向同模型的隐藏专用工作流发单，手动和入队保留明确拒绝', () async {
      FlutterSecureStorage.setMockInitialValues({});
      final manual = _CanvasWorkflowComputer._model(
        'fixture-manual',
        'txt2img',
      );
      final special = LocalImageModel.fromJson({
        ...manual.toJson(),
        'id': 'fixture-special:txt2img',
        'canvas': {...manual.canvas!.toJson(), 'model': 'fixture-special'},
        'composition': {
          'revision': 'v1',
          'model_id': 'fixture-special',
          'operation': 'txt2img',
          'family': 'sdxl',
          'references': {'max_count': 0, 'roles': []},
          'loras': {'max_count': 0, 'items': []},
        },
        'inputs': [
          ...manual.inputs,
          {
            'id': 'agent_style',
            'type': 'integer',
            'name': 'Agent style',
            'display': 'hidden',
            'required': true,
            'agent': true,
            'min': 1,
            'max': 9,
          },
        ],
      });
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final submitted = <Map<String, dynamic>>[];
      var description = special.description;
      server.listen((request) async {
        final response = request.response;
        response.headers.contentType = ContentType.json;
        switch ((request.method, request.uri.path)) {
          case ('GET', '/models'):
            response.write(
              jsonEncode({
                'models': [
                  manual.toJson(),
                  {...special.toJson(), 'description': description},
                ],
              }),
            );
          case ('POST', '/generate'):
            submitted.add(jsonDecode(await utf8.decoder.bind(request).join()));
            response.write(jsonEncode({'id': 'agent-special-task'}));
          default:
            response.statusCode = HttpStatus.notFound;
        }
        await response.close();
      });

      await HttpOverrides.runWithHttpOverrides(() async {
        final ref = container.read(Provider<Ref>((ref) => ref));
        final pc = container.read(localGenerationProvider);
        await pc.connect('http://127.0.0.1:${server.port}', 'test-code');
        expect(pc.models.map((item) => item.id), ['fixture-manual']);
        expect(pc.publishedWorkflow('fixture-special:txt2img'), isNotNull);
        final toolbox = LocalGenerationToolbox(
          ref,
          resolver: AgentResourceResolver(ref),
          readAttachedImage: (_) => null,
          readContract: GenerationImageReadContract(
            GenerationWorkspacePathResolver(),
          ),
          activeSessionId: () => 'agent-special-session',
          onPairingRejected: (_) async {},
        );
        final run = toolbox.tools().singleWhere(
          (tool) => tool.name == 'run_local_generation',
        );
        final result = await executeApprovedAgentTool(run, 'special', {
          'model_id': 'fixture-special',
          'operation': 'txt2img',
          'revision': 'v1',
          'target': 'canvas',
          'inputs': {'prompt': 'agent portrait', 'agent_style': 7},
        });
        expect(result.isError, isFalse, reason: result.details.toString());
        expect(result.details['task_id'], 'agent-special-task');
        final post = submitted.single;
        expect(post['model_id'], 'fixture-special');
        expect(post['operation'], 'txt2img');
        expect(post['revision'], 'v1');
        expect(post['mode'], 'agent');
        expect(post['inputs'], {'prompt': 'agent portrait', 'agent_style': 7});

        description = 'Refreshed display description';
        await pc.refresh();
        final operations = container.read(canvasModelOperationsProvider);
        final edited = operations.beginEdit();
        expect(edited.original!.model.id, 'fixture-special:txt2img');
        expect(edited.original!.model.description, description);
        expect(edited.original!.parameters.values['agent_style'], 7);
        await expectLater(
          operations.prepareCanvasRequest(reviewed: edited),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains('agent_style'),
            ),
          ),
        );
        expect(
          () => pc.prepareQueuedCanvas(edited.flow, edited.input),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              contains('agent_style'),
            ),
          ),
        );
        expect(submitted, hasLength(1));
        expect(edited.original!.parameters.values['agent_style'], 7);
      }, _WorkflowLoopback());
    });

    test('旧锁画幅超出刷新范围时，必须明确纠正两个尺寸才能进入授权', () {
      LocalImageModel model(int edge) => LocalImageModel.fromJson({
        'id': 'dimensions',
        'name': 'Dimensions',
        'description': '',
        'inputs': [
          for (final id in ['width', 'height'])
            {
              'id': id,
              'name': id,
              'type': 'integer',
              'default': edge,
              'min': 256,
              'max': edge,
              'step': 64,
              'required': false,
              'agent': true,
            },
        ],
        'outputs': [
          {'id': 'result', 'type': 'image', 'name': 'Result', 'default': true},
        ],
      });
      final saved = LocalWorkflowDraft(
        model(1024),
      ).parameters.withLocks({'ratio'});
      final refreshed = LocalWorkflowDraft(
        model(768),
      ).parameters.restore(saved.encode());
      expect(refreshed.conflictingValues, {'width': 1024, 'height': 1024});
      expect((refreshed.width, refreshed.height), (768, 768));

      Set<String> scope(ModelSwitchRequest request) => requestedModelEditLocks(
        request,
        model: 'dimensions',
        locks: refreshed.locks,
        requested: const {'ratio'},
        previous: refreshed,
        destination: refreshed,
      );
      const partial = ModelSwitchRequest(
        modelId: 'dimensions',
        patch: {'width': 768},
      );
      const complete = ModelSwitchRequest(
        modelId: 'dimensions',
        patch: {'width': 768, 'height': 768},
      );
      expect(scope(partial), isEmpty);
      expect(scope(complete), {'ratio'});
      final resolved = refreshed.change(
        complete.patch,
        agent: true,
        explicit: scope(complete),
      );
      expect(resolved.conflicts, isEmpty);
      expect(resolved.locks, {'ratio'});
      expect(
        changedModelEditLocks(
          scope(complete),
          previousModel: 'dimensions',
          nextModel: 'dimensions',
          previous: refreshed,
          next: resolved,
        ),
        {
          'ratio': [768, 768],
        },
      );
    });

    test(
      'enterEnhanceMode should project source dimensions into generation params',
      () {
        final controller = container.read(
          imageWorkflowControllerProvider.notifier,
        );
        final paramsNotifier = container.read(
          generationParamsNotifierProvider.notifier,
        );

        paramsNotifier.updateSize(832, 1216, persist: false);
        paramsNotifier.updateStrength(0.7);
        paramsNotifier.updateNoise(0.0);
        paramsNotifier.setSourceImage(Uint8List.fromList([1, 2, 3]));

        controller.setSourceImageDimensions(768, 1024);
        controller.enterEnhanceMode();
        controller.updateEnhanceUpscaleFactor(1.5);
        controller.updateEnhanceIndividualSettings(strength: 0.42, noise: 0.16);

        final workflow = container.read(imageWorkflowControllerProvider);
        final params = container.read(generationParamsNotifierProvider);

        expect(workflow.mode, ImageWorkflowMode.enhance);
        expect(params.action, ImageGenerationAction.img2img);
        expect(params.width, equals(1152));
        expect(params.height, equals(1536));
        expect(params.strength, equals(0.42));
        expect(params.noise, equals(0.16));
      },
    );

    test('exitEnhanceMode should restore original img2img params', () {
      final controller = container.read(
        imageWorkflowControllerProvider.notifier,
      );
      final paramsNotifier = container.read(
        generationParamsNotifierProvider.notifier,
      );

      paramsNotifier.updateSize(832, 1216, persist: false);
      paramsNotifier.updateStrength(0.63);
      paramsNotifier.updateNoise(0.04);
      paramsNotifier.setSourceImage(Uint8List.fromList([1, 2, 3]));

      controller.setSourceImageDimensions(768, 1024);
      controller.enterEnhanceMode();
      controller.updateEnhanceUpscaleFactor(1.5);
      controller.exitEnhanceMode();

      final workflow = container.read(imageWorkflowControllerProvider);
      final params = container.read(generationParamsNotifierProvider);

      expect(workflow.mode, ImageWorkflowMode.base);
      // 源图仍在，尺寸跟随源图而不是载入前的 832x1216
      expect(params.width, equals(768));
      expect(params.height, equals(1024));
      expect(params.strength, equals(0.63));
      expect(params.noise, equals(0.04));
    });

    test(
      'manual strength and noise edits should survive an enhance round-trip',
      () {
        final controller = container.read(
          imageWorkflowControllerProvider.notifier,
        );
        final paramsNotifier = container.read(
          generationParamsNotifierProvider.notifier,
        );

        paramsNotifier.updateSize(832, 1216, persist: false);
        paramsNotifier.updateStrength(0.7);
        paramsNotifier.updateNoise(0.0);
        controller.replaceSourceImage(
          _validImageBytes(width: 768, height: 1024),
          sourceWidth: 768,
          sourceHeight: 1024,
        );

        paramsNotifier.updateStrength(0.4);
        paramsNotifier.updateNoise(0.12);

        controller.enterEnhanceMode();
        final enhanced = container.read(generationParamsNotifierProvider);
        expect(enhanced.strength, equals(0.5));
        expect(enhanced.noise, equals(0.0));

        controller.exitEnhanceMode();

        final params = container.read(generationParamsNotifierProvider);
        expect(params.strength, equals(0.4));
        expect(params.noise, equals(0.12));
      },
    );

    test(
      'manual strength and noise edits should survive an upscale round-trip',
      () {
        final controller = container.read(
          imageWorkflowControllerProvider.notifier,
        );
        final paramsNotifier = container.read(
          generationParamsNotifierProvider.notifier,
        );

        paramsNotifier.updateSize(832, 1216, persist: false);
        paramsNotifier.updateStrength(0.7);
        paramsNotifier.updateNoise(0.0);
        controller.replaceSourceImage(
          _validImageBytes(width: 768, height: 1024),
          sourceWidth: 768,
          sourceHeight: 1024,
        );

        paramsNotifier.updateStrength(0.4);
        paramsNotifier.updateNoise(0.12);

        controller.enterUpscaleMode();
        controller.exitUpscaleMode();

        final params = container.read(generationParamsNotifierProvider);
        expect(params.strength, equals(0.4));
        expect(params.noise, equals(0.12));
      },
    );

    test(
      'manual strength and noise edits should survive an inpaint round-trip',
      () {
        final controller = container.read(
          imageWorkflowControllerProvider.notifier,
        );
        final paramsNotifier = container.read(
          generationParamsNotifierProvider.notifier,
        );

        paramsNotifier.updateSize(832, 1216, persist: false);
        paramsNotifier.updateStrength(0.7);
        paramsNotifier.updateNoise(0.0);
        controller.replaceSourceImage(
          _validImageBytes(width: 768, height: 1024),
          sourceWidth: 768,
          sourceHeight: 1024,
        );

        paramsNotifier.updateStrength(0.4);
        paramsNotifier.updateNoise(0.12);

        controller.applyInpaintEditorResult(
          maskImage: _validMaskBytes(width: 768, height: 1024),
          focusedInpaintEnabled: false,
          focusedSelectionRect: null,
          minimumContextMegaPixels: 88,
        );
        controller.enterBaseMode();

        final params = container.read(generationParamsNotifierProvider);
        expect(params.strength, equals(0.4));
        expect(params.noise, equals(0.12));
      },
    );

    test(
      'variation strength applied after the source load should survive an enhance round-trip',
      () {
        final controller = container.read(
          imageWorkflowControllerProvider.notifier,
        );
        final paramsNotifier = container.read(
          generationParamsNotifierProvider.notifier,
        );

        paramsNotifier.updateStrength(0.7);
        paramsNotifier.updateNoise(0.0);
        // 变体入口的顺序：先装源图并回到 base，再写入变体强度
        controller.replaceSourceImage(
          _validImageBytes(width: 768, height: 1024),
          sourceWidth: 768,
          sourceHeight: 1024,
        );
        controller.enterBaseMode(clearMask: true);
        paramsNotifier.updateStrength(0.45);
        paramsNotifier.updateNoise(0.0);

        controller.enterEnhanceMode();
        controller.exitEnhanceMode();

        final params = container.read(generationParamsNotifierProvider);
        expect(params.strength, equals(0.45));
      },
    );

    test(
      'leaving enhance for upscale should consume the enhance entry snapshot',
      () {
        final controller = container.read(
          imageWorkflowControllerProvider.notifier,
        );
        final paramsNotifier = container.read(
          generationParamsNotifierProvider.notifier,
        );

        paramsNotifier.updateStrength(0.4);
        paramsNotifier.updateNoise(0.12);
        paramsNotifier.setSourceImage(
          _validImageBytes(width: 768, height: 1024),
        );

        controller.enterEnhanceMode();
        expect(
          container.read(imageWorkflowControllerProvider).enhanceEntryStrength,
          equals(0.4),
        );

        controller.enterUpscaleMode();

        final workflow = container.read(imageWorkflowControllerProvider);
        expect(workflow.mode, ImageWorkflowMode.upscale);
        expect(workflow.enhanceEntryStrength, isNull);
        expect(workflow.enhanceEntryNoise, isNull);

        final params = container.read(generationParamsNotifierProvider);
        expect(params.strength, equals(0.4));
        expect(params.noise, equals(0.12));
      },
    );

    test('exitEnhanceMode should keep the loaded source resolution', () {
      final controller = container.read(
        imageWorkflowControllerProvider.notifier,
      );
      final paramsNotifier = container.read(
        generationParamsNotifierProvider.notifier,
      );

      paramsNotifier.updateSize(832, 1216, persist: false);
      controller.replaceSourceImage(
        _validImageBytes(width: 768, height: 1024),
        sourceWidth: 768,
        sourceHeight: 1024,
      );

      final loaded = container.read(generationParamsNotifierProvider);
      final loadedSize = (loaded.width, loaded.height);
      expect(loadedSize, isNot(equals((832, 1216))));

      controller.enterEnhanceMode();
      controller.updateEnhanceUpscaleFactor(1.5);
      final enhanced = container.read(generationParamsNotifierProvider);
      expect((enhanced.width, enhanced.height), isNot(equals(loadedSize)));

      controller.exitEnhanceMode();

      final params = container.read(generationParamsNotifierProvider);
      expect((params.width, params.height), equals(loadedSize));
    });

    test('exitUpscaleMode should keep the loaded source resolution', () {
      final controller = container.read(
        imageWorkflowControllerProvider.notifier,
      );
      final paramsNotifier = container.read(
        generationParamsNotifierProvider.notifier,
      );

      paramsNotifier.updateSize(832, 1216, persist: false);
      controller.replaceSourceImage(
        _validImageBytes(width: 768, height: 1024),
        sourceWidth: 768,
        sourceHeight: 1024,
      );

      final loaded = container.read(generationParamsNotifierProvider);
      final loadedSize = (loaded.width, loaded.height);
      expect(loadedSize, isNot(equals((832, 1216))));

      controller.enterUpscaleMode();
      controller.exitUpscaleMode();

      final params = container.read(generationParamsNotifierProvider);
      expect((params.width, params.height), equals(loadedSize));
    });

    test('both routes out of enhance should agree on the resulting size', () {
      final controller = container.read(
        imageWorkflowControllerProvider.notifier,
      );
      final paramsNotifier = container.read(
        generationParamsNotifierProvider.notifier,
      );

      paramsNotifier.updateSize(832, 1216, persist: false);
      controller.replaceSourceImage(
        _validImageBytes(width: 768, height: 1024),
        sourceWidth: 768,
        sourceHeight: 1024,
      );

      controller.enterEnhanceMode();
      controller.updateEnhanceUpscaleFactor(1.5);
      controller.exitEnhanceMode();
      final viaExit = container.read(generationParamsNotifierProvider);

      controller.enterEnhanceMode();
      controller.updateEnhanceUpscaleFactor(1.5);
      controller.enterBaseMode(clearMask: false);
      final viaBaseMode = container.read(generationParamsNotifierProvider);

      expect((
        viaExit.width,
        viaExit.height,
      ), equals((viaBaseMode.width, viaBaseMode.height)));
    });

    test(
      'replaceSourceImageInInpaintMode should restore base workflow before generating with the new source',
      () {
        final controller = container.read(
          imageWorkflowControllerProvider.notifier,
        );
        final paramsNotifier = container.read(
          generationParamsNotifierProvider.notifier,
        );

        paramsNotifier.updateModel(
          ImageModels.animeDiffusionV45Full,
          persist: false,
        );
        paramsNotifier.setSourceImage(Uint8List.fromList([1, 2, 3]));
        paramsNotifier.setMaskImage(Uint8List.fromList([9, 9, 9]));
        controller.enterInpaintMode();

        controller.replaceSourceImage(
          _validImageBytes(width: 512, height: 768),
          sourceWidth: 512,
          sourceHeight: 768,
        );

        final workflow = container.read(imageWorkflowControllerProvider);
        final params = container.read(generationParamsNotifierProvider);

        expect(workflow.mode, ImageWorkflowMode.base);
        expect(params.maskImage, isNull);
        expect(params.action, ImageGenerationAction.img2img);
        expect(params.model, ImageModels.animeDiffusionV45Full);
        expect(params.width, equals(512));
        expect(params.height, equals(768));
      },
    );

    test(
      'replaceSourceImage should keep import bytes while applying the official web bucket',
      () {
        final controller = container.read(
          imageWorkflowControllerProvider.notifier,
        );
        final paramsNotifier = container.read(
          generationParamsNotifierProvider.notifier,
        );

        paramsNotifier.updateModel(
          ImageModels.animeDiffusionV45Curated,
          persist: false,
        );
        paramsNotifier.updateSize(832, 1216, persist: false);

        final original = _validImageBytes(width: 1500, height: 900);

        controller.replaceSourceImage(original);

        final workflow = container.read(imageWorkflowControllerProvider);
        final params = container.read(generationParamsNotifierProvider);
        final source = img.decodeImage(params.sourceImage!);

        expect(workflow.sourceWidth, equals(1472));
        expect(workflow.sourceHeight, equals(896));
        expect(workflow.sourceImageWidth, equals(1500));
        expect(workflow.sourceImageHeight, equals(900));
        expect(params.width, equals(1472));
        expect(params.height, equals(896));
        expect(params.sourceImage, same(original));
        expect(source!.width, equals(1500));
        expect(source.height, equals(900));
        expect(params.action, ImageGenerationAction.img2img);
      },
    );

    test(
      'replaceSourceImageAsync should keep import bytes while applying the official web bucket',
      () async {
        final controller = container.read(
          imageWorkflowControllerProvider.notifier,
        );
        final paramsNotifier = container.read(
          generationParamsNotifierProvider.notifier,
        );

        paramsNotifier.updateModel(
          ImageModels.animeDiffusionV45Curated,
          persist: false,
        );
        paramsNotifier.updateSize(832, 1216, persist: false);

        final original = _validImageBytes(width: 1500, height: 900);

        await controller.replaceSourceImageAsync(original);

        final workflow = container.read(imageWorkflowControllerProvider);
        final params = container.read(generationParamsNotifierProvider);
        final source = img.decodeImage(params.sourceImage!);

        expect(workflow.sourceWidth, equals(1472));
        expect(workflow.sourceHeight, equals(896));
        expect(workflow.sourceImageWidth, equals(1500));
        expect(workflow.sourceImageHeight, equals(900));
        expect(params.width, equals(1472));
        expect(params.height, equals(896));
        expect(params.sourceImage, same(original));
        expect(source!.width, equals(1500));
        expect(source.height, equals(900));
        expect(params.action, ImageGenerationAction.img2img);
      },
    );

    test(
      'updateEnhanceUpscaleFactor should clamp unsupported values to web range',
      () {
        final controller = container.read(
          imageWorkflowControllerProvider.notifier,
        );
        final paramsNotifier = container.read(
          generationParamsNotifierProvider.notifier,
        );

        paramsNotifier.setSourceImage(Uint8List.fromList([1, 2, 3]));
        controller.setSourceImageDimensions(768, 1024);
        controller.enterEnhanceMode();

        // 官网没有 4x，回落到当前源图最大的可用档
        controller.updateEnhanceUpscaleFactor(4.0);
        expect(
          container.read(imageWorkflowControllerProvider).enhance.upscaleFactor,
          equals(2.0),
        );

        // 832×1216 只给 1.5x / 1x，2x 同样要回落
        controller.setSourceImageDimensions(832, 1216);
        controller.updateEnhanceUpscaleFactor(2.0);
        expect(
          container.read(imageWorkflowControllerProvider).enhance.upscaleFactor,
          equals(1.5),
        );
      },
    );

    test('enterBaseMode from enhance should restore base workflow', () {
      final controller = container.read(
        imageWorkflowControllerProvider.notifier,
      );
      final paramsNotifier = container.read(
        generationParamsNotifierProvider.notifier,
      );

      paramsNotifier.setSourceImage(Uint8List.fromList([1, 2, 3]));
      controller.enterEnhanceMode();

      controller.enterBaseMode();

      final workflow = container.read(imageWorkflowControllerProvider);

      expect(workflow.mode, ImageWorkflowMode.base);
      expect(workflow.isPanelExpanded, isTrue);
    });

    test(
      'focused inpaint settings should expose web-aligned defaults and updates',
      () {
        final controller = container.read(
          imageWorkflowControllerProvider.notifier,
        );

        var workflow = container.read(imageWorkflowControllerProvider);
        expect(workflow.focusedInpaintEnabled, isFalse);
        expect(workflow.minimumContextMegaPixels, equals(88.0));

        controller.setFocusedSelectionRect(
          const Rect.fromLTWH(100, 120, 200, 220),
        );
        controller.setFocusedInpaintEnabled(false);
        controller.setMinimumContextMegaPixels(120);

        workflow = container.read(imageWorkflowControllerProvider);
        expect(workflow.focusedInpaintEnabled, isFalse);
        expect(workflow.minimumContextMegaPixels, equals(120.0));
        expect(workflow.focusedSelectionRect, isNull);
      },
    );

    test(
      'focused inpaint minimum context should clamp to safe lower bound',
      () {
        final controller = container.read(
          imageWorkflowControllerProvider.notifier,
        );
        final paramsNotifier = container.read(
          generationParamsNotifierProvider.notifier,
        );

        controller.setMinimumContextMegaPixels(0);

        var workflow = container.read(imageWorkflowControllerProvider);
        expect(workflow.minimumContextMegaPixels, equals(16.0));

        paramsNotifier.setSourceImage(
          _validImageBytes(width: 768, height: 1024),
        );
        controller.applyInpaintEditorResult(
          maskImage: Uint8List.fromList([9, 9, 9]),
          focusedInpaintEnabled: true,
          focusedSelectionRect: const Rect.fromLTWH(120, 160, 240, 320),
          minimumContextMegaPixels: 0,
        );

        workflow = container.read(imageWorkflowControllerProvider);
        expect(workflow.minimumContextMegaPixels, equals(16.0));
      },
    );

    test(
      'focused selection rect should persist and clear with workflow resets',
      () {
        final controller = container.read(
          imageWorkflowControllerProvider.notifier,
        );
        final paramsNotifier = container.read(
          generationParamsNotifierProvider.notifier,
        );

        paramsNotifier.setSourceImage(
          _validImageBytes(width: 768, height: 1024),
        );
        controller.setFocusedSelectionRect(
          const Rect.fromLTWH(120, 160, 240, 320),
        );

        var workflow = container.read(imageWorkflowControllerProvider);
        expect(
          workflow.focusedSelectionRect,
          const Rect.fromLTWH(120, 160, 240, 320),
        );

        controller.enterBaseMode(clearMask: true);
        workflow = container.read(imageWorkflowControllerProvider);
        expect(workflow.focusedSelectionRect, isNull);
      },
    );

    test(
      'enterInpaintMode should sync request size to source image dimensions',
      () {
        final controller = container.read(
          imageWorkflowControllerProvider.notifier,
        );
        final paramsNotifier = container.read(
          generationParamsNotifierProvider.notifier,
        );

        paramsNotifier.updateSize(832, 1216, persist: false);

        controller.replaceSourceImage(
          _validImageBytes(width: 768, height: 1024),
        );
        controller.enterInpaintMode();
        controller.onMaskChanged(Uint8List.fromList([9, 9, 9]));

        final params = container.read(generationParamsNotifierProvider);

        expect(params.width, equals(768));
        expect(params.height, equals(1024));
        expect(params.action, ImageGenerationAction.infill);
      },
    );

    test(
      'applyInpaintEditorResult should commit focused inpaint state in one coherent transition',
      () {
        final controller = container.read(
          imageWorkflowControllerProvider.notifier,
        );
        final paramsNotifier = container.read(
          generationParamsNotifierProvider.notifier,
        );

        paramsNotifier.updateModel(
          ImageModels.animeDiffusionV45Full,
          persist: false,
        );
        paramsNotifier.updateSize(832, 1216, persist: false);
        controller.replaceSourceImage(
          _validImageBytes(width: 1536, height: 2304),
        );
        controller.enterEnhanceMode();

        controller.applyInpaintEditorResult(
          maskImage: Uint8List.fromList([9, 9, 9]),
          focusedInpaintEnabled: true,
          focusedSelectionRect: const Rect.fromLTWH(120, 160, 360, 420),
          minimumContextMegaPixels: 120,
        );

        final workflow = container.read(imageWorkflowControllerProvider);
        final params = container.read(generationParamsNotifierProvider);

        expect(workflow.mode, ImageWorkflowMode.inpaint);
        expect(workflow.isPanelExpanded, isTrue);
        expect(workflow.focusedInpaintEnabled, isTrue);
        expect(
          workflow.focusedSelectionRect,
          const Rect.fromLTWH(120, 160, 360, 420),
        );
        expect(workflow.minimumContextMegaPixels, equals(120.0));
        expect(params.width, equals(1408));
        expect(params.height, equals(2112));
        expect(params.maskImage, isNotNull);
        expect(params.isOutpaint, isFalse);
        expect(params.action, ImageGenerationAction.infill);
        expect(params.model, equals(ImageModels.animeDiffusionV45Full));
      },
    );

    test(
      'applyInpaintEditorResult can atomically replace source and mask for outpaint',
      () {
        final controller = container.read(
          imageWorkflowControllerProvider.notifier,
        );

        controller.replaceSourceImage(
          _validImageBytes(width: 1024, height: 1216),
        );

        final expandedSource = _validImageBytes(width: 1472, height: 1664);
        final expandedMask = _validMaskBytes(width: 1472, height: 1664);

        controller.applyInpaintEditorResult(
          sourceImage: expandedSource,
          sourceWidth: 1472,
          sourceHeight: 1664,
          maskImage: expandedMask,
          focusedInpaintEnabled: true,
          focusedSelectionRect: const Rect.fromLTWH(64, 96, 512, 640),
          minimumContextMegaPixels: 88,
          forceDisableFocusedInpaint: true,
        );

        final workflow = container.read(imageWorkflowControllerProvider);
        final params = container.read(generationParamsNotifierProvider);

        expect(workflow.mode, ImageWorkflowMode.inpaint);
        expect(workflow.sourceWidth, equals(1472));
        expect(workflow.sourceHeight, equals(1664));
        expect(workflow.sourceImageWidth, equals(1472));
        expect(workflow.sourceImageHeight, equals(1664));
        expect(workflow.isOutpaint, isTrue);
        expect(workflow.focusedInpaintEnabled, isFalse);
        expect(workflow.focusedSelectionRect, isNull);
        expect(params.sourceImage, same(expandedSource));
        expect(params.maskImage, same(expandedMask));
        expect(params.width, equals(1472));
        expect(params.height, equals(1664));
        expect(params.isOutpaint, isTrue);
        expect(params.action, ImageGenerationAction.infill);
      },
    );

    test(
      'applyInpaintEditorResult stores working source dimensions separately from request dimensions',
      () {
        final controller = container.read(
          imageWorkflowControllerProvider.notifier,
        );
        final workingSource = _validImageBytes(width: 1500, height: 900);
        final workingMask = _validMaskBytes(width: 1500, height: 900);

        controller.applyInpaintEditorResult(
          sourceImage: workingSource,
          sourceWidth: 1500,
          sourceHeight: 900,
          sourceIsOutpaint: false,
          maskImage: workingMask,
          focusedInpaintEnabled: true,
          focusedSelectionRect: const Rect.fromLTWH(120, 160, 900, 500),
          minimumContextMegaPixels: 88,
        );

        final workflow = container.read(imageWorkflowControllerProvider);
        final params = container.read(generationParamsNotifierProvider);

        expect((workflow.sourceWidth, workflow.sourceHeight), (1472, 896));
        expect(
          (workflow.sourceImageWidth, workflow.sourceImageHeight),
          (1500, 900),
        );
        expect(params.sourceImage, same(workingSource));
        expect((params.width, params.height), (1472, 896));
        expect(params.isOutpaint, isFalse);
        expect(workflow.focusedInpaintEnabled, isTrue);
      },
    );

    test(
      'applyInpaintEditorResult preserves an explicit editor compression target',
      () {
        final controller = container.read(
          imageWorkflowControllerProvider.notifier,
        );
        final source = _validImageBytes(width: 1344, height: 640);
        final mask = _validMaskBytes(width: 1344, height: 640);

        controller.applyInpaintEditorResult(
          sourceImage: source,
          sourceWidth: 1344,
          sourceHeight: 640,
          sourceIsOutpaint: false,
          requestSize: (width: 1344, height: 640),
          maskImage: mask,
          focusedInpaintEnabled: true,
          focusedSelectionRect: const Rect.fromLTWH(128, 64, 640, 320),
          minimumContextMegaPixels: 88,
        );

        final workflow = container.read(imageWorkflowControllerProvider);
        final params = container.read(generationParamsNotifierProvider);
        expect((workflow.sourceWidth, workflow.sourceHeight), (1344, 640));
        expect(
          (workflow.sourceImageWidth, workflow.sourceImageHeight),
          (1344, 640),
        );
        expect((params.width, params.height), (1344, 640));
        expect(params.sourceImage, same(source));
        expect(params.maskImage, same(mask));
        expect(workflow.focusedInpaintEnabled, isTrue);
      },
    );

    test(
      'applyInpaintEditorResult keeps a focus outpaint crop over a selection',
      () {
        final controller = container.read(
          imageWorkflowControllerProvider.notifier,
        );
        final canvas = _validImageBytes(width: 1216, height: 1216);
        final mask = _validMaskBytes(width: 1216, height: 1216);

        controller.applyInpaintEditorResult(
          sourceImage: canvas,
          sourceWidth: 1216,
          sourceHeight: 1216,
          sourceIsOutpaint: false,
          maskImage: mask,
          focusedInpaintEnabled: true,
          focusedSelectionRect: const Rect.fromLTWH(0, 0, 256, 256),
          focusedContextCrop: const Rect.fromLTWH(384, 0, 832, 1216),
          minimumContextMegaPixels: 88,
        );

        final workflow = container.read(imageWorkflowControllerProvider);
        final params = container.read(generationParamsNotifierProvider);
        expect(workflow.focusedInpaintEnabled, isTrue);
        expect(
          workflow.focusedContextCrop,
          const Rect.fromLTWH(384, 0, 832, 1216),
        );
        expect(workflow.focusedSelectionRect, isNull);
        expect(workflow.isOutpaint, isFalse);
        expect(
          (workflow.sourceImageWidth, workflow.sourceImageHeight),
          (1216, 1216),
        );
        expect(params.sourceImage, same(canvas));
        expect(params.maskImage, same(mask));
        expect(params.isOutpaint, isFalse);
      },
    );

    test('a fixed frame outside the source stays focused for validation', () {
      final controller = container.read(
        imageWorkflowControllerProvider.notifier,
      );

      controller.applyInpaintEditorResult(
        sourceImage: _validImageBytes(width: 1216, height: 1216),
        sourceWidth: 1216,
        sourceHeight: 1216,
        sourceIsOutpaint: false,
        maskImage: _validMaskBytes(width: 1216, height: 1216),
        focusedInpaintEnabled: true,
        focusedSelectionRect: null,
        focusedContextCrop: const Rect.fromLTWH(512, 0, 832, 1216),
        minimumContextMegaPixels: 88,
      );

      final workflow = container.read(imageWorkflowControllerProvider);
      expect(
        workflow.focusedContextCrop,
        const Rect.fromLTWH(512, 0, 832, 1216),
      );
      expect(workflow.focusedInpaintEnabled, isTrue);
    });

    test('a focus outpaint crop clears with every focused reset', () {
      final controller = container.read(
        imageWorkflowControllerProvider.notifier,
      );
      Rect? cropAfter(void Function() reset) {
        controller.applyInpaintEditorResult(
          sourceImage: _validImageBytes(width: 1216, height: 1216),
          sourceWidth: 1216,
          sourceHeight: 1216,
          sourceIsOutpaint: false,
          maskImage: _validMaskBytes(width: 1216, height: 1216),
          focusedInpaintEnabled: true,
          focusedSelectionRect: null,
          focusedContextCrop: const Rect.fromLTWH(384, 0, 832, 1216),
          minimumContextMegaPixels: 88,
        );
        expect(
          container.read(imageWorkflowControllerProvider).focusedContextCrop,
          isNotNull,
        );
        reset();
        return container
            .read(imageWorkflowControllerProvider)
            .focusedContextCrop;
      }

      expect(
        cropAfter(
          () => controller.setFocusedSelectionRect(
            const Rect.fromLTWH(0, 0, 256, 256),
          ),
        ),
        isNull,
      );
      expect(
        cropAfter(() => controller.setFocusedInpaintEnabled(false)),
        isNull,
      );
      expect(
        cropAfter(
          () => controller.replaceSourceImage(
            _validImageBytes(width: 832, height: 1216),
          ),
        ),
        isNull,
      );
      expect(
        cropAfter(() => controller.enterBaseMode(clearMask: true)),
        isNull,
      );
    });

    test(
      'applyInpaintEditorResult requires dimensions with outpaint source',
      () {
        final controller = container.read(
          imageWorkflowControllerProvider.notifier,
        );

        expect(
          () => controller.applyInpaintEditorResult(
            sourceImage: _validImageBytes(width: 1472, height: 1664),
            sourceWidth: 1472,
            maskImage: _validMaskBytes(width: 1472, height: 1664),
            focusedInpaintEnabled: false,
            focusedSelectionRect: null,
            minimumContextMegaPixels: 88,
          ),
          throwsA(
            isA<ArgumentError>().having(
              (error) => error.message,
              'message',
              'Outpaint source dimensions are required',
            ),
          ),
        );
      },
    );

    test(
      'applyInpaintEditorResult rejects non 64-compatible outpaint source dimensions',
      () {
        final controller = container.read(
          imageWorkflowControllerProvider.notifier,
        );

        expect(
          () => controller.applyInpaintEditorResult(
            sourceImage: _validImageBytes(width: 1473, height: 1664),
            sourceWidth: 1473,
            sourceHeight: 1664,
            maskImage: _validMaskBytes(width: 1472, height: 1664),
            focusedInpaintEnabled: false,
            focusedSelectionRect: null,
            minimumContextMegaPixels: 88,
          ),
          throwsA(
            isA<ArgumentError>().having(
              (error) => error.message,
              'message',
              'Outpaint source dimensions must be 64-compatible',
            ),
          ),
        );
      },
    );

    test(
      'enterInpaintMode should keep the settings model stable across inpaint',
      () {
        final controller = container.read(
          imageWorkflowControllerProvider.notifier,
        );
        final paramsNotifier = container.read(
          generationParamsNotifierProvider.notifier,
        );

        paramsNotifier.updateModel(
          ImageModels.animeDiffusionV45Full,
          persist: false,
        );
        controller.replaceSourceImage(
          _validImageBytes(width: 768, height: 1024),
        );

        controller.enterInpaintMode();
        controller.onMaskChanged(Uint8List.fromList([9, 9, 9]));

        var params = container.read(generationParamsNotifierProvider);
        expect(params.model, equals(ImageModels.animeDiffusionV45Full));

        paramsNotifier.updateModel(
          ImageModels.animeDiffusionV45Curated,
          persist: false,
        );

        controller.enterBaseMode();

        params = container.read(generationParamsNotifierProvider);
        expect(params.model, equals(ImageModels.animeDiffusionV45Curated));
      },
    );

    test(
      'clearSourceImage should restore base request state after an inpaint session',
      () {
        final controller = container.read(
          imageWorkflowControllerProvider.notifier,
        );
        final paramsNotifier = container.read(
          generationParamsNotifierProvider.notifier,
        );

        paramsNotifier.updateModel(
          ImageModels.animeDiffusionV45Full,
          persist: false,
        );
        paramsNotifier.updateSize(1024, 1536, persist: false);
        controller.replaceSourceImage(
          _validImageBytes(width: 768, height: 1024),
        );

        controller.enterInpaintMode();
        controller.onMaskChanged(Uint8List.fromList([9, 9, 9]));
        controller.clearSourceImage();

        final workflow = container.read(imageWorkflowControllerProvider);
        final params = container.read(generationParamsNotifierProvider);

        expect(workflow.mode, ImageWorkflowMode.base);
        expect(workflow.sourceWidth, isNull);
        expect(workflow.sourceHeight, isNull);
        expect(params.sourceImage, isNull);
        expect(params.maskImage, isNull);
        expect(params.action, ImageGenerationAction.generate);
        expect(params.model, ImageModels.animeDiffusionV45Full);
        expect(params.width, 1024);
        expect(params.height, 1536);
      },
    );

    test(
      'onMaskChanged should keep the settings model while toggling inpaint mode',
      () {
        final controller = container.read(
          imageWorkflowControllerProvider.notifier,
        );
        final paramsNotifier = container.read(
          generationParamsNotifierProvider.notifier,
        );

        paramsNotifier.updateModel(
          ImageModels.animeDiffusionV4Full,
          persist: false,
        );
        controller.replaceSourceImage(
          _validImageBytes(width: 768, height: 1024),
        );

        controller.enterInpaintMode();

        var params = container.read(generationParamsNotifierProvider);
        expect(params.action, ImageGenerationAction.img2img);
        expect(params.model, ImageModels.animeDiffusionV4Full);

        controller.onMaskChanged(Uint8List.fromList([9, 9, 9]));

        params = container.read(generationParamsNotifierProvider);
        expect(params.action, ImageGenerationAction.infill);
        expect(params.model, ImageModels.animeDiffusionV4Full);

        controller.onMaskChanged(null);

        params = container.read(generationParamsNotifierProvider);
        expect(params.action, ImageGenerationAction.img2img);
        expect(params.model, ImageModels.animeDiffusionV4Full);
      },
    );

    test(
      'workflow settings should persist enhance settings across rebuilds',
      () async {
        final controller = container.read(
          imageWorkflowControllerProvider.notifier,
        );
        final paramsNotifier = container.read(
          generationParamsNotifierProvider.notifier,
        );

        paramsNotifier.setSourceImage(
          _validImageBytes(width: 768, height: 1024),
        );
        controller.setSourceImageDimensions(768, 1024);
        controller.enterEnhanceMode();
        controller.updateEnhanceLevel(4);
        controller.toggleEnhanceIndividualSettings(true);
        controller.updateEnhanceUpscaleFactor(1.5);
        controller.updateEnhanceIndividualSettings(strength: 0.38, noise: 0.14);
        await Hive.box(StorageKeys.settingsBox).flush();

        container.dispose();
        container = ProviderContainer();

        final workflow = container.read(imageWorkflowControllerProvider);

        expect(workflow.enhance.level, equals(4));
        expect(workflow.enhance.showIndividualSettings, isTrue);
        expect(workflow.enhance.upscaleFactor, equals(1.5));
        expect(workflow.enhance.strength, equals(0.38));
        expect(workflow.enhance.noise, equals(0.14));
      },
    );

    test('enhance level should drive the official strength/noise', () {
      final controller = container.read(
        imageWorkflowControllerProvider.notifier,
      );
      final paramsNotifier = container.read(
        generationParamsNotifierProvider.notifier,
      );

      paramsNotifier.setSourceImage(_validImageBytes(width: 768, height: 1024));
      controller.setSourceImageDimensions(768, 1024);
      controller.enterEnhanceMode();
      controller.updateEnhanceLevel(5);

      final params = container.read(generationParamsNotifierProvider);
      expect(params.strength, 0.7);
      expect(params.noise, 0.1);

      controller.updateEnhanceLevel(1);
      final lowered = container.read(generationParamsNotifierProvider);
      expect(lowered.strength, 0.2);
      expect(lowered.noise, 0.0);
    });

    test('enhance mode should flag and clear the enhance request', () {
      final controller = container.read(
        imageWorkflowControllerProvider.notifier,
      );
      final paramsNotifier = container.read(
        generationParamsNotifierProvider.notifier,
      );

      paramsNotifier.setSourceImage(_validImageBytes(width: 768, height: 1024));
      controller.setSourceImageDimensions(768, 1024);
      controller.enterEnhanceMode();

      expect(
        container.read(generationParamsNotifierProvider).isEnhanceRequest,
        isTrue,
      );

      controller.exitEnhanceMode();

      expect(
        container.read(generationParamsNotifierProvider).isEnhanceRequest,
        isFalse,
      );
    });

    test('enhance scales should follow the source dimensions', () {
      final controller = container.read(
        imageWorkflowControllerProvider.notifier,
      );
      final paramsNotifier = container.read(
        generationParamsNotifierProvider.notifier,
      );

      paramsNotifier.setSourceImage(_validImageBytes(width: 768, height: 1024));
      controller.setSourceImageDimensions(768, 1024);
      controller.enterEnhanceMode();

      expect(controller.availableEnhanceFactors, [2.0, 1.5, 1.0]);

      controller.updateEnhanceUpscaleFactor(2.0);
      final params = container.read(generationParamsNotifierProvider);
      expect(params.width, 1536);
      expect(params.height, 2048);

      // 换成 832×1216 后 2x 不再可用，倍率回落到最大可用档
      controller.setSourceImageDimensions(832, 1216);
      expect(controller.availableEnhanceFactors, [1.5, 1.0]);
      expect(controller.effectiveEnhanceFactor, 1.5);

      controller.setSourceImageDimensions(1344, 768);
      expect(controller.availableEnhanceFactors, [1.5, 1.0]);
      controller.updateEnhanceUpscaleFactor(1.5);
      final landscapeParams = container.read(generationParamsNotifierProvider);
      expect(landscapeParams.width, 2048);
      expect(landscapeParams.height, 1152);
    });

    test('enhance level should migrate the legacy magnitude key', () async {
      await Hive.box(
        StorageKeys.settingsBox,
      ).put(StorageKeys.workflowEnhanceMagnitude, 0.72);

      container.dispose();
      container = ProviderContainer();

      final workflow = container.read(imageWorkflowControllerProvider);

      // 0.72 距离档位 5 的 strength(0.7) 最近
      expect(workflow.enhance.level, 5);
    });

    test('max enhance should keep the source size and flag the request', () {
      final controller = container.read(
        imageWorkflowControllerProvider.notifier,
      );
      final paramsNotifier = container.read(
        generationParamsNotifierProvider.notifier,
      );

      paramsNotifier.updateModel(
        ImageModels.animeDiffusionV5Curated,
        persist: false,
      );
      paramsNotifier.setSourceImage(_validImageBytes(width: 768, height: 1024));
      controller.setSourceImageDimensions(768, 1024);
      controller.enterEnhanceMode();
      controller.selectEnhanceMaxScale();

      final params = container.read(generationParamsNotifierProvider);
      expect(controller.isMaxEnhanceAvailable, isTrue);
      expect(
        container.read(imageWorkflowControllerProvider).enhance.maxScale,
        isTrue,
      );
      expect(params.width, 768);
      expect(params.height, 1024);
      expect(params.upscaledEnhance, isTrue);

      controller.exitEnhanceMode();
      expect(
        container.read(generationParamsNotifierProvider).upscaledEnhance,
        isFalse,
      );
    });

    test('max enhance should re-normalize when the model changes', () {
      final controller = container.read(
        imageWorkflowControllerProvider.notifier,
      );
      final paramsNotifier = container.read(
        generationParamsNotifierProvider.notifier,
      );

      paramsNotifier.updateModel(
        ImageModels.animeDiffusionV5Curated,
        persist: false,
        followDefaults: false,
      );
      paramsNotifier.setSourceImage(_validImageBytes(width: 768, height: 1024));
      controller.setSourceImageDimensions(768, 1024);
      controller.enterEnhanceMode();
      controller.updateEnhanceUpscaleFactor(1.5);
      controller.selectEnhanceMaxScale();

      paramsNotifier.updateModel(
        ImageModels.animeDiffusionV45Full,
        persist: false,
        followDefaults: false,
      );

      var params = container.read(generationParamsNotifierProvider);
      expect(controller.isMaxEnhanceAvailable, isFalse);
      expect(params.width, 1152);
      expect(params.height, 1536);
      expect(params.upscaledEnhance, isFalse);

      paramsNotifier.updateModel(
        ImageModels.animeDiffusionV5Curated,
        persist: false,
        followDefaults: false,
      );

      params = container.read(generationParamsNotifierProvider);
      expect(controller.isMaxEnhanceAvailable, isTrue);
      expect(params.width, 768);
      expect(params.height, 1024);
      expect(params.upscaledEnhance, isTrue);
    });

    test('max enhance should be refused on models without the tier', () {
      final controller = container.read(
        imageWorkflowControllerProvider.notifier,
      );
      final paramsNotifier = container.read(
        generationParamsNotifierProvider.notifier,
      );

      paramsNotifier.updateModel(
        ImageModels.animeDiffusionV45Full,
        persist: false,
      );
      paramsNotifier.setSourceImage(_validImageBytes(width: 768, height: 1024));
      controller.setSourceImageDimensions(768, 1024);
      controller.enterEnhanceMode();
      controller.selectEnhanceMaxScale();

      expect(controller.isMaxEnhanceAvailable, isFalse);
      expect(
        container.read(imageWorkflowControllerProvider).enhance.maxScale,
        isFalse,
      );
      expect(
        container.read(generationParamsNotifierProvider).upscaledEnhance,
        isFalse,
      );
    });

    test('focused inpaint should not carry over to the next source image', () {
      final controller = container.read(
        imageWorkflowControllerProvider.notifier,
      );

      controller.replaceSourceImage(_validImageBytes(width: 768, height: 1024));
      controller.applyInpaintEditorResult(
        maskImage: Uint8List.fromList([9, 9, 9]),
        focusedInpaintEnabled: true,
        focusedSelectionRect: const Rect.fromLTWH(120, 160, 240, 320),
        minimumContextMegaPixels: 96,
      );

      var workflow = container.read(imageWorkflowControllerProvider);
      expect(workflow.focusedInpaintEnabled, isTrue);
      expect(workflow.focusedSelectionRect, isNotNull);

      controller.replaceSourceImage(_validImageBytes(width: 1024, height: 768));

      workflow = container.read(imageWorkflowControllerProvider);
      expect(workflow.focusedInpaintEnabled, isFalse);
      expect(workflow.focusedSelectionRect, isNull);
    });

    test('focused inpaint should reset when leaving inpaint for base mode', () {
      final controller = container.read(
        imageWorkflowControllerProvider.notifier,
      );

      controller.replaceSourceImage(_validImageBytes(width: 768, height: 1024));
      controller.applyInpaintEditorResult(
        maskImage: Uint8List.fromList([9, 9, 9]),
        focusedInpaintEnabled: true,
        focusedSelectionRect: const Rect.fromLTWH(120, 160, 240, 320),
        minimumContextMegaPixels: 96,
      );
      controller.enterBaseMode(clearMask: true);

      final workflow = container.read(imageWorkflowControllerProvider);
      expect(workflow.focusedInpaintEnabled, isFalse);
      expect(workflow.focusedSelectionRect, isNull);
    });

    test('applyInpaintEditorResult preserves a legal editor output size', () {
      final controller = container.read(
        imageWorkflowControllerProvider.notifier,
      );
      final source = _validImageBytes(width: 1344, height: 640);
      final mask = _validMaskBytes(width: 1344, height: 640);

      controller.applyInpaintEditorResult(
        sourceImage: source,
        sourceWidth: 1344,
        sourceHeight: 640,
        sourceIsOutpaint: false,
        maskImage: mask,
        focusedInpaintEnabled: true,
        focusedSelectionRect: const Rect.fromLTWH(128, 64, 640, 320),
        minimumContextMegaPixels: 88,
      );

      final workflow = container.read(imageWorkflowControllerProvider);
      final params = container.read(generationParamsNotifierProvider);
      expect((workflow.sourceWidth, workflow.sourceHeight), (1344, 640));
      expect(
        (workflow.sourceImageWidth, workflow.sourceImageHeight),
        (1344, 640),
      );
      expect((params.width, params.height), (1344, 640));
      expect(params.sourceImage, same(source));
      expect(params.maskImage, same(mask));
      expect(workflow.focusedInpaintEnabled, isTrue);
    });
  });
}

Uint8List _validImageBytes({required int width, required int height}) {
  return Uint8List.fromList(
    img.encodePng(img.Image(width: width, height: height)),
  );
}

Uint8List _validMaskBytes({required int width, required int height}) {
  return Uint8List.fromList(
    img.encodePng(img.Image(width: width, height: height)),
  );
}

class _CanvasWorkflowComputer extends LocalGenerationController {
  _CanvasWorkflowComputer(super.ref);

  final _api = LocalImageApi('http://127.0.0.1:9', 'fixture');
  final sent = <PreparedComputerGeneration>[];
  @override
  final models = [
    _model('fixture-text', 'txt2img'),
    _model('fixture-image', 'img2img'),
  ];
  @override
  bool get connected => true;
  @override
  String get target => 'fixture';
  @override
  String get pairingTarget => target;
  @override
  Map<String, String> get canvasChoices => const {'fixture': 'Fixture'};

  @override
  Future<void> persistCanvasSelection(String selection) async {}

  @override
  ComputerWorkflowTarget captureWorkflow(LocalImageModel model) =>
      ComputerWorkflowTarget.forTesting(target, _api, model);

  @override
  void checkWorkflow(ComputerWorkflowTarget workflow) {
    if (workflow.pairing != target || !models.contains(workflow.model)) {
      throw const FormatException('目标已切换');
    }
  }

  @override
  Future<void> confirmPublishedWorkflow(
    ComputerWorkflowTarget workflow, {
    bool agent = false,
    LocalConditions conditions = const LocalConditions(),
  }) async {
    checkWorkflow(workflow);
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
    checkWorkflow(prepared.workflow);
    if (stillCurrent?.call() == false) {
      return const GenerationCancelledBeforeStart();
    }
    sent.add(prepared);
    const outcome = GenerationRunFailed('timeout', recoverable: true);
    return task?.finish(outcome) ?? outcome;
  }

  @override
  void dispose() {
    _api.close();
    super.dispose();
  }

  static LocalImageModel _model(String id, String operation) =>
      LocalImageModel.fromJson({
        'id': id,
        'model_id': 'fixture',
        'operation': operation,
        'name': 'Fixture',
        'description': '',
        'canvas': {
          'model': 'fixture',
          'name': 'Fixture',
          'operation': operation,
          'bindings': {
            'prompt': 'prompt',
            if (operation == 'img2img') 'image': 'image',
          },
        },
        'composition': {
          'revision': 'v1',
          'model_id': 'fixture',
          'operation': operation,
          'family': 'sdxl',
          'references': {'max_count': 0, 'roles': []},
          'loras': {'max_count': 0, 'items': []},
        },
        'inputs': [
          {
            'id': 'prompt',
            'name': 'Prompt',
            'type': 'text',
            'required': true,
            'agent': true,
          },
          if (operation == 'img2img')
            {
              'id': 'image',
              'name': 'Image',
              'type': 'image',
              'required': true,
              'agent': true,
            },
        ],
        'outputs': [
          {'id': 'result', 'name': 'Result', 'type': 'image', 'default': true},
        ],
      });
}

class _WorkflowLoopback extends HttpOverrides {}

class _QueueRandomMode extends RandomPromptMode {
  @override
  bool build() => true;
}

class _QueueRandomPrompt extends CanvasPromptNotifier {
  int draws = 0;

  @override
  Future<StudioDraft?> prepareRandomDraw({
    int field = 0,
    int? group,
    int? seed,
    String? model,
    String? defaultLibrary,
    bool Function()? current,
  }) async => current?.call() == false
      ? null
      : StudioDraft(['random draw ${++draws}', '']);
}

class _NormalLoraComputer extends _CanvasWorkflowComputer {
  _NormalLoraComputer(super.ref);

  String peer = 'normal-lora-fixture';
  @override
  String get target => peer;

  @override
  List<LocalImageModel> get models => _normalModels;

  final _normalModels = [
    for (final id in ['fixture', 'other'])
      LocalImageModel.fromJson(
        _CanvasWorkflowComputer._model('$id-text', 'txt2img').toJson()
          ..['model_id'] = id
          ..['canvas'] = {
            'model': id,
            'name': id,
            'operation': 'txt2img',
            'bindings': {'prompt': 'prompt'},
          }
          ..['composition'] = {
            'revision': 'v1',
            'model_id': id,
            'operation': 'txt2img',
            'family': 'sdxl',
            'references': {'max_count': 0, 'roles': []},
            'loras': {
              'max_count': 2,
              'items': [
                for (final (id, clip) in [('wash', true), ('outline', false)])
                  {
                    'id': id,
                    'name': id,
                    'min': 0.1,
                    'max': 1.0,
                    'default': .5,
                    'clip': clip,
                    'agent': true,
                  },
              ],
            },
          },
      ),
  ];

  @override
  Map<String, String> get canvasChoices => const {
    'fixture': 'Fixture',
    'other': 'Other',
  };
}
