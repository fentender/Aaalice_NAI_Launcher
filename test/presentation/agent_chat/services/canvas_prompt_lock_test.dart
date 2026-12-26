import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/infrastructure/storage/local_storage_service.dart';
import 'package:nai_launcher/features/agent/agent/agent_types.dart';
import 'package:nai_launcher/features/creation/agent_chat/services/creation_command.dart';
import 'package:nai_launcher/features/prompt/agent_chat/services/prompt_toolbox.dart';
import 'package:nai_launcher/features/creation/application/canvas_prompt_state.dart';
import 'package:nai_launcher/features/generation/services/generation_prompt_transfer_service.dart';
import 'package:nai_launcher/features/artwork/screens/generation/studio_editor.dart';
import 'package:nai_launcher/features/prompt/domain/studio_draft.dart';
import 'package:nai_launcher/features/prompt/application/studio_library.dart';
import 'package:nai_launcher/features/generation/data/models/image/image_params.dart';
import 'package:nai_launcher/features/generation/providers/generation/generation_params_notifier.dart';
import 'package:nai_launcher/features/generation/providers/generation/local_generation_controller.dart';
import 'package:nai_launcher/features/prompt/providers/fixed_tags_provider.dart';
import 'package:nai_launcher/features/prompt/screens/generation/widgets/prompt_input_controller.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';

import '../../../helpers/memory_local_storage.dart';

final _refProvider = Provider<Ref>((ref) => ref);

String _resultText(AgentToolResult result) => result.content
    .whereType<ToolResultTextContent>()
    .map((content) => content.text)
    .join();

class _InMemoryGenerationParamsNotifier extends GenerationParamsNotifier {
  _InMemoryGenerationParamsNotifier([
    this._initial = const ImageParams(prompt: '', negativePrompt: ''),
  ]);

  final ImageParams _initial;

  @override
  ImageParams build() => _initial;
}

class _FakeLocalGenerationController extends LocalGenerationController {
  _FakeLocalGenerationController(super.ref);

  @override
  Future<void> persistCanvasSelection(String selection) async {}

  void switchModel(String next) => unawaited(canvas.selectCanvas(next));
}

class _FixedModelCanvasPromptNotifier extends CanvasPromptNotifier {
  String? fakeModel = 'model-a';

  @override
  String? currentModelKey() => fakeModel;
}

