import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:image/image.dart' as img;
import 'package:nai_launcher/features/artwork/agent_chat/services/inpaint_suggestions_tool.dart';
import 'package:nai_launcher/features/creation/agent_chat/services/creation_command.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/creation_images.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/agent_chat_inline_image_policy.dart';

import 'package:flutter/material.dart'
    show Center, MaterialApp, Scaffold, Scrollable, ValueKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:nai_launcher/features/agent/agent/harness/session/session_jsonl.dart';
import 'package:nai_launcher/features/agent/agent/agent_types.dart'
    show ThinkingLevel;
import 'package:nai_launcher/features/agent/agent/harness/harness_types.dart';
import 'package:nai_launcher/features/agent/agent/harness/llm_helpers.dart';
import 'package:nai_launcher/features/agent/agent/harness/session/session_types.dart';
import 'package:nai_launcher/features/agent/agent/llm_types.dart';
import 'package:nai_launcher/features/agent/agent/permissions/permissions.dart';
import 'package:nai_launcher/features/agent/memory/agent_memory.dart';
import 'package:nai_launcher/features/agent/memory/agent_memory_store.dart';
import 'package:nai_launcher/features/generation/providers/generation/generation_models.dart';
import 'package:nai_launcher/features/generation/providers/generation/generation_outcome.dart';
import 'package:nai_launcher/features/generation/providers/generation/local_generation_controller.dart';
import 'package:nai_launcher/features/library/services/generation_history_storage_service.dart';
import 'package:nai_launcher/features/library/storage/generation_history_box_storage.dart';
import 'package:nai_launcher/infrastructure/storage/local_storage_service.dart';
import 'package:nai_launcher/mobile/core/services/android_foreground_task_service.dart';
import 'package:nai_launcher/infrastructure/storage/secure_storage_service.dart';
import 'package:nai_launcher/features/agent/data/models/agent/agent_settings.dart';
import 'package:nai_launcher/features/prompt/data/models/prompt_assistant/assistant_execution_settings.dart';
import 'package:nai_launcher/features/agent/data/models/user_question.dart';
import 'package:nai_launcher/core/constants/storage_keys.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';
import '../../../fixtures/user_questions.dart';
import 'package:nai_launcher/features/agent/agent_chat/models/agent_chat_compaction_outcome.dart';
import 'package:nai_launcher/features/agent/agent_chat/providers/agent_chat_notifier.dart';
import 'package:nai_launcher/features/agent/agent_chat/widgets/agent_chat_model_picker.dart';
import 'package:nai_launcher/features/agent/agent_settings/providers/agent_settings_provider.dart';
import 'package:nai_launcher/features/agent/prompt_assistant/models/agent_protocol.dart';
import 'package:nai_launcher/features/prompt/data/models/prompt_assistant/prompt_assistant_models.dart';
import 'package:nai_launcher/features/prompt/prompt_assistant/providers/prompt_assistant_config_provider.dart';
import 'package:nai_launcher/features/agent/prompt_assistant/services/provider_adapters/agent_wire_helpers.dart';
import 'package:nai_launcher/features/prompt/prompt_assistant/services/provider_adapters/reasoning_rejection.dart';
import '../../../helpers/agent_provider_wait.dart';
import '../../../helpers/image_generation_test_environment.dart';
import '../../../helpers/provider_wait.dart';

const _testSkill = HarnessSkill(
  name: 'test-skill',
  description: 'A skill used by the slash command tests',
  content: 'SKILL BODY',
  filePath: '/skills/test-skill/SKILL.md',
);

const _fastRetry = RetryPolicy(enabled: true, maxRetries: 3, baseDelayMs: 1);

const _droppedStream = AgentWireError(
  'LLM request failed: network error: provider=DeepSeek: HttpException: '
  'Connection closed while receiving data',
);

const _rejectedReasoning = AgentWireError(
  'HTTP 400: Unsupported reasoning_effort. Please retry your request.',
  rejectedReasoningField: 'reasoning_effort',
);