void main() {
  ProviderContainer makeContainer({
    String prompt = '1girl, red hair, smiling',
    String negative = 'bad hands, blurry',
    Set<String> pinned = const {},
    _FixedModelCanvasPromptNotifier Function()? canvasNotifier,
  }) {
    final storage = MemoryLocalStorage();
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(storage),
        generationParamsNotifierProvider.overrideWith(
          () => _InMemoryGenerationParamsNotifier(
            ImageParams(prompt: prompt, negativePrompt: negative),
          ),
        ),
        localGenerationProvider.overrideWith(
          _FakeLocalGenerationController.new,
        ),
        if (canvasNotifier != null)
          canvasPromptProvider.overrideWith(canvasNotifier),
      ],
    );
    final computer =
        container.read(localGenerationProvider)
            as _FakeLocalGenerationController;
    computer.switchModel('model-a');
    for (final term in pinned) {
      computer.canvas.toggleTerm(term);
    }
    return container;
  }

  test('图库主动替换不被错误括号锁死，真正的单词锁与置顶词仍保留', () {
    final container = makeContainer(
      prompt: 'old, {{sky}}, tree',
      negative: 'dust, {{{extra_finger}}],',
      pinned: {'tree'},
    );
    addTearDown(container.dispose);
    final owner = container.read(canvasPromptProvider.notifier);
    final draft = owner.document;
    owner.commit(draft.toggle(draft.words[1]));
    expect(owner.applyAgentEdit(negative: 'clean').ok, isFalse);
    container
        .read(generationPromptTransferServiceProvider)
        .replaceImagePrompts(
          positive: 'rain, sky, tree',
          negative: 'clean',
          resolved: true,
        );
    expect(
      owner.document.words.map((w) => w.span.raw),
      unorderedEquals(['rain', '{{sky}}', 'tree', 'clean']),
    );
    expect(owner.document.fields[1], 'clean');
    expect(
      owner.document.locked(
        owner.document.words.singleWhere((w) => w.label == 'sky'),
      ),
      isTrue,
    );
    expect(owner.applyAgentEdit(positive: 'rain, tree').ok, isFalse);
  });

  test('发送到画板保留锁定组原词，跳过来源图同组新词，其他词仍可替换', () {
    final c = makeContainer(prompt: 'red hair, snow');
    addTearDown(c.dispose);
    final owner = c.read(canvasPromptProvider.notifier);
    final d = owner.document;
    owner.commit(d.toggleGroup(0, d.group(d.words.first)));
    c
        .read(generationPromptTransferServiceProvider)
        .replaceImagePrompts(
          positive: 'blue hair, forest',
          negative: 'dust',
          resolved: true,
        );
    expect(
      owner.document.words.map((w) => w.label),
      unorderedEquals(['red hair', 'forest', 'dust']),
    );
    expect(owner.lockedSummary().positive, ['red hair']);
  });

  AgentTool toolNamed(ProviderContainer container, String name) =>
      PromptToolbox(
        container.read(_refProvider),
      ).tools().firstWhere((t) => t.name == name);

  test(
    'set_positive_prompt / set_negative_prompt enforce locked terms across modes',
    () async {
      final container = makeContainer();
      addTearDown(container.dispose);

      // Lock "red hair" (positive) and "bad hands" (negative)
      final notifier = container.read(canvasPromptProvider.notifier);
      var draft = notifier.currentSnapshot().draft;
      final redHair = draft.words.firstWhere((w) => w.label == 'red hair');
      final badHands = draft.words.firstWhere((w) => w.label == 'bad hands');
      draft = draft.toggle(redHair).toggle(badHands);
      notifier.commit(draft);

      // get_prompt_state always exposes locked_terms by side
      final stateResult = await toolNamed(
        container,
        'get_prompt_state',
      ).execute('state', const {});
      final stateJson = jsonDecode(_resultText(stateResult)) as Map;
      expect(stateJson['locked_terms'], ['red hair', 'bad hands']);
      expect(stateJson['locked_positive_terms'], ['red hair']);
      expect(stateJson['locked_negative_terms'], ['bad hands']);

      // replace dropping locked positive term -> rejected with details
      final badReplace = await toolNamed(
        container,
        'set_positive_prompt',
      ).execute('r1', const {'text': '1boy, blue hair', 'mode': 'replace'});
      expect(badReplace.isError, isTrue);
      final badPayload = badReplace.details as Map<String, dynamic>;
      expect(badPayload['code'], 'locked_terms_violation');
      expect(badPayload['locked_terms'], contains('red hair'));
      expect(badPayload['removed_locked_terms'], contains('red hair'));
      expect(badPayload['message'], contains('red hair'));
      expect(
        container.read(generationParamsNotifierProvider).prompt,
        '1girl, red hair, smiling',
      );

      // negative replace dropping locked negative term -> rejected
      final badNeg = await toolNamed(
        container,
        'set_negative_prompt',
      ).execute('n1', const {'text': 'lowres', 'mode': 'replace'});
      expect(badNeg.isError, isTrue);
      expect(badNeg.details['code'], 'locked_terms_violation');
      expect(badNeg.details['locked_terms'], contains('bad hands'));
      expect(
        container.read(generationParamsNotifierProvider).negativePrompt,
        'bad hands, blurry',
      );

      // append preserves lock and succeeds
      final appended = await toolNamed(
        container,
        'set_positive_prompt',
      ).execute('a1', const {'text': 'sunset', 'mode': 'append'});
      expect(appended.isError, isFalse);
      expect(
        container.read(generationParamsNotifierProvider).prompt,
        '1girl, red hair, smiling, sunset',
      );
      expect(notifier.lockedSummary().positive, ['red hair']);

      // prepend preserves lock and succeeds
      final prepended = await toolNamed(
        container,
        'set_positive_prompt',
      ).execute('p1', const {'text': 'outdoor', 'mode': 'prepend'});
      expect(prepended.isError, isFalse);
      expect(
        container.read(generationParamsNotifierProvider).prompt,
        'outdoor, 1girl, red hair, smiling, sunset',
      );
      expect(notifier.lockedSummary().positive, ['red hair']);

      // replace preserving locked term verbatim while editing others -> succeeds
      final okReplace = await toolNamed(container, 'set_positive_prompt')
          .execute('r2', const {
            'text': '1boy, red hair, laughing',
            'mode': 'replace',
          });
      expect(okReplace.isError, isFalse);
      expect(
        container.read(generationParamsNotifierProvider).prompt,
        '1boy, red hair, laughing',
      );
      expect(notifier.lockedSummary().positive, ['red hair']);

      // Manual unlock allows subsequent removal
      var unlocked = notifier.currentSnapshot().draft;
      final lockedWord = unlocked.words.firstWhere(
        (w) => w.label == 'red hair',
      );
      unlocked = unlocked.toggle(lockedWord);
      notifier.commit(unlocked);
      final removedAfterUnlock = await toolNamed(
        container,
        'set_positive_prompt',
      ).execute('r3', const {'text': '1boy, laughing', 'mode': 'replace'});
      expect(removedAfterUnlock.isError, isFalse);
      expect(
        container.read(generationParamsNotifierProvider).prompt,
        '1boy, laughing',
      );
    },
  );

  test(
    'locked groups block append into locked group and report locked_groups',
    () async {
      final container = makeContainer(
        prompt: 'street, black coat',
        negative: '',
      );
      addTearDown(container.dispose);

      final library = StudioLibrary(StudioLibrary.template, const [
        StudioGroup('outfit', '服装', [
          StudioSectionTerms('上衣', ['black coat', 'red dress']),
        ]),
        StudioGroup('scene', '场景', [
          StudioSectionTerms('街景', ['street', 'snow']),
        ]),
      ]);
      final notifier = container.read(canvasPromptProvider.notifier);
      final draft = notifier
          .currentSnapshot()
          .draft
          .useLibrary(library)
          .toggleGroup(0, 0);
      notifier.commit(draft);

      // Appending a term classified into the locked outfit group is rejected
      final blocked = await toolNamed(
        container,
        'set_positive_prompt',
      ).execute('g1', const {'text': 'red dress', 'mode': 'append'});
      expect(blocked.isError, isTrue);
      expect(blocked.details['code'], 'locked_terms_violation');
      expect(blocked.details['locked_groups'], isNotEmpty);
      expect(
        container.read(generationParamsNotifierProvider).prompt,
        'street, black coat',
      );

      // Appending a term into an unlocked scene group succeeds
      final allowed = await toolNamed(
        container,
        'set_positive_prompt',
      ).execute('g2', const {'text': 'snow', 'mode': 'append'});
      expect(allowed.isError, isFalse);
      expect(
        container.read(generationParamsNotifierProvider).prompt,
        'street, black coat, snow',
      );
    },
  );

  test(
    'locks persist across model switches and reject external overwrites',
    () async {
      final notifierInstance = _FixedModelCanvasPromptNotifier();
      final container = makeContainer(
        prompt: '1girl, blue eyes',
        negative: 'lowres',
        canvasNotifier: () => notifierInstance,
      );
      addTearDown(container.dispose);

      final notifier = container.read(canvasPromptProvider.notifier);
      final initial = notifier.currentSnapshot().draft;
      final blueEyes = initial.words.firstWhere((w) => w.label == 'blue eyes');
      notifier.commit(initial.toggle(blueEyes));

      // Switch model (model-a -> model-b)
      notifierInstance.fakeModel = 'model-b';
      (container.read(localGenerationProvider)
              as _FakeLocalGenerationController)
          .switchModel('model-b');
      final afterSwitch = notifier.currentSnapshot();
      expect(afterSwitch.model, 'model-b');
      expect(notifier.lockedSummary().positive, ['blue eyes']);

      // Agent deletion after model switch is still rejected
      final rejected = await toolNamed(
        container,
        'set_positive_prompt',
      ).execute('m1', const {'text': '1girl, green eyes', 'mode': 'replace'});
      expect(rejected.isError, isTrue);
      expect(rejected.details['code'], 'locked_terms_violation');
      expect(rejected.details['locked_terms'], ['blue eyes']);
      expect(
        container.read(generationParamsNotifierProvider).prompt,
        '1girl, blue eyes',
      );

      // Direct external update dropping locked word is reverted
      container
          .read(generationParamsNotifierProvider.notifier)
          .updatePrompt('1boy, no eyes');
      await Future<void>.delayed(Duration.zero);
      expect(
        container.read(generationParamsNotifierProvider).prompt,
        '1girl, blue eyes',
      );
      expect(notifier.lockedSummary().positive, ['blue eyes']);
    },
  );

  test('model pinned and fixed terms are reported and protected', () async {
    final container = makeContainer(
      prompt: 'masterpiece, 1girl',
      negative: '',
      pinned: const {'masterpiece'},
    );
    addTearDown(container.dispose);

    final stateResult = await toolNamed(
      container,
      'get_prompt_state',
    ).execute('s', const {});
    expect(stateResult.details['locked_terms'], ['masterpiece']);
    expect(stateResult.details['locked_positive_terms'], ['masterpiece']);

    final rejected = await toolNamed(
      container,
      'set_positive_prompt',
    ).execute('rm', const {'text': '1girl', 'mode': 'replace'});
    expect(rejected.isError, isTrue);
    expect(rejected.details['code'], 'locked_terms_violation');
    expect(rejected.details['locked_terms'], ['masterpiece']);
    expect(
      container.read(generationParamsNotifierProvider).prompt,
      'masterpiece, 1girl',
    );
  });

  test(
    'set_creation_prompt returns locked_terms_violation for canvas and artwork paths',
    () async {
      // Canvas path via CanvasPromptNotifier
      final container = makeContainer(
        prompt: '1girl, red hair',
        negative: 'bad hands, blurry',
      );
      addTearDown(container.dispose);
      final notifier = container.read(canvasPromptProvider.notifier);
      var draft = notifier.currentSnapshot().draft;
      draft = draft
          .toggle(draft.words.firstWhere((w) => w.label == 'red hair'))
          .toggle(draft.words.firstWhere((w) => w.label == 'bad hands'));
      notifier.commit(draft);

      final canvasCmd = CreationCommand(
        instruction: 'change prompt',
        describe: () {
          final locked = notifier.lockedSummary();
          return {
            'target': 'canvas',
            'locked_terms': locked.all,
            'locked_positive_terms': locked.positive,
            'locked_negative_terms': locked.negative,
          };
        },
        current: () => true,
        parameters: () => null,
        apply: (_) async => false,
        editPrompt: (pos, neg) async {
          final applied = notifier.applyAgentEdit(positive: pos, negative: neg);
          if (!applied.ok) throw LockedTermsException(applied.violation!);
          return true;
        },
        generate: (_) => throw UnimplementedError(),
      );
      final setPromptTool = canvasCmd.tools().firstWhere(
        (t) => t.name == 'set_creation_prompt',
      );
      final denied = await setPromptTool.execute('c1', const {
        'positive': '1boy',
        'negative': 'lowres',
      });
      expect(denied.isError, isTrue);
      expect(denied.details['code'], 'locked_terms_violation');
      expect(
        denied.details['removed_locked_terms'],
        containsAll(['red hair', 'bad hands']),
      );
      expect(
        container.read(generationParamsNotifierProvider).prompt,
        '1girl, red hair',
      );
      expect(
        container.read(generationParamsNotifierProvider).negativePrompt,
        'bad hands, blurry',
      );

      // Artwork path via StudioDraft.checkPromptsEdit + fixedTerms
      final artworkDraft = StudioDraft(['quality, 1girl, silver hair', 'ugly']);
      final lockedArtwork = artworkDraft.toggle(
        artworkDraft.words.firstWhere((w) => w.label == 'silver hair'),
      );
      final artworkCmd = CreationCommand(
        instruction: 'edit artwork',
        describe: () => const {'image': 'img-1'},
        current: () => true,
        parameters: () => null,
        apply: (_) async => false,
        editPrompt: (pos, neg) async {
          final check = lockedArtwork.checkPromptsEdit(
            positive: pos,
            negative: neg,
            fixedTerms: (i) => i == 0 ? const {'quality'} : const {},
            protectIncomplete: true,
          );
          if (check.violation != null) {
            throw LockedTermsException(check.violation!);
          }
          return true;
        },
        generate: (_) => throw UnimplementedError(),
      );
      final artworkTool = artworkCmd.tools().firstWhere(
        (t) => t.name == 'set_creation_prompt',
      );
      final artworkDenied = await artworkTool.execute('a1', const {
        'positive': '1boy',
      });
      expect(artworkDenied.isError, isTrue);
      expect(artworkDenied.details['code'], 'locked_terms_violation');
      expect(
        artworkDenied.details['removed_locked_terms'],
        containsAll(['quality', 'silver hair']),
      );
    },
  );

  testWidgets('locks survive StudioEditor.canvas unmount/dispose and remount', (
    tester,
  ) async {
    final storage = MemoryLocalStorage();
    final input = PromptInputController(
      prompt: '1girl, red hair',
      negativePrompt: '',
    );
    addTearDown(input.dispose);
    final library = StudioLibrary(StudioLibrary.template, const [
      StudioGroup('appearance', '外观', [
        StudioSectionTerms('人物', ['1girl', 'red hair']),
      ]),
    ]);
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(storage),
        generationParamsNotifierProvider.overrideWith(
          () => _InMemoryGenerationParamsNotifier(
            const ImageParams(prompt: '1girl, red hair', negativePrompt: ''),
          ),
        ),
        localGenerationProvider.overrideWith(
          _FakeLocalGenerationController.new,
        ),
        fixedTagsNotifierProvider.overrideWith(FixedTagsNotifier.new),
        studioLibraryProvider.overrideWith((_, _) async => library),
      ],
    );
    addTearDown(container.dispose);
    final computer =
        container.read(localGenerationProvider)
            as _FakeLocalGenerationController;
    computer.switchModel('model-a');

    Widget host(bool mounted) => UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: mounted
              ? StudioEditor.canvas(
                  openChat: () {},
                  canvas: (
                    visible: true,
                    keyboardVisible: false,
                    input: input,
                    close: () {},
                    wrapTitle: (child) => child,
                    workspace: (panel) => panel ?? const SizedBox.shrink(),
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ),
    );

    await tester.pumpWidget(host(true));
    await tester.pump();

    // Lock "red hair" in shared state (same operation as StudioEditor toggle)
    final notifier = container.read(canvasPromptProvider.notifier);
    final current = notifier.currentSnapshot().draft;
    final redHair = current.words.firstWhere((w) => w.label == 'red hair');
    notifier.commit(current.toggle(redHair));
    await tester.pump();

    // Unmount / dispose StudioEditor.canvas completely
    await tester.pumpWidget(host(false));
    await tester.pump();
    expect(find.byType(StudioEditor), findsNothing);

    // Lock MUST still be active and enforced by PromptToolbox
    expect(notifier.lockedSummary().positive, ['red hair']);
    final rejected = await toolNamed(
      container,
      'set_positive_prompt',
    ).execute('after-dispose', const {'text': '1boy', 'mode': 'replace'});
    expect(rejected.isError, isTrue);
    expect(rejected.details['code'], 'locked_terms_violation');
    expect(rejected.details['locked_terms'], ['red hair']);

    // Remount StudioEditor.canvas -> lock & prompt remain intact in UI
    await tester.pumpWidget(host(true));
    await tester.pumpAndSettle();
    expect(notifier.lockedSummary().positive, ['red hair']);
    expect(
      container.read(generationParamsNotifierProvider).prompt,
      '1girl, red hair',
    );
    final lockIcons = find.byIcon(Icons.lock_outline);
    if (lockIcons.evaluate().isEmpty) {
      await tester.tap(find.text('外观').first);
      await tester.pumpAndSettle();
    }
    expect(lockIcons, findsWidgets);
    notifier.editText(positive: 'red hair, {{{extra_finger}}],');
    await tester.pumpAndSettle();
    final warning = find.byIcon(Icons.warning_amber_rounded);
    expect(warning, findsOneWidget);
    await tester.ensureVisible(warning);
    await tester.tap(warning);
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(notifier.document.fields.first, 'red hair, {{{extra_finger}}],');
    await tester.tap(warning);
    await tester.pumpAndSettle();
    await tester.tap(find.text('修复括号'));
    await tester.pumpAndSettle();
    expect(notifier.document.fields.first, 'red hair, {{{extra_finger}}},');
    expect(notifier.lockedSummary().positive, ['red hair']);
    expect(warning, findsNothing);
    notifier.editText(positive: 'red hair, bad], cloud');
    await tester.pumpAndSettle();
    await tester.ensureVisible(warning);
    await tester.tap(warning);
    await tester.pumpAndSettle();
    expect(find.text('修复括号'), findsNothing);
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(notifier.document.fields.first, 'red hair, cloud');
    expect(notifier.lockedSummary().positive, ['red hair']);
  });
}