const _mixedCaseSkill = HarnessSkill(
  name: 'Mixed-Case',
  description: 'A skill whose directory name carries capitals',
  content: 'MIXED BODY',
  filePath: '/skills/Mixed-Case/SKILL.md',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('session controls lock while running or transitioning', () {
    expect(canManageAgentChatSessions(const AgentChatState()), isTrue);
    expect(
      canManageAgentChatSessions(
        const AgentChatState(status: AgentChatRunStatus.running),
      ),
      isFalse,
    );
    expect(
      canManageAgentChatSessions(
        const AgentChatState(sessionTransitioning: true),
      ),
      isFalse,
    );
  });

  test('session usage includes responses and compaction calls', () {
    final usage = calculateAgentChatSessionUsage([
      MessageEntry(
        id: 'message',
        message: _assistant(const Usage(input: 10, output: 4, totalTokens: 14)),
      ),
      CompactionEntry(
        id: 'compaction',
        summary: 'summary',
        retainedTail: const [],
        tokensBefore: 100,
        usage: const Usage(input: 8, output: 2, totalTokens: 10),
      ),
      BranchSummaryEntry(
        id: 'branch-summary',
        fromId: 'message',
        summary: 'summary',
        usage: const Usage(input: 3, output: 1, totalTokens: 4),
      ),
    ]);

    expect(usage.input, 21);
    expect(usage.output, 7);
    expect(usage.totalTokens, 28);
  });

  test('draft APIs remain safe during async initialization', () async {
    final root = await Directory.systemTemp.createTemp(
      'agent_chat_initializing_draft_',
    );
    addTearDown(() => root.delete(recursive: true));
    final provider = NotifierProvider<AgentChatNotifier, AgentChatState>(() {
      return AgentChatNotifier(
        supportDir: root,
        workspaceDir: root,
        presetSkills: const [],
      );
    });
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(_MemoryLocalStorage()),
        agentSettingsProvider.overrideWith(
          () => AgentSettingsNotifier(
            supportDirectory: root,
            workspaceDirectory: root,
            environment: const {},
          ),
        ),
        secureStorageServiceProvider.overrideWithValue(_MemorySecureStorage()),
      ],
    );
    addTearDown(container.dispose);

    final notifier = container.read(provider.notifier);
    expect(() => notifier.setComposerText('draft'), returnsNormally);
    expect(container.read(provider).composerText, 'draft');
    await expectLater(notifier.removePendingResource(0), completes);
    await expectLater(notifier.clearPendingResources(), completes);
    await expectLater(notifier.refreshPendingResourceAvailability(), completes);
    expect(await notifier.validatePendingResourcesForSend(), isTrue);
    await expectLater(notifier.clearComposerText(), completes);
    expect(container.read(provider).composerText, isEmpty);

    await waitForChatAndSettings(container, provider);
  });

  test('loads workspace skills and ignores the legacy app directory', () async {
    final root = await Directory.systemTemp.createTemp(
      'agent_chat_skill_sources_',
    );
    addTearDown(() => root.delete(recursive: true));
    final supportDir = Directory(
      '${root.path}${Platform.pathSeparator}support',
    );
    final workspaceDir = Directory(
      '${root.path}${Platform.pathSeparator}workspace',
    );
    final workspaceSkillDir = Directory(
      '${workspaceDir.path}${Platform.pathSeparator}.pi'
      '${Platform.pathSeparator}skills${Platform.pathSeparator}workspace-only',
    );
    final legacyAppSkillDir = Directory(
      '${supportDir.path}${Platform.pathSeparator}agent'
      '${Platform.pathSeparator}skills${Platform.pathSeparator}app-only',
    );
    final piUserSkillDir = Directory(
      '${supportDir.path}${Platform.pathSeparator}pi-user'
      '${Platform.pathSeparator}skills${Platform.pathSeparator}user-only',
    );
    await workspaceSkillDir.create(recursive: true);
    await legacyAppSkillDir.create(recursive: true);
    await piUserSkillDir.create(recursive: true);
    await File(
      '${workspaceSkillDir.path}${Platform.pathSeparator}SKILL.md',
    ).writeAsString('''---
name: workspace-only
description: Loaded from the image workspace.
---
Workspace instructions.
''');
    await File(
      '${legacyAppSkillDir.path}${Platform.pathSeparator}SKILL.md',
    ).writeAsString('''---
name: app-only
description: Must not load from the legacy app directory.
---
Legacy instructions.
''');
    await File(
      '${piUserSkillDir.path}${Platform.pathSeparator}SKILL.md',
    ).writeAsString('''---
name: user-only
description: Available globally but disabled by default.
---
User instructions.
''');

    final storage = _MemoryLocalStorage();
    final provider = NotifierProvider<AgentChatNotifier, AgentChatState>(() {
      return AgentChatNotifier(
        supportDir: supportDir,
        workspaceDir: workspaceDir,
        skillEnvironment: const {},
      );
    });
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(storage),
        agentSettingsProvider.overrideWith(
          () => AgentSettingsNotifier(
            supportDirectory: supportDir,
            workspaceDirectory: workspaceDir,
            environment: const {},
          ),
        ),
        secureStorageServiceProvider.overrideWithValue(_MemorySecureStorage()),
      ],
    );
    addTearDown(container.dispose);
    container.read(provider);
    await waitForChatAndSettings(container, provider);

    final names = container.read(provider).skills.map((skill) => skill.name);
    expect(names, contains('workspace-only'));
    expect(names, isNot(contains('user-only')));
    expect(names, isNot(contains('app-only')));

    await container
        .read(agentSettingsProvider.notifier)
        .setSkillEnabled('user-only', true);
    final preview = await container
        .read(provider.notifier)
        .buildSystemPromptPreview();
    expect(
      container.read(provider).skills.map((skill) => skill.name),
      contains('user-only'),
    );
    expect(preview, contains('<name>workspace-only</name>'));
    expect(preview, contains('<name>user-only</name>'));
    expect(preview, isNot(contains('<name>app-only</name>')));
  });

  test(
    'replaces injected Skills when the current image project changes',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'agent_chat_project_switch_',
      );
      addTearDown(() => root.delete(recursive: true));
      final supportDir = Directory('${root.path}/support');
      final projectA = Directory('${root.path}/project-a');
      final projectB = Directory('${root.path}/project-b');
      await _writeProjectSkill(projectA, 'project-a-skill');
      await _writeProjectSkill(projectB, 'project-b-skill');
      var currentProject = projectA;
      final storage = _MemoryLocalStorage();
      final provider = NotifierProvider<AgentChatNotifier, AgentChatState>(() {
        return AgentChatNotifier(
          supportDir: supportDir,
          skillEnvironment: const {},
          imageProjectDirectoryResolver: () => Future.value(currentProject),
        );
      });
      final container = ProviderContainer(
        overrides: [
          localStorageServiceProvider.overrideWithValue(storage),
          agentSettingsProvider.overrideWith(
            () => AgentSettingsNotifier(
              supportDirectory: supportDir,
              environment: const {},
              workspaceDirectoryResolver: () => Future.value(currentProject),
            ),
          ),
          secureStorageServiceProvider.overrideWithValue(
            _MemorySecureStorage(),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.read(provider);
      await waitForChatAndSettings(container, provider);
      await _waitForSkill(container, provider, 'project-a-skill');

      currentProject = projectB;
      await container
          .read(agentSettingsProvider.notifier)
          .handleImageProjectChanged();
      await _waitForSkill(container, provider, 'project-b-skill');

      final names = container.read(provider).skills.map((skill) => skill.name);
      expect(names, contains('project-b-skill'));
      expect(names, isNot(contains('project-a-skill')));
    },
  );

  group('AgentChatNotifier sessions', () {
    late Directory tempDir;
    late _MemoryLocalStorage storage;
    late ProviderContainer container;
    final provider = agentChatNotifierProvider;
    late JsonlSessionRepo sessionRepo;
    late List<AgentChatRequest> requests;
    late AgentWireCompletion wireCompletion;
    late List<String> foregroundCalls;
    const foregroundChannel = MethodChannel('test/agent-foreground');

    // 此处可选择真实作品存储与无网络目录夹具，仅影响作用域测试。
    ProviderContainer makeContainer({
      GenerationHistoryStorageService? history,
      bool usePlatformSupportDirectory = false,
      List<HarnessSkill> skills = const [_testSkill, _mixedCaseSkill],
    }) {
      return ProviderContainer(
        overrides: [
          if (history != null) ...[
            generationHistoryStorageServiceProvider.overrideWithValue(history),
            localGenerationProvider.overrideWith(_MemoryTestComputer.new),
          ],
          provider.overrideWith(
            () => AgentChatNotifier(
              supportDir: usePlatformSupportDirectory ? null : tempDir,
              workspaceDir: tempDir,
              presetSkills: skills,
              sessionRepo: sessionRepo,
              completeRequest: (request) => wireCompletion(request),
              retryPolicy: _fastRetry,
            ),
          ),
          androidForegroundTaskServiceProvider.overrideWithValue(
            AndroidForegroundTaskService(
              supported: true,
              channel: foregroundChannel,
              requestNotificationPermission: () async {},
            ),
          ),
          localStorageServiceProvider.overrideWithValue(storage),
          agentSettingsProvider.overrideWith(
            () => AgentSettingsNotifier(
              supportDirectory: tempDir,
              workspaceDirectory: tempDir,
              environment: const {},
            ),
          ),
          secureStorageServiceProvider.overrideWithValue(
            _MemorySecureStorage(),
          ),
        ],
      );
    }

    test(
      'memory waits for persistent support while ordinary chat remains usable',
      () async {
        final previous = PathProviderPlatform.instance;
        final paths = _RecoverableSupportPath();
        PathProviderPlatform.instance = paths;
        addTearDown(() => PathProviderPlatform.instance = previous);
        final fallback = Directory('${tempDir.path}/fallback')..createSync();
        final persistent = Directory('${tempDir.path}/persistent');
        final fallbackMemory = Directory(
          AgentMemoryStore.directoryPath(fallback),
        );
        await IOOverrides.runZoned(() async {
          container.dispose();
          container = makeContainer(usePlatformSupportDirectory: true);
          final chat = container.read(provider.notifier);
          await waitForChatAndSettings(container, provider);
          await _selectChatModel(container);

          Future<Map<String, dynamic>> call(
            String name,
            Map<String, dynamic> args,
          ) async {
            requests.clear();
            wireCompletion = (request) =>
                _scriptMemory(requests, request, name, args);
            await chat.send('Remember my preference for soft window light.');
            expect(container.read(provider).error, isEmpty);
            return _lastMemoryResult(requests.last);
          }

          const draft = {
            'category': 'preference',
            'scope': 'user',
            'source': 'explicit',
            'topic': 'lighting',
            'content': 'Soft window light.',
          };
          final unavailable = await call('save_memory', draft);
          expect(
            (unavailable['ok'], fallbackMemory.existsSync()),
            (false, false),
            reason:
                'The model must not receive a successful save backed by the chat fallback.',
          );
          expect(
            requests.first.tools.map((tool) => tool.name),
            isNot(contains('save_memory')),
          );
          expect(fallbackMemory.existsSync(), isFalse);
          expect(
            container
                .read(provider)
                .messages
                .whereType<AssistantMessage>()
                .last
                .text,
            'Done',
          );

          paths.path = persistent.path;
          final saved = await call('save_memory', draft);
          expect(saved['status'], 'saved');
          final management = await container.read(
            agentMemoryStoreProvider.future,
          );
          final entry = management.list('lighting').single;
          expect(entry.version.id, saved['id']);
          management.update(
            entry.version,
            topic: entry.topic,
            content: 'Diffuse daylight.',
            source: MemorySource.userEdited,
          );
          await chat.newSession();
          expect(
            jsonEncode(await call('read_memory', {'id': saved['id']})),
            contains('Diffuse daylight.'),
          );
          expect(fallbackMemory.existsSync(), isFalse);
          await container
              .read(agentSettingsProvider.notifier)
              .setPermissionMode(AgentPermissionMode.fullAccess);
          expect(
            jsonEncode(
              await call('read', {
                'path': '${management.directory.path}/memory.sqlite',
              }),
            ),
            contains('private to the application'),
          );
        }, getSystemTempDirectory: () => fallback);
      },
    );

    test(
      'memory is available on a new chat through the model tool boundary',
      () async {
        await _selectChatModel(container);
        final chat = container.read(provider.notifier);
        wireCompletion = (request) async* {
          requests.add(request);
          if (requests.length == 1) {
            yield const AgentWireToolCallDone(
              id: 'remember-light',
              name: 'save_memory',
              arguments: {
                'category': 'preference',
                'scope': 'user',
                'source': 'explicit',
                'topic': 'lighting',
                'content': 'Prefer soft window lighting.',
              },
            );
          } else if (requests.length == 3) {
            yield const AgentWireToolCallDone(
              id: 'find-light',
              name: 'search_memory',
              arguments: {'query': 'lighting'},
            );
          } else if (requests.length == 4) {
            final results = _lastMemoryResult(request);
            final match = (results['memories'] as List).single as Map;
            yield AgentWireToolCallDone(
              id: 'read-light',
              name: 'read_memory',
              arguments: {'id': match['id']},
            );
          } else {
            yield const AgentWireTextDelta('Done');
            yield const AgentWireFinish(stopReason: StopReason.stop);
            return;
          }
          yield const AgentWireFinish(stopReason: StopReason.toolUse);
        };

        await chat.send('Remember that I prefer soft window lighting.');
        expect(
          requests.first.tools.map((tool) => tool.name),
          contains('save_memory'),
        );
        expect(
          requests[1].messages.whereType<ToolResultMessage>().last.text,
          contains('saved'),
        );
        expect(
          requests[1].messages
              .whereType<AssistantMessage>()
              .last
              .toolCalls
              .single
              .arguments,
          isEmpty,
        );
        container.dispose();
        container = makeContainer();
        final restarted = container.read(provider.notifier);
        await waitForChatAndSettings(container, provider);
        await restarted.newSession();
        await restarted.send(
          'For this image use hard flash. What is my usual lighting?',
        );
        expect(requests[2].messages.whereType<ToolResultMessage>(), isEmpty);
        expect(
          requests.last.messages.whereType<ToolResultMessage>().last.text,
          contains('Prefer soft window lighting.'),
        );
        expect(
          requests.last.messages.whereType<UserMessage>().last.text,
          contains('use hard flash'),
        );
        expect(
          requests[2].tools
              .singleWhere((tool) => tool.name == 'search_memory')
              .description,
          contains('Current user requests'),
        );
        expect(requests.last.systemPrompt, requests.first.systemPrompt);
        expect(
          requests.last.systemPrompt,
          isNot(contains('soft window lighting')),
        );
      },
    );

    test(
      'learned memory and durable delete honor the existing permission gate',
      () async {
        await _selectChatModel(container);
        final chat = container.read(provider.notifier);
        final settings = container.read(agentSettingsProvider.notifier);
        final store = container.read(agentMemoryStoreAtProvider(tempDir.path));
        const learned = {
          'category': 'feedback',
          'scope': 'user',
          'source': 'learned',
          'topic': 'silhouette',
          'content': 'Repeated feedback favors readable silhouettes.',
        };
        Future<Map<String, dynamic>> call(
          String name,
          Map<String, dynamic> args,
        ) async {
          requests.clear();
          wireCompletion = (request) =>
              _scriptMemory(requests, request, name, args);
          await chat.send(
            'Readable silhouettes worked again. Keep following our current brief.',
          );
          return _lastMemoryResult(requests.last);
        }

        await settings.setPermissionDomainOverride(
          AgentPermissionDomain.memory,
          AgentAccessMode.readOnly,
        );
        final denied = await call('save_memory', learned);
        expect(denied['ok'], isNot(true));
        expect(
          requests.first.tools.map((tool) => tool.name),
          isNot(contains('save_memory')),
        );
        expect(store.list(''), isEmpty);

        await settings.setPermissionDomainOverride(
          AgentPermissionDomain.memory,
          null,
        );
        final private = await call('save_memory', {
          ...learned,
          'source': 'explicit',
          'content': 'API key: test-credential-should-never-be-saved',
        });
        expect(private['code'], 'private_memory_text');
        expect(store.list(''), isEmpty);
        final saved = await call('save_memory', learned);
        expect(saved['status'], 'saved');
        expect(store.list('').single.source, MemorySource.learned);
        expect((await call('save_memory', learned))['status'], 'already_saved');
        final version = {'id': saved['id'], 'revision': saved['revision']};
        var approvals = 0;
        var approve = false;
        final subscription = container.listen(provider, (_, next) {
          if (next.approvalRequest case final pending?) {
            approvals++;
            scheduleMicrotask(
              () => chat.resolveToolApproval(
                pending.approvalId ?? pending.toolCallId,
                approve,
              ),
            );
          }
        });
        addTearDown(subscription.close);
        await call('delete_memory', version);
        expect(store.list(''), hasLength(1));
        approve = true;
        expect((await call('delete_memory', version))['status'], 'deleted');
        expect(approvals, 2);
        expect((await call('save_memory', learned))['code'], 'memory_removed');
        expect(store.list(''), isEmpty);

        await settings.setPermissionMode(AgentPermissionMode.fullAccess);
        final directRead = await call('read', {
          'path': '${store.directory.path}/memory.sqlite',
        });
        expect(jsonEncode(directRead), contains('private to the application'));

        await settings.setPermissionDomainOverride(
          AgentPermissionDomain.memory,
          AgentAccessMode.askBeforeWrite,
        );
        subscription.close();
        final pending = Completer<AgentToolApprovalRequest>();
        final waiting = container.listen(provider, (_, next) {
          if (next.approvalRequest case final approval?
              when !pending.isCompleted) {
            pending.complete(approval);
          }
        });
        addTearDown(waiting.close);
        final delayed = call('save_memory', {...learned, 'topic': 'contrast'});
        final approval = await pending.future.timeout(
          const Duration(seconds: 5),
        );
        await settings.setPermissionDomainOverride(
          AgentPermissionDomain.memory,
          AgentAccessMode.blocked,
        );
        chat.resolveToolApproval(
          approval.approvalId ?? approval.toolCallId,
          true,
        );
        expect((await delayed)['ok'], isNot(true));
        expect(store.list(''), isEmpty);
      },
    );

    test(
      'memory follows artwork versions and isolates other projects and models',
      () async {
        final history = GenerationHistoryStorageService(
          boxStorage: _MemoryHistoryBox(),
        );
        GeneratedImage image(String id) => GeneratedImage(
          id: id,
          bytes: Uint8List.fromList([0]),
          width: 1,
          height: 1,
        );
        await history.creations.accept(image('first'), 'project-first');
        await history.creations.append('first', 'project-first', 0, [
          image('version-2'),
        ]);
        await history.creations.accept(image('second'), 'project-second');
        container.dispose();
        container = makeContainer(history: history);
        await waitForChatAndSettings(container, provider);
        await _selectChatModel(container);
        final chat = container.read(provider.notifier);
        Future<Map<String, dynamic>> call(
          String name,
          Map<String, dynamic> args,
        ) async {
          requests.clear();
          wireCompletion = (request) =>
              _scriptMemory(requests, request, name, args);
          await chat.send('Work on the current creation.');
          return _lastMemoryResult(requests.last);
        }

        await chat.activateTarget(artworkTarget('first'));
        final project = await call('save_memory', const {
          'category': 'projectSetting',
          'scope': 'project',
          'source': 'explicit',
          'topic': 'coat',
          'content': 'The central character wears an indigo coat.',
        });
        expect(project['status'], 'saved');
        final projectId = {'id': project['id']};
        await chat.activateTarget(artworkTarget('version-2'));
        expect(
          jsonEncode(await call('read_memory', projectId)),
          contains('indigo coat'),
        );
        await chat.activateTarget(artworkTarget('second'));
        expect(
          (await call('read_memory', projectId))['code'],
          'memory_unavailable',
        );
        expect(
          (await call('search_memory', {'scope': 'project'}))['memories'],
          isEmpty,
        );
        expect(
          (await call('update_memory', {
            ...projectId,
            'revision': project['revision'],
            'source': 'explicit',
            'topic': 'coat',
            'content': 'Another project cannot edit this coat.',
          }))['code'],
          'memory_unavailable',
        );

        final computer = container.read(localGenerationProvider);
        await chat.activateTarget(null);
        await computer.canvas.selectCanvas('dasiwa-moss-twilightkiss');
        final model = await call('save_memory', const {
          'category': 'modelExperience',
          'scope': 'model',
          'source': 'learned',
          'topic': 'lighting',
          'content':
              'For this model, describe directional lighting concretely.',
        });
        expect(model['status'], 'saved');
        expect(
          (await call('search_memory', {'scope': 'model'}))['memories'],
          hasLength(1),
        );
        await computer.canvas.selectCanvas('illustrious');
        expect(
          (await call('read_memory', {'id': model['id']}))['code'],
          'memory_unavailable',
        );
        expect(
          (await call('search_memory', {'scope': 'model'}))['memories'],
          isEmpty,
        );
        expect(
          (await call('save_memory', const {
            'category': 'projectSetting',
            'scope': 'project',
            'source': 'explicit',
            'topic': 'other',
            'content': 'The shared canvas cannot claim a project.',
          }))['code'],
          'memory_scope_unavailable',
        );
      },
    );

    setUp(() async {
      final tempRoot = Directory(
        ['tool', '.tmp'].join(Platform.pathSeparator),
      ).absolute..createSync(recursive: true);
      tempDir = await tempRoot.createTemp('agent_chat_notifier_test_');
      storage = _MemoryLocalStorage();
      sessionRepo = JsonlSessionRepo(tempDir);
      requests = [];
      foregroundCalls = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(foregroundChannel, (call) async {
            foregroundCalls.add(call.method);
            return null;
          });
      wireCompletion = (request) {
        requests.add(request);
        return Stream<AgentWireEvent>.fromIterable(const [
          AgentWireTextDelta('done'),
          AgentWireFinish(stopReason: StopReason.stop),
        ]);
      };
      container = makeContainer();
      container.read(provider);
      await waitForChatAndSettings(container, provider);
    });

    tearDown(() async {
      container.dispose();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(foregroundChannel, null);
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    for (final resolution in ['submit', 'abort', 'dispose']) {
      test(
        'registered question tool settles correctly on $resolution',
        () async {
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
          var calls = 0;
          wireCompletion = (request) async* {
            requests.add(request);
            calls++;
            if (calls == 1) {
              yield AgentWireToolCallDone(
                id: 'ask-directions',
                name: 'ask_user_question',
                arguments: {
                  'questions': [questionJson('appearance')],
                },
              );
              yield const AgentWireFinish(stopReason: StopReason.toolUse);
            } else {
              yield const AgentWireTextDelta('采用经典造型');
              yield const AgentWireFinish(stopReason: StopReason.stop);
            }
          };
          final questionReady = Completer<void>();
          final subscription = container.listen(provider, (_, next) {
            if (next.questionRequest != null && !questionReady.isCompleted) {
              questionReady.complete();
            }
          });
          addTearDown(subscription.close);
          final notifier = container.read(provider.notifier);
          final run = notifier.send('帮我选择角色造型');
          await questionReady.future.timeout(const Duration(seconds: 5));
          expect(calls, 1);
          expect(container.read(provider).approvalRequest, isNull);
          if (resolution == 'abort') {
            await notifier.abort();
            await run;
            expect(calls, 1);
            expect(container.read(provider).questionRequest, isNull);
            return;
          }
          if (resolution == 'dispose') {
            subscription.close();
            container.invalidate(provider);
            await run;
            expect(calls, 1);
            return;
          }

          expect(
            notifier.resolveUserQuestions('stale', [
              const UserQuestionAnswer.option('classic'),
            ]),
            isFalse,
          );
          expect(
            notifier.resolveUserQuestions('ask-directions', [
              const UserQuestionAnswer.option('classic'),
            ]),
            isTrue,
          );
          await run;
          expect(calls, 2);
          expect(container.read(provider).questionRequest, isNull);
          expect(container.read(provider).status, AgentChatRunStatus.idle);
        },
      );
    }

    for (final outcome in ['success', 'error', 'cancelled', 'start_failure']) {
      test(
        'Agent holds foreground execution until response settles: $outcome',
        () async {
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
          if (outcome == 'start_failure') {
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
                .setMockMethodCallHandler(foregroundChannel, (call) async {
                  foregroundCalls.add(call.method);
                  throw PlatformException(code: 'foreground_start_failed');
                });
            await container.read(provider.notifier).send('start task');
            expect(foregroundCalls, ['start']);
            expect(requests, isEmpty);
            expect(
              container.read(provider).error,
              contains('foreground_start_failed'),
            );
            expect(container.read(provider).status, AgentChatRunStatus.idle);
            return;
          }
          final entered = Completer<void>();
          final response = Completer<void>();
          wireCompletion = (request) async* {
            expect(foregroundCalls, ['start']);
            entered.complete();
            await response.future;
            if (outcome == 'error') throw StateError('test network failure');
            yield const AgentWireTextDelta('background response');
            yield const AgentWireFinish(stopReason: StopReason.stop);
          };
          final send = container
              .read(provider.notifier)
              .send('continue in background');
          await entered.future;
          expect(foregroundCalls, ['start']);
          final cancellation = outcome == 'cancelled'
              ? container.read(provider.notifier).abort()
              : null;
          response.complete();
          await cancellation;
          await send;
          expect(foregroundCalls, ['start', 'stop']);
          final messages = container
              .read(provider)
              .messages
              .whereType<AssistantMessage>();
          if (outcome == 'error') {
            expect(
              container.read(provider).error,
              contains('test network failure'),
            );
          } else if (outcome == 'success') {
            expect(
              messages.last.content
                  .whereType<AssistantTextContent>()
                  .single
                  .text,
              'background response',
            );
          }
          expect(container.read(provider).status, AgentChatRunStatus.idle);
        },
      );
    }

    test('创作指令只向可看图的模型提交一次，图片保持画布顺序，拒绝时整条不发', () async {
      final chat = container.read(provider.notifier);
      final a = img.encodePng(img.Image(width: 2, height: 3));
      final b = img.encodePng(img.Image(width: 3, height: 2));
      CreationCommand command(List<Uint8List> images) => CreationCommand(
        instruction: '图 2 的背景和图 1 的角色',
        references: images,
        describe: () => {'target': 'canvas'},
        current: () => true,
        parameters: () => null,
        apply: (_) async => false,
        editPrompt: (_, _) async => false,
        generate: (_) => throw StateError('不应生成'),
      );
      await _selectChatModel(container);
      await expectLater(
        chat.sendCreation(command([a])),
        throwsA(CreationImageError.vision),
      );
      final settings = container.read(promptAssistantConfigProvider.notifier);
      final config = ProviderPreset.openaiChat.createConfig().copyWith(
        allowImageInput: true,
      );
      await settings.upsertProvider(config);
      await settings.upsertModel(
        ModelConfig(
          providerId: config.id,
          name: 'gpt-4o',
          displayName: 'GPT-4o',
          forTask: AssistantTaskType.chat,
        ),
      );
      await container
          .read(agentSettingsProvider.notifier)
          .setModelReference(
            AgentModelReference(providerId: config.id, model: 'gpt-4o'),
          );
      expect(
        acceptsCreationImages(
          config.copyWith(allowImageInput: false),
          'gpt-4o',
        ),
        isFalse,
      );
      expect(acceptsCreationImages(config, 'unknown'), isFalse);
      await expectLater(
        chat.sendCreation(command([a, Uint8List(0)])),
        throwsA(CreationImageError.invalid),
      );
      await expectLater(
        chat.sendCreation(
          command([Uint8List(AgentChatInlineImagePolicy.maxBytes + 1)]),
        ),
        throwsA(CreationImageError.tooLarge),
      );
      expect(requests, isEmpty);
      expect(await chat.sendCreation(command([a, b])), isTrue);
      final user = requests.single.messages.whereType<UserMessage>().last;
      final names = requests.single.tools.map((tool) => tool.name);
      expect(names, contains('submit_generation_target'));
      expect(names, isNot(contains('get_prompt_state')));
      expect(requests.single.systemPrompt, isNot(contains('get_prompt_state')));
      expect(user.text, contains('Target data:'));
      expect(user.text, isNot(contains('actionable visual feedback')));
      expect(user.text, contains('图 2 的背景和图 1 的角色'));
      expect(inlineImagesOf(user).map((image) => image.bytes), [a, b]);
    });

    test('作品对话与局部建议使用各自工具集，覆盖模式保留目标事实', () async {
      await _selectChatModel(container);
      await container
          .read(agentSettingsProvider.notifier)
          .saveCustomSystemPrompt(
            mode: AgentSystemPromptMode.override,
            value: 'EXACT_OVERRIDE',
          );
      final chat = container.read(provider.notifier);
      final target = artworkTarget('fixture');
      expect(await chat.activateTarget(target), isTrue);
      CreationCommand command({bool local = false}) => CreationCommand(
        instruction: '讨论这个版本',
        describe: () => {'target': target},
        current: () => true,
        parameters: () => null,
        apply: (_) async => false,
        editPrompt: (_, _) async => false,
        generate: (_) => throw StateError('讨论不应生成'),
        scopedInstructions: local ? 'Selected region of image fixture.' : null,
        onlyTools: local
            ? [
                inpaintSuggestionsTool(
                  label: 'Suggestions',
                  current: () => true,
                  showSuggestions: (_) {},
                ),
              ]
            : null,
      );
      final unbind = chat.bindArtworkChat(target, command);
      addTearDown(unbind);
      await chat.send('这个版本构图怎么样？');
      final artwork = requests.single;
      expect(
        artwork.tools.map((tool) => tool.name),
        contains('submit_generation_target'),
      );
      expect(
        artwork.tools.map((tool) => tool.name),
        isNot(contains('get_prompt_state')),
      );
      expect(
        artwork.messages.whereType<UserMessage>().last.text,
        contains(target),
      );
      expect(
        artwork.messages.whereType<UserMessage>().last.text,
        isNot(contains('"positive_context"')),
      );
      expect(await chat.sendCreation(command(local: true)), isTrue);
      final scoped = requests.last;
      expect(
        scoped.tools.map((tool) => tool.name),
        unorderedEquals(['ask_user_question', 'suggest_local_prompts']),
      );
      expect(scoped.systemPrompt, 'EXACT_OVERRIDE');
      expect(
        scoped.messages.whereType<UserMessage>().last.text,
        contains('Selected region of image fixture.'),
      );
      expect(
        scoped.messages.whereType<UserMessage>().last.text,
        isNot(contains('"positive_context"')),
      );
    });

    test('配置新增服务商后立即刷新聊天路由', () async {
      final configNotifier = container.read(
        promptAssistantConfigProvider.notifier,
      );
      for (final item in [
        ...container.read(promptAssistantConfigProvider).providers,
      ]) {
        await configNotifier.upsertProvider(item.copyWith(enabled: false));
      }
      expect(container.read(provider).routeReady, isFalse);

      await configNotifier.upsertProvider(
        ProviderPreset.deepseek.createConfig(),
      );
      await configNotifier.upsertModel(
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
      await _waitForChatRoute(container);

      final state = container.read(provider);
      expect(state.routeReady, isTrue);
      expect(state.routeLabel, contains('DeepSeek'));
    });

    test(
      'resolves the selected Pi reasoning contract before dispatch',
      () async {
        final configNotifier = container.read(
          promptAssistantConfigProvider.notifier,
        );
        await configNotifier.upsertProvider(
          ProviderPreset.deepseek.createConfig(),
        );
        await configNotifier.upsertModel(
          const ModelConfig(
            providerId: 'deepseek',
            name: 'deepseek-v4-pro',
            displayName: 'DeepSeek V4 Pro',
            forTask: AssistantTaskType.chat,
          ),
        );
        await container
            .read(agentSettingsProvider.notifier)
            .setModelReference(
              const AgentModelReference(
                providerId: 'deepseek',
                model: 'deepseek-v4-pro',
              ),
            );
        await _waitForChatRoute(container);

        final notifier = container.read(provider.notifier);
        await notifier.setThinkingLevel(ThinkingLevel.high);
        await notifier.send('reason');

        expect(requests, hasLength(1));
        expect(requests.single.reasoning, 'high');
        expect(
          requests.single.reasoningRequest?.api,
          AgentReasoningApi.deepSeek,
        );
        expect(requests.single.reasoningRequest?.enabled, isTrue);
        expect(requests.single.reasoningRequest?.effort, 'high');
        expect(requests.single.maxOutputTokens, 384000);
        expect(requests.single.modelMaxOutputTokens, 384000);
        expect(
          requests.single.reasoningRequest?.preserveReasoningContent,
          isTrue,
        );
      },
    );

    test(
      'custom reasoning follows a session choice on its exact provider and model',
      () async {
        final config = container.read(promptAssistantConfigProvider.notifier);
        const id = 'gemini-carbon';
        for (final name in ['first', 'second']) {
          await config.upsertProvider(
            ProviderPreset.openaiCompatibleChat.createConfig(id: name),
          );
          await config.addProviderModels(name, [
            id,
          ], source: ModelSource.manual);
        }
        final chat = container.read(provider.notifier);
        await chat.selectChatModel('first', id);
        final original = container.read(provider).activeSessionId;
        expect(container.read(provider).availableThinkingLevels, [
          null,
          ThinkingLevel.low,
          ThinkingLevel.medium,
          ThinkingLevel.high,
        ]);
        await chat.send('default');
        await chat.setThinkingLevel(ThinkingLevel.high);
        await chat.send('selected');
        await chat.selectChatModel('second', id);
        expect(container.read(provider).thinkingLevel, isNull);
        await chat.send('other provider');
        await chat.setThinkingLevel(ThinkingLevel.low);
        await chat.send('other choice');
        await chat.newSession();
        await chat.switchSession(original);
        await chat.send('restored on other provider');
        await chat.selectChatModel('first', id);
        await chat.send('restored on first provider');
        await chat.setThinkingLevel(null);
        await chat.send('back to default');
        expect(requests.map((request) => request.reasoningRequest?.effort), [
          null,
          'high',
          null,
          'low',
          'low',
          'high',
          null,
        ]);
      },
    );

    group('configured chat menu', () {
      setUp(() async {
        const id = 'gemini-carbon';
        final config = container.read(promptAssistantConfigProvider.notifier);
        await config.upsertProvider(
          ProviderPreset.openaiCompatibleChat.createConfig(id: 'relay'),
        );
        await config.addProviderModels('relay', [
          id,
        ], source: ModelSource.manual);
        final chat = container.read(provider.notifier);
        await chat.selectChatModel('relay', id);
      });

      test('resetting the format allows the same chat effort again', () async {
        final chat = container.read(provider.notifier);
        final config = container.read(promptAssistantConfigProvider.notifier);
        await chat.setThinkingLevel(ThinkingLevel.high);
        await config.setModelReasoningFormat('relay', 'gemini-carbon', null);
        expect(container.read(provider).thinkingLevel, isNull);
        await chat.setThinkingLevel(ThinkingLevel.high);
        expect(container.read(provider).thinkingLevel, ThinkingLevel.high);
        await chat.send('reselected');
        expect(requests.single.reasoningRequest?.effort, 'high');
      });

      test(
        'a legacy custom selection belongs to its original declaration',
        () async {
          const model = 'gemini-carbon';
          final current = container.read(promptAssistantConfigProvider);
          final legacyConfig = current.copyWith(
            providers: [
              for (final p in current.providers)
                if (p.id == 'relay')
                  p.copyWith(
                    modelReasoningFormats: {
                      model: ModelReasoningFormat.chatEffort,
                    },
                  )
                else
                  p,
            ],
          );
          await storage.setSetting(
            StorageKeys.promptAssistantConfigJson,
            legacyConfig.encode(),
          );
          container.invalidate(promptAssistantConfigProvider);
          final config = container.read(promptAssistantConfigProvider.notifier);
          final legacy = await sessionRepo.create(
            const SessionCreateOptions(id: 'legacy-custom'),
          );
          await legacy.appendEntry(
            ModelChangeEntry(
              id: legacy.idGenerator(),
              provider: 'relay',
              modelId: model,
            ),
            'main',
          );
          await legacy.appendEntry(
            ThinkingLevelEntry(id: legacy.idGenerator(), thinkingLevel: 'high'),
            'main',
          );
          final chat = container.read(provider.notifier);
          await chat.switchSession('legacy-custom');
          expect(container.read(provider).thinkingLevel, ThinkingLevel.high);
          await config.setModelReasoningFormat('relay', model, null);
          await config.setTaskThinkingLevel(
            AssistantTaskType.translate,
            'relay',
            model,
            AssistantThinkingLevel.low,
          );
          expect(container.read(provider).thinkingLevel, isNull);
          await chat.setThinkingLevel(ThinkingLevel.high);
          await chat.send('selected again');
          expect(requests.single.reasoningRequest?.effort, 'high');
        },
      );

      test(
        'a task declaration cannot restore chat effort from session history',
        () async {
          final chat = container.read(provider.notifier);
          final config = container.read(promptAssistantConfigProvider.notifier);
          const model = 'gemini-carbon';
          await chat.setThinkingLevel(ThinkingLevel.high);
          await chat.send('old selection');
          final original = container.read(provider).activeSessionId;
          await chat.newSession();
          await config.setModelReasoningFormat('relay', model, null);
          await config.setTaskThinkingLevel(
            AssistantTaskType.translate,
            'relay',
            model,
            AssistantThinkingLevel.low,
          );
          expect(container.read(provider).thinkingLevel, isNull);
          await chat.switchSession(original);
          expect(container.read(provider).thinkingLevel, isNull);
          await chat.retryLastMessage();
          expect(requests.last.reasoningRequest?.effort, isNull);
          expect((await chat.rewindLastUserMessage())?.text, 'old selection');
          await config.addProviderModels('relay', [
            'another-model',
          ], source: ModelSource.manual);
          await chat.selectChatModel('relay', 'another-model');
          await chat.selectChatModel('relay', model);
          expect(container.read(provider).thinkingLevel, isNull);
          await chat.send('still default');
          await chat.newSession();
          expect(container.read(provider).thinkingLevel, isNull);
          expect(requests.map((r) => r.reasoningRequest?.effort), [
            'high',
            null,
            null,
          ]);
        },
      );

      test(
        'first send waits for the selected effort while provider storage is paused',
        () async {
          final chat = container.read(provider.notifier);
          final writing = Completer<void>();
          final release = Completer<void>();
          storage.beforeConfigWrite = () {
            writing.complete();
            return release.future;
          };
          final selected = chat.setThinkingLevel(ThinkingLevel.high);
          await writing.future;
          final sent = chat.send('hello');
          await Future<void>.delayed(Duration.zero);
          final statusWhileBlocked = container.read(provider).status;
          release.complete();
          await Future.wait([selected, sent]);
          expect(statusWhileBlocked, AgentChatRunStatus.idle);
          expect(container.read(provider).thinkingLevel, ThinkingLevel.high);
          expect(requests.single.model, 'gemini-carbon');
          expect(requests.single.reasoningRequest?.effort, 'high');
        },
      );

      testWidgets(
        'selecting a level in the combined menu reaches the next request',
        (tester) async {
          final chat = container.read(provider.notifier);
          final state = container.read(provider);
          late Future<void> dispatch;
          await tester.pumpWidget(
            MaterialApp(
              builder: (_, child) => UncontrolledProviderScope(
                container: container,
                child: child!,
              ),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: Center(
                  child: AgentChatConfigurationControl(
                    config: container.read(promptAssistantConfigProvider),
                    agentSettings: container.read(agentSettingsProvider),
                    routeLabel: state.routeLabel,
                    routeError: state.routeError,
                    enabled: true,
                    thinkingLevel: state.thinkingLevel,
                    availableThinkingLevels: state.availableThinkingLevels,
                    onModelSelected: chat.selectChatModel,
                    onThinkingSelected: (level) =>
                        dispatch = tester.runAsync(() async {
                          await chat.setThinkingLevel(level);
                          await chat.send('hello');
                        }),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(
            find.byKey(const ValueKey('agent-chat-model-selector')),
          );
          await tester.pumpAndSettle();
          final high = find.byKey(
            const ValueKey('agent-chat-thinking-option-high'),
          );
          await tester.scrollUntilVisible(
            high,
            100,
            scrollable: find
                .descendant(
                  of: find.byKey(
                    const ValueKey('agent-chat-configuration-options'),
                  ),
                  matching: find.byType(Scrollable),
                )
                .first,
          );
          await Scrollable.ensureVisible(tester.element(high), alignment: 0.5);
          expect(high.hitTestable(), findsOneWidget);
          await tester.tap(high);
          await tester.pump();
          await dispatch;
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(container.read(provider).thinkingLevel, ThinkingLevel.high);
          expect(requests.single.model, 'gemini-carbon');
          expect(requests.single.reasoningRequest?.effort, 'high');
        },
      );

      test(
        'retry after a reasoning error preserves model default on the new branch',
        () async {
          final chat = container.read(provider.notifier);
          wireCompletion = (request) {
            requests.add(request);
            return Stream.fromIterable(
              requests.length == 1
                  ? const [_rejectedReasoning, _droppedStream]
                  : const [
                      AgentWireTextDelta('ok'),
                      AgentWireFinish(stopReason: StopReason.stop),
                    ],
            );
          };
          await chat.setThinkingLevel(ThinkingLevel.high);
          await chat.send('same prompt');
          expect(
            container.read(provider).error,
            contains('Unsupported reasoning_effort'),
          );
          await chat.setThinkingLevel(null);
          final config = container.read(promptAssistantConfigProvider.notifier);
          final relay = container
              .read(promptAssistantConfigProvider)
              .providers
              .firstWhere((p) => p.id == 'relay');
          await config.upsertProvider(relay.copyWith(enabled: false));
          await chat.retryLastMessage();
          expect(requests, hasLength(1));
          expect(
            container
                .read(provider)
                .messages
                .whereType<UserMessage>()
                .last
                .text,
            'same prompt',
          );
          await config.upsertProvider(relay);
          await chat.retryLastMessage();
          final original = container.read(provider).activeSessionId;
          await chat.newSession();
          await chat.switchSession(original);
          await chat.send('follow up');
          expect(requests.map((r) => r.reasoningRequest?.effort), [
            'high',
            null,
            null,
          ]);
          expect(
            requests[1].messages.whereType<UserMessage>().last.text,
            'same prompt',
          );
          expect(container.read(provider).thinkingLevel, isNull);
        },
      );
    });

    test(
      'legacy thinking entries belong only to the provider and model that replied',
      () async {
        final config = container.read(promptAssistantConfigProvider.notifier);
        const model = 'gpt-5.2';
        for (final id in ['relay-a', 'relay-b']) {
          await config.upsertProvider(
            ProviderPreset.openaiCompatibleResponses.createConfig(id: id),
          );
          await config.addProviderModels(id, [
            model,
          ], source: ModelSource.manual);
        }
        final legacy = await sessionRepo.create(
          const SessionCreateOptions(id: 'legacy-reasoning'),
        );
        await legacy.appendEntry(
          ThinkingLevelEntry(id: legacy.idGenerator(), thinkingLevel: 'high'),
          'main',
        );
        await legacy.appendMessage(UserMessage.text('old question'));
        await legacy.appendMessage(
          AssistantMessage(
            content: const [AssistantTextContent('old answer')],
            stopReason: StopReason.stop,
            provider: 'relay-a',
            model: model,
          ),
        );
        final chat = container.read(provider.notifier);
        await chat.selectChatModel('relay-a', model);
        await chat.switchSession('legacy-reasoning');
        await chat.send('restored');
        await chat.selectChatModel('relay-b', model);
        await chat.send('other provider');
        await chat.selectChatModel('relay-a', model);
        await chat.send('back');
        expect(
          requests.map((r) => (r.provider.id, r.reasoningRequest?.effort)),
          [('relay-a', 'high'), ('relay-b', null), ('relay-a', 'high')],
        );
      },
    );

    test(
      'the current model gets the final legacy thinking level without a reply',
      () async {
        final config = container.read(promptAssistantConfigProvider.notifier);
        final relay = ProviderPreset.openaiCompatibleResponses.createConfig();
        const firstModel = 'gpt-5.1';
        const currentModel = 'gpt-5.2';
        await config.upsertProvider(relay);
        await config.addProviderModels(relay.id, [
          firstModel,
          currentModel,
        ], source: ModelSource.manual);
        final legacy = await sessionRepo.create(
          const SessionCreateOptions(id: 'legacy-pending-thinking'),
        );
        await legacy.appendMessage(UserMessage.text('old question'));
        await legacy.appendMessage(
          AssistantMessage(
            content: const [AssistantTextContent('old answer')],
            stopReason: StopReason.stop,
            provider: relay.id,
            model: firstModel,
          ),
        );
        await legacy.appendEntry(
          ThinkingLevelEntry(id: legacy.idGenerator(), thinkingLevel: 'high'),
          'main',
        );

        final chat = container.read(provider.notifier);
        await chat.selectChatModel(relay.id, currentModel);
        await chat.switchSession('legacy-pending-thinking');
        expect(container.read(provider).thinkingLevel, ThinkingLevel.high);
        await chat.selectChatModel(relay.id, firstModel);
        expect(container.read(provider).thinkingLevel, isNull);
      },
    );

    test(
      'known Responses model persists explicit off separately from model default',
      () async {
        final config = container.read(promptAssistantConfigProvider.notifier);
        const model = 'gpt-5.2';
        await config.upsertProvider(
          ProviderPreset.openaiCompatibleResponses.createConfig(id: 'relay'),
        );
        await config.addProviderModels('relay', [
          model,
        ], source: ModelSource.manual);
        final chat = container.read(provider.notifier);
        await chat.selectChatModel('relay', model);
        expect(
          container.read(provider).availableThinkingLevels,
          containsAll([null, ThinkingLevel.off]),
        );
        await chat.setThinkingLevel(ThinkingLevel.off);
        final original = container.read(provider).activeSessionId;
        await chat.newSession();
        await chat.switchSession(original);
        expect(container.read(provider).thinkingLevel, ThinkingLevel.off);
        await chat.send('explicit off');
        await chat.setThinkingLevel(null);
        await chat.send('default');
        expect(requests.first.reasoningRequest?.enabled, isFalse);
        expect(requests.last.reasoningRequest!.enabled, isNull);
        expect(requests.last.reasoningRequest!.effort, isNull);
      },
    );

    test(
      'model default retains the DeepSeek replay protocol in chat requests',
      () async {
        final config = container.read(promptAssistantConfigProvider.notifier);
        final relay = ProviderPreset.deepseek.createConfig();
        const model = 'deepseek-reasoner';
        await config.upsertProvider(relay);
        await config.addProviderModels(relay.id, [
          model,
        ], source: ModelSource.manual);
        final chat = container.read(provider.notifier);
        await chat.selectChatModel(relay.id, model);
        await chat.send('model default');
        final request = requests.single;
        expect(request.reasoning, isNull);
        expect(request.reasoningRequest!.enabled, isNull);
        expect(request.reasoningRequest!.preserveReasoningContent, isTrue);
      },
    );

    test('temporary route loss preserves the session thinking level', () async {
      final configNotifier = container.read(
        promptAssistantConfigProvider.notifier,
      );
      await configNotifier.upsertProvider(
        ProviderPreset.deepseek.createConfig(),
      );
      await configNotifier.upsertModel(
        const ModelConfig(
          providerId: 'deepseek',
          name: 'deepseek-v4-pro',
          displayName: 'DeepSeek V4 Pro',
          forTask: AssistantTaskType.chat,
        ),
      );
      await container
          .read(agentSettingsProvider.notifier)
          .setModelReference(
            const AgentModelReference(
              providerId: 'deepseek',
              model: 'deepseek-v4-pro',
            ),
          );
      await _waitForChatRoute(container);

      final notifier = container.read(provider.notifier);
      await notifier.setThinkingLevel(ThinkingLevel.high);
      final deepSeek = container
          .read(promptAssistantConfigProvider)
          .providers
          .firstWhere((item) => item.id == 'deepseek');

      await configNotifier.upsertProvider(deepSeek.copyWith(enabled: false));
      await _waitForChatRoute(container, ready: false);
      expect(container.read(provider).routeReady, isFalse);
      expect(container.read(provider).thinkingLevel, ThinkingLevel.high);

      await configNotifier.upsertProvider(deepSeek.copyWith(enabled: true));
      await _waitForChatRoute(container);
      expect(container.read(provider).routeReady, isTrue);
      expect(container.read(provider).thinkingLevel, ThinkingLevel.high);

      await notifier.send('still reason');
      expect(requests.single.reasoning, 'high');
    });

    test(
      'switching models refreshes supported thinking levels and corrects state',
      () async {
        final configNotifier = container.read(
          promptAssistantConfigProvider.notifier,
        );
        await configNotifier.upsertProvider(
          ProviderPreset.deepseek.createConfig(),
        );
        await configNotifier.upsertModel(
          const ModelConfig(
            providerId: 'deepseek',
            name: 'deepseek-v4-pro',
            displayName: 'DeepSeek V4 Pro',
            forTask: AssistantTaskType.chat,
          ),
        );
        await configNotifier.upsertProvider(
          ProviderPreset.gemini.createConfig(),
        );
        await configNotifier.upsertModel(
          const ModelConfig(
            providerId: 'gemini',
            name: 'gemini-1.5-pro',
            displayName: 'Gemini 1.5 Pro',
            forTask: AssistantTaskType.chat,
          ),
        );
        await container
            .read(agentSettingsProvider.notifier)
            .setModelReference(
              const AgentModelReference(
                providerId: 'deepseek',
                model: 'deepseek-v4-pro',
              ),
            );
        await _waitForChatRoute(container);

        final notifier = container.read(provider.notifier);
        await notifier.setThinkingLevel(ThinkingLevel.high);
        expect(container.read(provider).thinkingLevel, ThinkingLevel.high);

        await notifier.selectChatModel('gemini', 'gemini-1.5-pro');

        final state = container.read(provider);
        expect(state.routeReady, isTrue);
        expect(state.availableThinkingLevels, [null]);
        expect(state.thinkingLevel, isNull);
        expect(
          container.read(agentSettingsProvider).settings.chat.modelReference,
          const AgentModelReference(
            providerId: 'gemini',
            model: 'gemini-1.5-pro',
          ),
        );
      },
    );

    test(
      'new sessions inherit and persist the current thinking level',
      () async {
        final configNotifier = container.read(
          promptAssistantConfigProvider.notifier,
        );
        await configNotifier.upsertProvider(
          ProviderPreset.deepseek.createConfig(),
        );
        await configNotifier.upsertModel(
          const ModelConfig(
            providerId: 'deepseek',
            name: 'deepseek-v4-pro',
            displayName: 'DeepSeek V4 Pro',
            forTask: AssistantTaskType.chat,
          ),
        );
        await container
            .read(agentSettingsProvider.notifier)
            .setModelReference(
              const AgentModelReference(
                providerId: 'deepseek',
                model: 'deepseek-v4-pro',
              ),
            );
        await _waitForChatRoute(container);

        final notifier = container.read(provider.notifier);
        await notifier.setThinkingLevel(ThinkingLevel.high);
        final previousSessionId = container.read(provider).activeSessionId;

        await notifier.newSession();

        final nextState = container.read(provider);
        expect(nextState.activeSessionId, isNot(previousSessionId));
        expect(nextState.thinkingLevel, ThinkingLevel.high);
        final metadata = (await sessionRepo.list()).firstWhere(
          (item) => item.id == nextState.activeSessionId,
        );
        final session = await sessionRepo.open(metadata);
        final entries = await session.findEntriesOnBranch(
          const EntryQuery(order: EntryOrder.oldestFirst),
        );
        expect(
          entries.whereType<ThinkingLevelEntry>().last.thinkingLevel,
          'high',
        );
      },
    );

    test('resumes a suspended operation instead of starting another', () async {
      final configNotifier = container.read(
        promptAssistantConfigProvider.notifier,
      );
      await configNotifier.upsertProvider(
        ProviderPreset.deepseek.createConfig(),
      );
      await configNotifier.upsertModel(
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
      await _waitForChatRoute(container);

      final notifier = container.read(provider.notifier);
      final suspendedSessionId = container.read(provider).activeSessionId;
      await notifier.newSession();
      final metadata = (await sessionRepo.list()).firstWhere(
        (item) => item.id == suspendedSessionId,
      );
      final suspendedSession = await sessionRepo.open(metadata);
      const suspendedRunId = 'suspended-run';
      await suspendedSession.appendRecord(
        OperationStartedRecord(
          id: suspendedRunId,
          lane: 'main',
          sourceLeafId: null,
          intent: const RunIntent(kind: RunIntentKind.run),
        ),
      );
      await suspendedSession.appendMessage(UserMessage.text('original task'));
      await suspendedSession.appendMessage(
        AssistantMessage(
          content: const [AssistantTextContent('partial answer')],
          stopReason: StopReason.stop,
        ),
      );

      await notifier.switchSession(suspendedSessionId);
      expect(container.read(provider).turns.single.status.name, 'interrupted');

      await notifier.send('continue the task');

      expect(container.read(provider).error, isEmpty);
      expect(requests, hasLength(1));
      expect(
        requests.single.messages.whereType<UserMessage>().map(
          (message) => message.text,
        ),
        ['original task', 'continue the task'],
      );
      final reopened = await sessionRepo.open(metadata);
      expect(await reopened.findOpenOperations('main'), isEmpty);
      expect(
        (await reopened.findRecords()).whereType<OperationStartedRecord>(),
        hasLength(1),
      );
    });

    test('publishes provider text deltas before the stream finishes', () async {
      await _selectChatModel(container);
      final subscribed = Completer<void>();
      final stream = StreamController<AgentWireEvent>(
        onListen: subscribed.complete,
      );
      wireCompletion = (request) {
        requests.add(request);
        return stream.stream;
      };
      final notifier = container.read(provider.notifier);
      final send = notifier.send('stream this');
      await subscribed.future.timeout(const Duration(seconds: 2));

      stream.add(const AgentWireTextDelta('first'));
      await waitForProviderState(
        container,
        provider,
        (state) => state.streamingMessage?.text == 'first',
        'First provider delta was not published',
      );
      expect(container.read(provider).workPhase, AgentChatWorkPhase.responding);

      stream
        ..add(const AgentWireTextDelta(' second'))
        ..add(const AgentWireFinish(stopReason: StopReason.stop));
      await stream.close();
      await send;

      expect(container.read(provider).streamingMessage, isNull);
      expect(
        container
            .read(provider)
            .messages
            .whereType<AssistantMessage>()
            .last
            .text,
        'first second',
      );
    });

    group('auto retry', () {
      test(
        'a stream timeout retries when the provider is named Billing',
        () async {
          final config = container.read(promptAssistantConfigProvider.notifier);
          final relay = ProviderPreset.openaiCompatibleChat
              .createConfig()
              .copyWith(name: 'Billing');
          const model = 'gpt-5.2';
          await config.upsertProvider(relay);
          await config.addProviderModels(relay.id, [
            model,
          ], source: ModelSource.manual);
          final chat = container.read(provider.notifier);
          await chat.selectChatModel(relay.id, model);
          wireCompletion = (request) async* {
            requests.add(request);
            if (requests.length == 1) {
              yield agentWireErrorFrom(
                ProviderResponseError('Upstream timeout', null),
                request,
              );
            } else {
              yield const AgentWireTextDelta('Recovered');
              yield const AgentWireFinish(stopReason: StopReason.stop);
            }
          };
          final retryErrors = <String>[];
          final subscription = container.listen(provider, (_, next) {
            if (next.retryStatus case final status?) {
              retryErrors.add(status.errorMessage);
            }
          });
          addTearDown(subscription.close);

          await chat.send('Test');

          expect(requests, hasLength(2));
          expect(retryErrors, contains(contains('provider=Billing')));
          expect(
            container
                .read(provider)
                .messages
                .whereType<AssistantMessage>()
                .last
                .text,
            'Recovered',
          );
        },
      );

      test('transient failure continues the same operation', () async {
        await _selectChatModel(container);
        wireCompletion = (request) async* {
          requests.add(request);
          if (requests.length == 1) {
            yield const AgentWireTextDelta('half an ans');
            yield _droppedStream;
          } else {
            yield AgentWireTextDelta(
              requests.length == 2 ? 'Recovered' : 'Next answer',
            );
            yield const AgentWireFinish(stopReason: StopReason.stop);
          }
        };
        final phases = <AgentChatWorkPhase>[];
        final retryStatuses = <AgentChatRetryStatus>[];
        final errors = <String>[];
        final subscription = container.listen(provider, (_, next) {
          phases.add(next.workPhase);
          if (next.retryStatus case final status?) retryStatuses.add(status);
          if (next.error.isNotEmpty) errors.add(next.error);
        });
        addTearDown(subscription.close);
        final notifier = container.read(provider.notifier);

        await notifier.send('Test');

        expect(requests, hasLength(2));
        expect(requests[1].messages, hasLength(requests[0].messages.length));
        expect(requests[1].messages.whereType<AssistantMessage>(), isEmpty);
        expect(retryStatuses.first.attempt, 1);
        expect(retryStatuses.first.maxAttempts, 3);
        expect(phases, contains(AgentChatWorkPhase.retrying));
        expect(errors, isEmpty);
        final state = container.read(provider);
        expect(state.retryStatus, isNull);
        expect(state.status, AgentChatRunStatus.idle);
        expect(
          state.messages.whereType<AssistantMessage>().map((m) => m.text),
          ['half an ans', 'Recovered'],
        );
        final records = await _sessionRecords(
          sessionRepo,
          state.activeSessionId,
        );
        expect(records.whereType<OperationStartedRecord>(), hasLength(1));
        expect(
          records.whereType<OperationFinishedRecord>().single.outcome,
          OperationOutcomeKind.completed,
        );

        await notifier.send('Next');
        final replayed = requests[2].messages.whereType<AssistantMessage>().map(
          (m) => m.text,
        );
        expect(replayed, ['Recovered']);
      });

      test('exhausted retries surface the final error and count', () async {
        await _selectChatModel(container);
        wireCompletion = (request) {
          requests.add(request);
          return Stream<AgentWireEvent>.value(
            const AgentWireError(
              'LLM request failed: HTTP 503: provider=DeepSeek: overloaded',
            ),
          );
        };

        await container.read(provider.notifier).send('Test');

        expect(requests, hasLength(4));
        final state = container.read(provider);
        expect(state.error, contains('HTTP 503'));
        expect(state.errorRetryAttempts, 3);
        expect(state.retryStatus, isNull);
        expect(state.status, AgentChatRunStatus.idle);
        final records = await _sessionRecords(
          sessionRepo,
          state.activeSessionId,
        );
        expect(records.whereType<OperationStartedRecord>(), hasLength(1));
        final finished = records.whereType<OperationFinishedRecord>().single;
        expect(finished.outcome, OperationOutcomeKind.failed);
        expect(finished.error?.message, contains('HTTP 503'));
      });

      test('deterministic failure is reported without retrying', () async {
        await _selectChatModel(container);
        wireCompletion = (request) {
          requests.add(request);
          return Stream<AgentWireEvent>.value(
            const AgentWireError(
              'LLM request failed: HTTP 401: provider=DeepSeek: bad key',
            ),
          );
        };

        await container.read(provider.notifier).send('Test');

        expect(requests, hasLength(1));
        final state = container.read(provider);
        expect(state.error, contains('HTTP 401'));
        expect(state.errorRetryAttempts, 0);
      });

      test('stopping during backoff cancels the retry cleanly', () async {
        await _selectChatModel(container);
        wireCompletion = (request) {
          requests.add(request);
          return Stream<AgentWireEvent>.value(_droppedStream);
        };
        final notifier = container.read(provider.notifier);
        Future<void>? stopping;
        final subscription = container.listen(provider, (_, next) {
          if (next.retryStatus != null && stopping == null) {
            stopping = Future<void>.microtask(notifier.abort);
          }
        });
        addTearDown(subscription.close);

        await notifier.send('Test');
        await stopping;

        expect(requests, hasLength(1));
        final state = container.read(provider);
        expect(state.error, isEmpty);
        expect(state.retryStatus, isNull);
        expect(state.status, AgentChatRunStatus.idle);
        expect(state.workPhase, AgentChatWorkPhase.idle);
        final records = await _sessionRecords(
          sessionRepo,
          state.activeSessionId,
        );
        expect(records.whereType<OperationStartedRecord>(), hasLength(1));
        expect(
          records.whereType<OperationFinishedRecord>().single.outcome,
          OperationOutcomeKind.aborted,
        );

        wireCompletion = (request) {
          requests.add(request);
          return Stream<AgentWireEvent>.fromIterable(const [
            AgentWireTextDelta('fresh'),
            AgentWireFinish(stopReason: StopReason.stop),
          ]);
        };
        await notifier.send('Again');
        expect(requests, hasLength(2));
      });

      test('a retried tool loop finishes before the send settles', () async {
        await _selectChatModel(container);
        wireCompletion = (request) async* {
          requests.add(request);
          switch (requests.length) {
            case 1:
              yield _droppedStream;
            case 2:
              yield const AgentWireTextDelta('Looking that up now.');
              yield const AgentWireToolCallDone(
                id: 'call_1',
                name: 'read_skill',
                arguments: {'name': 'test-skill'},
              );
              yield const AgentWireFinish(stopReason: StopReason.toolUse);
            default:
              yield AgentWireTextDelta('Answer ${requests.length}.');
              yield const AgentWireFinish(stopReason: StopReason.stop);
          }
        };
        final notifier = container.read(provider.notifier);

        await notifier.send('Test');

        expect(requests, hasLength(3));
        expect(
          requests[2].messages.whereType<ToolResultMessage>().single.toolCallId,
          'call_1',
        );
        final state = container.read(provider);
        expect(state.status, AgentChatRunStatus.idle);
        expect(state.error, isEmpty);
        await notifier.send('Follow-up');
        expect(requests, hasLength(4));
      });
    });

    test('persists steering and follow-up input before delivery', () async {
      final configNotifier = container.read(
        promptAssistantConfigProvider.notifier,
      );
      await configNotifier.upsertProvider(
        ProviderPreset.deepseek.createConfig(),
      );
      await configNotifier.upsertModel(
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
      await _waitForChatRoute(container);

      final subscribed = Completer<void>();
      final stream = StreamController<AgentWireEvent>(
        onListen: subscribed.complete,
      );
      wireCompletion = (request) {
        requests.add(request);
        if (requests.length == 1) return stream.stream;
        return Stream<AgentWireEvent>.value(
          const AgentWireFinish(stopReason: StopReason.stop),
        );
      };
      final notifier = container.read(provider.notifier);
      final firstSend = notifier.send('start');
      await subscribed.future.timeout(const Duration(seconds: 2));

      await notifier.send('steer now');
      expect(
        await notifier.sendContent(const [
          UserTextContent('follow later'),
        ], followUp: true),
        isTrue,
      );

      final activeSessionId = container.read(provider).activeSessionId;
      final metadata = (await sessionRepo.list()).firstWhere(
        (item) => item.id == activeSessionId,
      );
      final activeSession = await sessionRepo.open(metadata);
      final queueRecords = (await activeSession.findRecords(
        const RecordQuery(
          type: 'queue_enqueued',
          order: EntryOrder.oldestFirst,
        ),
      )).whereType<QueueEnqueuedRecord>().toList();
      expect(queueRecords.map((record) => record.queue), [
        QueueKind.steer,
        QueueKind.followUp,
      ]);
      expect(await activeSession.getEntry(queueRecords[0].target.id), isNull);
      expect(await activeSession.getEntry(queueRecords[1].target.id), isNull);

      stream.add(const AgentWireFinish(stopReason: StopReason.stop));
      await stream.close();
      await firstSend;

      expect(requests, hasLength(3));
      final completedSession = await sessionRepo.open(metadata);
      final completedRecords = await completedSession.findRecords();
      expect(
        completedRecords.whereType<OperationStartedRecord>(),
        hasLength(1),
      );
      expect(
        completedRecords.whereType<OperationFinishedRecord>(),
        hasLength(1),
      );
      expect(
        (await completedSession.getEntry(queueRecords[0].target.id))?.id,
        queueRecords[0].target.id,
      );
      expect(
        (await completedSession.getEntry(queueRecords[1].target.id))?.id,
        queueRecords[1].target.id,
      );
    });

    test(
      'override preserves custom body and runtime context across sessions',
      () async {
        final configNotifier = container.read(
          promptAssistantConfigProvider.notifier,
        );
        await configNotifier.upsertProvider(
          ProviderPreset.deepseek.createConfig(),
        );
        await configNotifier.upsertModel(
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
        await container
            .read(agentSettingsProvider.notifier)
            .saveCustomSystemPrompt(
              mode: AgentSystemPromptMode.override,
              value: 'EXACT_OVERRIDE',
            );

        final notifier = container.read(provider.notifier);
        final firstSessionId = container.read(provider).activeSessionId;
        await notifier.send('first');
        await notifier.newSession();
        await notifier.send('new session');
        await notifier.switchSession(firstSessionId);
        await notifier.send('restored session');

        expect(requests, hasLength(3));
        for (final request in requests) {
          expect(
            request.systemPrompt,
            startsWith('EXACT_OVERRIDE\n\n<aaalice_runtime_context>'),
          );
          expect(request.systemPrompt, contains(tempDir.path));
          expect(
            request.tools.map((tool) => tool.name),
            isNot(contains('web_search')),
          );
          expect(request.systemPrompt, isNot(contains('web_search')));
          expect(
            request.systemPrompt,
            isNot(contains('You are the AI agent inside Aaalice')),
          );
          expect(request.systemPrompt, isNot(contains('<skills>')));
          expect(request.tools, isNotEmpty);
        }
      },
    );

    test(
      'restores usage per session and clears it for a new session',
      () async {
        final notifier = container.read(provider.notifier);
        final repo = JsonlSessionRepo(tempDir);
        final firstId = container.read(provider).activeSessionId;
        final firstMetadata = (await repo.list()).single;
        final firstSession = await repo.open(firstMetadata);
        await firstSession.appendMessage(
          _assistant(const Usage(input: 12, output: 5, totalTokens: 17)),
        );

        await notifier.newSession();
        final secondId = container.read(provider).activeSessionId;
        expect(secondId, isNot(firstId));
        expect(container.read(provider).totalUsage?.totalTokens, 0);

        await notifier.switchSession(firstId);
        expect(container.read(provider).totalUsage?.totalTokens, 17);

        await notifier.switchSession(secondId);
        expect(container.read(provider).totalUsage?.totalTokens, 0);
      },
    );

    test('restores legacy read image paths when switching sessions', () async {
      final notifier = container.read(provider.notifier);
      final repo = JsonlSessionRepo(tempDir);
      final firstId = container.read(provider).activeSessionId;
      final firstMetadata = (await repo.list()).single;
      final firstSession = await repo.open(firstMetadata);
      final image = File(
        '${tempDir.path}${Platform.pathSeparator}legacy-result.png',
      );
      await image.writeAsBytes(const [0x89, 0x50, 0x4e, 0x47]);
      await firstSession.appendMessage(
        AssistantMessage(
          content: const [
            ToolCallContent(
              id: 'legacy-read',
              name: 'read',
              arguments: {'path': 'legacy-result.png'},
            ),
          ],
          stopReason: StopReason.toolUse,
        ),
      );
      await firstSession.appendMessage(
        ToolResultMessage(
          toolCallId: 'legacy-read',
          toolName: 'read',
          content: const [ToolResultTextContent('Read image file [image/png]')],
        ),
      );

      await notifier.newSession();
      await notifier.switchSession(firstId);

      final result = container
          .read(provider)
          .messages
          .whereType<ToolResultMessage>()
          .single;
      expect(result.details, {
        'files': [image.path],
      });
    });

    test(
      'edited resend forks before the old user message in main context',
      () async {
        final notifier = container.read(provider.notifier);
        final repo = JsonlSessionRepo(tempDir);
        final firstId = container.read(provider).activeSessionId;
        final firstMetadata = (await repo.list()).single;
        final firstSession = await repo.open(firstMetadata);
        await firstSession.appendMessage(UserMessage.text('first request'));
        await firstSession.appendMessage(_assistant(const Usage()));
        await firstSession.appendMessage(UserMessage.text('second request'));
        await firstSession.appendMessage(_assistant(const Usage()));

        await notifier.newSession();
        await notifier.switchSession(firstId);
        expect(container.read(provider).messages, hasLength(4));

        final rewound = await notifier.rewindLastUserMessage();

        expect(rewound?.text, 'second request');
        expect(
          container.read(provider).messages.map((message) => message.role),
          ['user', 'assistant'],
        );
        expect(container.read(provider).sessionTransitioning, isFalse);

        final reopenedRepo = JsonlSessionRepo(tempDir);
        final reopenedMetadata = (await reopenedRepo.list()).firstWhere(
          (metadata) => metadata.id == firstId,
        );
        final reopened = await reopenedRepo.open(reopenedMetadata);
        await reopened.appendMessage(UserMessage.text('corrected request'));
        final mainBranch = await reopened.findEntriesOnBranch();
        final allEntries = await reopened.findEntries();
        final mainContextMessages = mainBranch
            .whereType<MessageEntry>()
            .map((entry) => entry.message)
            .toList(growable: false);
        expect(
          mainContextMessages.whereType<UserMessage>().map(
            (message) => message.text,
          ),
          ['corrected request', 'first request'],
        );
        expect(
          mainContextMessages.whereType<UserMessage>().map(
            (message) => message.text,
          ),
          isNot(contains('second request')),
        );
        expect(mainBranch.whereType<MessageEntry>(), hasLength(3));
        expect(allEntries.whereType<MessageEntry>(), hasLength(5));
      },
    );

    test('failed edited send can restore the original main lane', () async {
      final notifier = container.read(provider.notifier);
      final repo = JsonlSessionRepo(tempDir);
      final sessionId = container.read(provider).activeSessionId;
      final metadata = (await repo.list()).single;
      final session = await repo.open(metadata);
      await session.appendMessage(UserMessage.text('keep this request'));
      await session.appendMessage(_assistant(const Usage()));

      await notifier.newSession();
      await notifier.switchSession(sessionId);
      final checkpoint = await notifier.beginEditedMessageRewind(
        notifier.lastVisibleUserEntry!.id,
      );
      expect(checkpoint, isNotNull);
      final rewind = checkpoint!;
      expect(rewind.resources, isEmpty);
      expect(container.read(provider).messages, isEmpty);

      await notifier.restoreEditedMessageRewind(rewind);

      expect(container.read(provider).messages.map((message) => message.role), [
        'user',
        'assistant',
      ]);
      final reopened = await JsonlSessionRepo(tempDir).open(metadata);
      expect(reopened.findEntriesOnBranch(), completion(hasLength(2)));
    });

    test('a leading skill command injects the skill instructions', () async {
      final notifier = container.read(provider.notifier);
      await _selectChatModel(container);

      await notifier.send('/test-skill draw a cat');

      // The skill body leads and the typed text closes the message, so the
      // model reads the instructions before the request.
      final sent = requests.single.messages.whereType<UserMessage>().single;
      expect(sent.text, contains('<skill name="test-skill"'));
      expect(sent.text, contains('SKILL BODY'));
      expect(sent.text, endsWith('/test-skill draw a cat'));
    });

    test('a bare skill command still carries the instructions', () async {
      final notifier = container.read(provider.notifier);
      await _selectChatModel(container);

      await notifier.send('/test-skill');

      final sent = requests.single.messages.whereType<UserMessage>().single;
      expect(sent.text, contains('SKILL BODY'));
      expect(sent.text, endsWith('/test-skill'));
    });

    test('a skill command ignores the case of the directory name', () async {
      final notifier = container.read(provider.notifier);
      await _selectChatModel(container);

      await notifier.send('/mixed-case draw a cat');

      final sent = requests.single.messages.whereType<UserMessage>().single;
      expect(sent.text, contains('<skill name="Mixed-Case"'));
      expect(sent.text, contains('MIXED BODY'));
    });

    test('an unknown command is sent as plain text', () async {
      final notifier = container.read(provider.notifier);
      await _selectChatModel(container);

      await notifier.send('/not-a-skill hello');

      final sent = requests.single.messages.whereType<UserMessage>().single;
      expect(sent.text, '/not-a-skill hello');
      expect(sent.text, isNot(contains('SKILL BODY')));
    });

    test(
      'manual compaction reports that a short session has nothing to fold',
      () async {
        final notifier = container.read(provider.notifier);
        await _selectChatModel(container);
        await notifier.send('draw a cat');
        requests.clear();

        final outcome = await notifier.compactNow();

        expect(outcome, isA<AgentChatCompactionSkipped>());
        expect(
          (outcome as AgentChatCompactionSkipped).reason,
          AgentChatCompactionSkipReason.nothingToCompact,
        );
        // The whole point of the guard: summarizing an empty history would burn a
        // request and then overwrite the context with the result.
        expect(requests, isEmpty);
        expect(container.read(provider).compacting, isFalse);
      },
    );

    group('compaction continuation', () {
      const high = Usage(totalTokens: 125000);
      const low = Usage(totalTokens: 100);
      const summary = [
        AgentWireTextDelta('checkpoint'),
        AgentWireFinish(
          stopReason: StopReason.stop,
          usage: Usage(totalTokens: 50),
        ),
      ];
      const tool = AgentWireToolCallDone(
        id: 'skill-1',
        name: 'read_skill',
        arguments: {'name': 'test-skill'},
      );
      late AgentChatNotifier chat;
      Future<void> seed({bool nearLimit = false}) async {
        chat = container.read(provider.notifier);
        await _selectChatModel(container);
        wireCompletion = (request) async* {
          yield const AgentWireTextDelta('previous');
          yield AgentWireFinish(
            stopReason: StopReason.stop,
            usage:
                nearLimit &&
                    (request.messages.last as UserMessage).text == 'four'
                ? high
                : low,
          );
        };
        for (final text in ['one', 'two', 'x' * 80000, 'four']) {
          await chat.send(text);
        }
      }

      for (final trigger in ['send', 'tool', 'manual']) {
        test(
          '$trigger keeps the request tail and restores the reply budget',
          () async {
            final largeResult = 'skill content ' * 4000;
            if (trigger == 'tool') {
              container.dispose();
              container = makeContainer(
                skills: [
                  HarnessSkill(
                    name: _testSkill.name,
                    description: _testSkill.description,
                    content: largeResult,
                    filePath: _testSkill.filePath,
                  ),
                ],
              );
              await waitForChatAndSettings(container, provider);
            }
            await seed(nearLimit: trigger != 'tool');
            var summaries = 0;
            wireCompletion = (request) async* {
              if (request.tools.isEmpty) {
                summaries++;
                yield* Stream.fromIterable(summary);
                return;
              }
              if (trigger == 'tool' &&
                  request.messages.last is UserMessage &&
                  (request.messages.last as UserMessage).text == 'continue') {
                yield tool;
                yield const AgentWireFinish(
                  stopReason: StopReason.toolUse,
                  usage: high,
                );
                return;
              }
              requests.add(request);
              if (request.effectiveMaxOutputTokens == 1) {
                yield const AgentWireFinish(stopReason: StopReason.length);
                return;
              }
              yield AgentWireTextDelta('answer ${requests.length}');
              yield const AgentWireFinish(
                stopReason: StopReason.stop,
                usage: low,
              );
            };
            final history = container.read(provider).messages;
            if (trigger == 'manual') {
              expect(await chat.compactNow(), isA<AgentChatCompactionDone>());
              expect(requests, isEmpty);
              expect(container.read(provider).messages, history);
            }
            await chat.send('continue');
            final first = container.read(provider);
            await chat.send('again');
            final state = container.read(provider);
            final records = await _sessionRecords(
              sessionRepo,
              state.activeSessionId,
            );
            final budgets = requests
                .map((r) => r.effectiveMaxOutputTokens)
                .toList();
            final tools = records.whereType<ToolStartedRecord>().length;
            final replies = state.messages
                .whereType<AssistantMessage>()
                .map((m) => m.text)
                .where((t) => t.startsWith('answer'))
                .toList();
            expect(requests.map((r) => r.maxOutputTokens), [8192, 8192]);
            expect(budgets, [8192, 8192]);
            expect(summaries, 1);
            expect(
              (requests.first.messages.first as UserMessage).text,
              contains('checkpoint'),
            );
            expect((requests.last.messages.last as UserMessage).text, 'again');
            final tail = requests.first.messages;
            if (trigger == 'tool') {
              expect(
                (tail[tail.length - 2] as AssistantMessage).toolCalls.single.id,
                'skill-1',
              );
              expect((tail.last as ToolResultMessage).toolCallId, 'skill-1');
              final result = tail.last as ToolResultMessage;
              expect(result.isError, isFalse);
              expect(result.text.length, largeResult.length);
            }
            expect(tail.whereType<UserMessage>().last.text, 'continue');
            expect(tools, trigger == 'tool' ? 1 : 0);
            expect((first.messages.last as AssistantMessage).text, 'answer 1');
            expect(replies, ['answer 1', 'answer 2']);
            expect(
              state.totalUsage?.totalTokens,
              trigger == 'tool' ? 125650 : 125550,
            );
            expect(state.status, AgentChatRunStatus.idle);
            expect(state.error, isEmpty);
          },
        );
      }

      test('a late manual summary cannot replace another session', () async {
        await seed(nearLimit: true);
        final original = container.read(provider).activeSessionId;
        final started = Completer<void>();
        final finish = Completer<void>();
        wireCompletion = (request) async* {
          if (request.tools.isEmpty) {
            if (!started.isCompleted) started.complete();
            await finish.future;
            yield* Stream.fromIterable(summary);
          } else {
            requests.add(request);
            yield const AgentWireTextDelta('reply');
            yield const AgentWireFinish(stopReason: StopReason.stop);
          }
        };
        final pending = chat.compactNow();
        await started.future;
        await chat.newSession();
        finish.complete();
        await pending;
        expect(container.read(provider).activeSessionId, isNot(original));
        await chat.send('other');
        expect(requests.single.messages, hasLength(1));
        await chat.switchSession(original);
        await chat.send('original');
        expect(
          (requests.last.messages.first as UserMessage).text,
          contains('checkpoint'),
        );
        expect(requests.last.effectiveMaxOutputTokens, 8192);
        expect(container.read(provider).totalUsage?.totalTokens, 125350);
      });

      for (final reason in [StopReason.stop, StopReason.length]) {
        test(
          'empty ${reason.name} reports a failure without resending',
          () async {
            await _selectChatModel(container);
            wireCompletion = (request) async* {
              requests.add(request);
              yield AgentWireFinish(stopReason: reason);
            };
            await container.read(provider.notifier).send('question');
            final state = container.read(provider);
            expect(state.error, contains(reason.name));
            expect(state.status, AgentChatRunStatus.idle);
            expect(requests, hasLength(1));
            final records = await _sessionRecords(
              sessionRepo,
              state.activeSessionId,
            );
            expect(
              records.whereType<OperationFinishedRecord>().single.outcome,
              OperationOutcomeKind.failed,
            );
          },
        );
      }

      test(
        'consecutive creation batches keep one submission per command across recovery',
        () async {
          await seed();
          await chat.setPermissionMode(AgentPermissionMode.autopilot);
          final submitted = <int>[];
          final approvals = container.listen(provider, (_, next) {
            final approval = next.approvalRequest;
            if (approval != null) {
              scheduleMicrotask(
                () => chat.resolveToolApproval(approval.toolCallId, true),
              );
            }
          });
          addTearDown(approvals.close);
          for (final batch in [1, 2]) {
            var calls = 0;
            wireCompletion = (request) async* {
              if (request.tools.isEmpty) {
                yield* Stream.fromIterable(summary);
                return;
              }
              calls++;
              if (calls == 1 || calls == 3) {
                yield AgentWireToolCallDone(
                  id: 'batch-$batch-$calls',
                  name: 'submit_generation_target',
                  arguments: const {},
                );
                yield const AgentWireFinish(stopReason: StopReason.toolUse);
              } else if (calls == 2) {
                yield const AgentWireError('context window exceeded');
              } else {
                yield AgentWireTextDelta('batch $batch done');
                yield const AgentWireFinish(stopReason: StopReason.stop);
              }
            };
            final command = CreationCommand(
              instruction: 'batch $batch ${'z' * 80000}',
              fixedOperation: 'generation',
              describe: () => const {'target': 'fixture'},
              current: () => true,
              parameters: () => null,
              apply: (_) async => false,
              editPrompt: (_, _) async => false,
              generate: (_) async {
                submitted.add(batch);
                return const GenerationRunCompleted();
              },
            );
            await chat.sendCreation(command);
            final state = container.read(provider);
            expect(state.error, isEmpty);
            expect(
              (state.messages.last as AssistantMessage).text,
              'batch $batch done',
            );
            expect(
              state.messages.whereType<ToolResultMessage>().last.isError,
              isTrue,
            );
          }
          expect(submitted, [1, 2]);
        },
      );

      test('a length stop away from the window is not an overflow', () async {
        await seed();
        wireCompletion = (request) async* {
          requests.add(request);
          yield const AgentWireThinkingDelta('in progress');
          yield const AgentWireFinish(
            stopReason: StopReason.length,
            usage: low,
          );
        };
        await chat.send('finish');
        expect(requests, hasLength(1));
        expect(container.read(provider).error, contains('length'));
      });

      for (final result in [
        'success',
        'length',
        'overflow',
        'empty summary',
        'cancel',
      ]) {
        test('overflow after a tool: $result never replays the tool', () async {
          await seed();
          var summaries = 0;
          Future<void>? stopping;
          wireCompletion = (request) async* {
            if (request.tools.isEmpty) {
              summaries++;
              if (result == 'cancel') stopping = chat.abort();
              if (result == 'empty summary') {
                yield const AgentWireFinish(stopReason: StopReason.stop);
              } else {
                yield* Stream.fromIterable(summary);
              }
              return;
            }
            requests.add(request);
            if (requests.length == 1) {
              yield tool;
              yield const AgentWireFinish(
                stopReason: StopReason.toolUse,
                usage: low,
              );
            } else if (requests.length == 2 && result == 'length') {
              yield const AgentWireFinish(
                stopReason: StopReason.length,
                usage: Usage(input: 127500),
              );
            } else if (requests.length == 2 || result == 'overflow') {
              yield const AgentWireError('context window exceeded');
            } else {
              yield const AgentWireTextDelta('recovered');
              yield const AgentWireFinish(stopReason: StopReason.stop);
            }
          };
          await chat.send('read once');
          await stopping;
          final state = container.read(provider);
          final records = await _sessionRecords(
            sessionRepo,
            state.activeSessionId,
          );
          expect(records.whereType<ToolStartedRecord>(), hasLength(1));
          expect(summaries, 1);
          final continued = result != 'cancel' && result != 'empty summary';
          expect(requests, hasLength(continued ? 3 : 2));
          expect(
            (requests.last.messages.last as ToolResultMessage).toolCallId,
            'skill-1',
          );
          expect(state.status, AgentChatRunStatus.idle);
          expect(state.compacting, isFalse);
          expect(state.queuedMessages, isEmpty);
          expect(records.whereType<OperationFinishedRecord>(), hasLength(5));
          if (result == 'success' || result == 'length') {
            expect((state.messages.last as AssistantMessage).text, 'recovered');
            expect(state.error, isEmpty);
          } else if (result != 'cancel') {
            expect(state.error, contains('context window exceeded'));
          } else {
            expect(state.error, isEmpty);
            expect(
              records.whereType<OperationFinishedRecord>().map(
                (r) => r.outcome,
              ),
              contains(OperationOutcomeKind.aborted),
            );
          }
        });
      }
    });

    Future<void> seedCompactableSession(AgentChatNotifier notifier) async {
      await _selectChatModel(container);
      final longReply = List.filled(20000, 'word').join(' ');
      wireCompletion = (request) {
        requests.add(request);
        return Stream<AgentWireEvent>.fromIterable([
          AgentWireTextDelta(longReply),
          const AgentWireFinish(stopReason: StopReason.stop),
        ]);
      };
      await notifier.send('first');
      await notifier.send('second');
      requests.clear();
    }

    test('stopping a manual compaction during backoff ends it', () async {
      final notifier = container.read(provider.notifier);
      await seedCompactableSession(notifier);
      wireCompletion = (request) {
        requests.add(request);
        return Stream<AgentWireEvent>.value(_rejectedReasoning);
      };

      final rejection = await notifier.compactNow();
      expect(
        rejection,
        isA<AgentChatCompactionFailed>().having(
          (outcome) => outcome.message,
          'message',
          contains(_rejectedReasoning.message),
        ),
      );
      expect(requests, hasLength(1));
      requests.clear();

      final config = container.read(promptAssistantConfigProvider.notifier);
      await config.upsertProvider(
        ProviderPreset.deepseek.createConfig().copyWith(name: 'Billing'),
      );
      wireCompletion = (request) {
        requests.add(request);
        return Stream<AgentWireEvent>.value(
          agentWireErrorFrom(
            ProviderResponseError('Upstream timeout', null),
            request,
          ),
        );
      };
      Future<void>? stopping;
      String? retryError;
      final subscription = container.listen(provider, (_, next) {
        if (next.retryStatus case final status? when stopping == null) {
          retryError = status.errorMessage;
          stopping = Future<void>.microtask(notifier.abort);
        }
      });
      addTearDown(subscription.close);

      final outcome = await notifier.compactNow();
      await stopping;

      expect(stopping, isNotNull);
      expect(retryError, contains('provider=Billing'));
      expect(requests, hasLength(1));
      expect(outcome, isA<AgentChatCompactionCancelled>());
      final state = container.read(provider);
      expect(state.compacting, isFalse);
      expect(state.retryStatus, isNull);
      expect(state.error, isEmpty);
      expect(state.workPhase, AgentChatWorkPhase.idle);
    });

    test('a summary that returns after stopping is not written', () async {
      final notifier = container.read(provider.notifier);
      await seedCompactableSession(notifier);
      final contextBefore = container.read(provider).messages;
      Future<void>? stopping;
      wireCompletion = (request) {
        requests.add(request);
        stopping ??= notifier.abort();
        return Stream<AgentWireEvent>.fromIterable(const [
          AgentWireTextDelta('summary'),
          AgentWireFinish(stopReason: StopReason.stop),
        ]);
      };

      final outcome = await notifier.compactNow();
      await stopping;

      expect(requests, isNotEmpty);
      expect(outcome, isA<AgentChatCompactionCancelled>());
      final state = container.read(provider);
      expect(state.messages, contextBefore);
      final metadata = (await sessionRepo.list()).firstWhere(
        (item) => item.id == state.activeSessionId,
      );
      final entries = await (await sessionRepo.open(
        metadata,
      )).findEntriesOnBranch();
      expect(entries.whereType<CompactionEntry>(), isEmpty);
    });

    test('a manual context window unlocks an unplaceable model', () async {
      final notifier = container.read(provider.notifier);
      final configNotifier = container.read(
        promptAssistantConfigProvider.notifier,
      );
      await configNotifier.upsertProvider(
        const ProviderConfig(
          id: 'relay',
          name: 'Relay station',
          protocol: ProviderProtocol.openaiChatCompletions,
          baseUrl: 'https://api.my-relay.test/v1',
        ),
      );
      await configNotifier.upsertModel(
        const ModelConfig(
          providerId: 'relay',
          name: 'private-v9',
          displayName: 'Private v9',
          forTask: AssistantTaskType.chat,
        ),
      );
      final settings = container.read(agentSettingsProvider.notifier);
      await settings.setModelReference(
        const AgentModelReference(providerId: 'relay', model: 'private-v9'),
      );
      await _waitForChatRoute(container);

      // Neither the host nor the model name is in the catalog, so nothing can
      // infer a window and compaction has to refuse.
      expect(container.read(provider).contextUsage.available, isFalse);
      final refused = await notifier.compactNow();
      expect(
        (refused as AgentChatCompactionSkipped).reason,
        AgentChatCompactionSkipReason.unavailable,
      );

      await settings.setContextWindowOverride(
        providerId: 'relay',
        model: 'private-v9',
        window: 64000,
      );
      await waitForProviderState<AgentChatState>(
        container,
        provider,
        (state) => state.contextUsage.contextWindow == 64000,
        '手动设置的上下文窗口未生效',
      );

      final usage = container.read(provider).contextUsage;
      expect(usage.contextWindow, 64000);
      expect(usage.available, isTrue);
    });

    test('切换操作目标时共用当前会话、列表和未发草稿', () async {
      final chat = container.read(provider.notifier);
      final firstSession = container.read(provider).activeSessionId;
      chat.setComposerText('如何配对电脑');
      await chat.newSession();
      final current = container.read(provider);
      chat.setComposerText('雪夜街灯');

      for (final target in [null, 'generation', 'artwork:A', 'artwork:B']) {
        expect(await chat.activateTarget(target), isTrue);
        final state = container.read(provider);
        expect(chat.activeTarget, target);
        expect(state.activeSessionId, current.activeSessionId);
        expect(state.sessions, current.sessions);
        expect(state.composerText, '雪夜街灯');
      }
      await chat.switchSession(firstSession);
      expect(chat.activeTarget, 'artwork:B');
      expect(container.read(provider).composerText, '如何配对电脑');
      await chat.switchSession(current.activeSessionId);
      expect(chat.activeTarget, 'artwork:B');
      expect(container.read(provider).composerText, '雪夜街灯');
      expect(requests, isEmpty);
    });

    test('serializes concurrent session creation', () async {
      final notifier = container.read(provider.notifier);
      final before = container.read(provider).sessions.length;

      await Future.wait([notifier.newSession(), notifier.newSession()]);

      expect(container.read(provider).sessions.length, before + 1);
      expect(container.read(provider).sessionTransitioning, isFalse);
    });

    test('删除当前会话优先打开剩余会话，仅在清空时新建', () async {
      final notifier = container.read(provider.notifier);
      final remainingId = container.read(provider).activeSessionId;
      await notifier.newSession();
      final deletedId = container.read(provider).activeSessionId;

      await notifier.deleteSession(deletedId);
      expect(container.read(provider).activeSessionId, remainingId);
      expect((await sessionRepo.list()).single.id, remainingId);

      await notifier.deleteSession(remainingId);
      final state = container.read(provider);
      expect(state.activeSessionId, isNot(remainingId));
      final metadata = (await sessionRepo.list()).single;
      expect(metadata.id, state.activeSessionId);
      final file = File(
        '${tempDir.path}${Platform.pathSeparator}agent_chat'
        '${Platform.pathSeparator}sessions${Platform.pathSeparator}'
        '${metadata.id}.jsonl',
      );
      expect(await file.readAsLines(), isNotEmpty);
      expect((await file.readAsLines()).first, contains('"op":"header"'));
    });
  });
}

Future<void> _waitForChatRoute(
  ProviderContainer container, {
  bool ready = true,
}) => waitForProviderState<AgentChatState>(
  container,
  agentChatNotifierProvider,
  (state) => state.routeReady == ready,
  ready ? '对话模型未就绪' : '已停用的模型仍可用于对话',
);

Future<void> _selectChatModel(ProviderContainer container) async {
  final configNotifier = container.read(promptAssistantConfigProvider.notifier);
  await configNotifier.upsertProvider(ProviderPreset.deepseek.createConfig());
  await configNotifier.upsertModel(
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
  await _waitForChatRoute(container);
}

Future<List<LaneRecord>> _sessionRecords(
  JsonlSessionRepo repo,
  String sessionId,
) async {
  final metadata = (await repo.list()).firstWhere(
    (item) => item.id == sessionId,
  );
  return (await repo.open(metadata)).findRecords();
}

Future<void> _writeProjectSkill(Directory project, String name) async {
  final skillDirectory = Directory(
    '${project.path}${Platform.pathSeparator}.pi'
    '${Platform.pathSeparator}skills${Platform.pathSeparator}$name',
  );
  await skillDirectory.create(recursive: true);
  await File(
    '${skillDirectory.path}${Platform.pathSeparator}SKILL.md',
  ).writeAsString('''---
name: $name
description: $name description
---
$name instructions.
''');
}

class _MemorySecureStorage extends SecureStorageService {
  final _values = <String, String>{};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }

  @override
  Future<String?> getAgentWebAccessExaApiKey() async => null;
}

Stream<AgentWireEvent> _scriptMemory(
  List<AgentChatRequest> requests,
  AgentChatRequest request,
  String name,
  Map<String, dynamic> args,
) async* {
  requests.add(request);
  if (requests.length == 1) {
    yield AgentWireToolCallDone(id: 'memory-1', name: name, arguments: args);
    yield const AgentWireFinish(stopReason: StopReason.toolUse);
  } else {
    yield const AgentWireTextDelta('Done');
    yield const AgentWireFinish(stopReason: StopReason.stop);
  }
}

Map<String, dynamic> _lastMemoryResult(AgentChatRequest request) {
  final result = request.messages.whereType<ToolResultMessage>().last;
  // 权限拒绝沿用聊天工具门现有的文本回执。
  return result.text.startsWith('{')
      ? jsonDecode(result.text) as Map<String, dynamic>
      : {'ok': !result.isError, 'message': result.text};
}

class _RecoverableSupportPath extends PathProviderPlatform {
  String? path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _MemoryTestComputer extends ReferenceWorkflowComputer
    with FixtureComputerConnection {
  _MemoryTestComputer(super.ref);

  @override
  Map<String, String> get canvasChoices => {
    'dasiwa-moss-twilightkiss': 'Dasiwa',
    'illustrious': 'Illustrious',
  };
}

class _MemoryHistoryBox extends GenerationHistoryBoxStorage {
  final _entries = <String, Object?>{};

  @override
  bool get isOpen => true;

  @override
  Future<Object?> read(String key) async => _entries[key];

  @override
  List<String> keysWithPrefix(String prefix) =>
      _entries.keys.where((key) => key.startsWith(prefix)).toList();

  @override
  Future<void> putAll(Map<String, Object?> entries) async =>
      _entries.addAll(entries);
}

AssistantMessage _assistant(Usage usage) {
  return AssistantMessage(
    content: const [AssistantTextContent('done')],
    stopReason: StopReason.stop,
    usage: usage,
    provider: 'test',
    model: 'test',
  );
}

Future<void> _waitForSkill(
  ProviderContainer container,
  NotifierProvider<AgentChatNotifier, AgentChatState> provider,
  String name,
) => waitForProviderState<AgentChatState>(
  container,
  provider,
  (state) => state.skills.any((skill) => skill.name == name),
  'AgentChatNotifier did not inject enabled Skill $name',
);

class _MemoryLocalStorage extends LocalStorageService {
  final Map<String, Object?> _values = {};
  Future<void> Function()? beforeConfigWrite;

  @override
  T? getSetting<T>(String key, {T? defaultValue}) {
    final value = _values[key];
    return value == null ? defaultValue : value as T;
  }

  @override
  Future<void> setSetting<T>(String key, T value) async {
    if (key == StorageKeys.promptAssistantConfigJson) {
      await beforeConfigWrite?.call();
    }
    _values[key] = value;
  }
}
