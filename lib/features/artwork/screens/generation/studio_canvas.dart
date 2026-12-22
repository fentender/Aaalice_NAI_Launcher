part of 'studio_editor.dart';

/// 画布持有工作区生命周期，提示词面板和快捷随机共用同一个编辑器。
typedef CanvasPrompts = ({
  bool visible,
  bool keyboardVisible,
  PromptInputController input,
  VoidCallback close,
  Widget Function(Widget child) wrapTitle,
  Widget Function(Widget? panel, VoidCallback shuffle) workspace,
});

class _CanvasPromptState {
  CanvasPromptBinding? binding;
  List<String>? published;
  List<String> characters = const [];
  String? model;
  bool visible = false;
  bool shuffling = false;
}

extension _CanvasEditing on _StudioEditorState {
  Set<String> canvasTerms(int index) {
    if (index > 1) return const {};
    final pc = ref.read(localGenerationProvider);
    final fixed = CanvasPresets(
      ref.read(studioShelfProvider),
      ref.read(fixedTagsNotifierProvider).entries,
      modelKey,
    );
    return {
      ...StudioSelection.keys(fixed.expand('', index)),
      if (index == 0 && pc.usesComputer)
        ...pc.pinnedTerms.map(PromptAudit.normalize),
    };
  }

  // 外部工具与导入仍更新生成参数。只合并实际变动的字段，保留编辑器内未参与生成的词。
  void readCanvas() {
    final params = ref.read(generationParamsNotifierProvider);
    final people = ref.read(characterPromptNotifierProvider).characters;
    final ids = people.map((c) => c.id).toList();
    final values = [
      params.prompt,
      params.negativePrompt,
      for (final c in people) ...[c.prompt, c.negativePrompt],
    ];
    var previous = canvasState.published;
    final model = modelKey;
    if (previous == null || canvasState.model != model) {
      releaseEditor();
      resetPanel();
      field = 0;
      canvasState.model = model;
      canvasState.characters = ids;
      original = doc = StudioDraft(
        values,
        libraryId: previous == null ? null : doc.libraryId,
      );
      canvasState.published = values;
      attachEditor();
      return;
    }
    final oldIds = canvasState.characters;
    if (!listEquals(ids, oldIds)) {
      final moved = <int, int>{0: 0, 1: 1};
      for (final (index, id) in oldIds.indexed) {
        final at = ids.indexOf(id);
        if (at < 0) continue;
        moved[2 + index * 2] = 2 + at * 2;
        moved[3 + index * 2] = 3 + at * 2;
      }
      final raw = [...values];
      final published = [...values];
      for (final entry in moved.entries) {
        raw[entry.value] = doc.fields[entry.key];
        published[entry.value] = previous[entry.key];
      }
      doc = doc.remapFields(raw, moved);
      beforeRandom = afterRandom = null;
      selectedWords.clear();
      canvasState.characters = ids;
      previous = canvasState.published = published;
    }
    if (listEquals(previous, values)) return;
    for (var index = 0; index < values.length; index++) {
      if (previous[index] == values[index]) continue;
      final valuesNow = [...doc.fields]..[index] = values[index];
      doc =
          doc.replaceField(index, values[index]) ?? doc.copy(fields: valuesNow);
      if (field == index && session != null) {
        session!.controller.removeListener(changed);
        session!.controller.text = values[index];
        session!.controller.addListener(changed);
      }
    }
    canvasState.published = values;
    editingWord = null;
    beforeRandom = afterRandom = null;
    selectedWords.clear();
  }

  void writeCanvas() {
    final previous = canvasState.published!;
    final next = doc.presetFields;
    final notifier = ref.read(generationParamsNotifierProvider.notifier);
    if (previous[0] != next[0]) notifier.updatePrompt(next[0]);
    if (previous[1] != next[1]) notifier.updateNegativePrompt(next[1]);
    final people = ref.read(characterPromptNotifierProvider).characters;
    for (final (i, character) in people.indexed) {
      final start = 2 + i * 2;
      if (previous[start] == next[start] &&
          previous[start + 1] == next[start + 1]) {
        continue;
      }
      ref
          .read(characterPromptNotifierProvider.notifier)
          .updateCharacter(
            character.copyWith(
              prompt: next[start],
              negativePrompt: next[start + 1],
            ),
          );
    }
    canvasState.published = next;
  }

  Future<void> shuffleCanvas() async {
    if (canvasState.shuffling || loadingLibrary) return;
    canvasState.shuffling = true;
    try {
      readCanvas();
      if (library == null) await loadLibrary(doc.libraryId);
      if (!mounted) return;
      if (library == null) {
        AppToast.warning(context, context.l10n.studioPicker_failed);
        return;
      }
      await randomize();
    } finally {
      canvasState.shuffling = false;
    }
  }

  List<String> lockedCanvasTerms() => [
    for (final w in doc.words)
      if (w.field < 2 && isProtected(w)) w.span.raw,
  ];

  bool editCanvasPrompt(String? positive, String? negative) {
    if (!mounted || !flush()) return false;
    readCanvas();
    var next = doc.replaceField(0, positive ?? doc.fields.first);
    if (negative != null) next = next?.replaceField(1, negative);
    return update(next);
  }

  Future<void> savePromptScheme() async {
    if (!flush()) return;
    final current = ref.read(generationParamsNotifierProvider);
    final computer = ref.read(localGenerationProvider);
    final local = isCanvas && computer.usesComputer;
    final fields = doc.effectiveFields;
    final novel = !isCanvas
        ? work.version(doc, computer, candidate: binding).novel
        : local
        ? null
        : ref
              .read(imageGenerationNotifierProvider.notifier)
              .previewPrompt(current);
    final localText = local
        ? computer.canvasPrompts(current, withCharacters: false)
        : null;
    final characters = <CharacterPromptInfo>[];
    if (novel != null) {
      for (final c in novel.characters) {
        characters.add(
          CharacterPromptInfo(
            prompt: c.prompt,
            negativePrompt: c.negativePrompt,
            position: c.position,
            centerX: c.positionX,
            centerY: c.positionY,
          ),
        );
      }
    } else if (local && computer.includeCharacters) {
      final resolved =
          ref.read(resolvedCanvasPromptProvider) ==
          ResolvedCanvasPrompt.textOf(current);
      final aliases = ref.read(aliasResolverServiceProvider.notifier);
      String resolve(String text) =>
          resolved ? text : aliases.resolveAliases(text);
      for (final (index, c)
          in ref.read(characterPromptNotifierProvider).characters.indexed) {
        if (!c.enabled) continue;
        final field = 2 + index * 2;
        characters.add(
          CharacterPromptInfo(
            prompt: resolve(fields[field]),
            negativePrompt: resolve(fields[field + 1]),
            position: c.customPosition?.toNaiString(),
            centerX: c.customPosition?.column,
            centerY: c.customPosition?.row,
          ),
        );
      }
    } else if (!isCanvas) {
      final positions =
          work.metadata?.characterInfos ?? const <CharacterPromptInfo>[];
      final recordedFields = work.record.fields;
      for (var i = 2; i < fields.length; i += 2) {
        // 角色数改变时，只给能唯一对应到原词对的角色补回位置。
        final originalIndex = fields.length == recordedFields.length
            ? i ~/ 2 - 1
            : [
                for (var j = 2; j < recordedFields.length; j += 2)
                  if (fields[i] == recordedFields[j] &&
                      fields[i + 1] == recordedFields[j + 1])
                    j ~/ 2 - 1,
              ].singleOrNull;
        final info = originalIndex == null
            ? null
            : positions.elementAtOrNull(originalIndex);
        characters.add(
          CharacterPromptInfo(
            prompt: fields[i],
            negativePrompt: fields[i + 1],
            position: info?.position,
            centerX: info?.centerX,
            centerY: info?.centerY,
          ),
        );
      }
    }
    final draft = doc.copy(
      fields: [
        novel?.prompt ?? localText?.positive ?? fields[0],
        novel?.negativePrompt ?? localText?.negative ?? fields[1],
        for (final c in characters) ...[c.prompt, c.negativePrompt ?? ''],
      ],
      links: const {},
    );
    if (draft.fields.every((field) => field.trim().isEmpty)) {
      AppToast.info(context, context.l10n.scheme_noPrompt);
      return;
    }
    final record = novel != null
        ? NaiImageMetadata(
            model: novel.model,
            width: novel.width,
            height: novel.height,
            steps: novel.steps,
            scale: novel.scale,
            cfgRescale: novel.cfgRescale,
            sampler: novel.effectiveSampler,
            noiseSchedule: novel.noiseSchedule,
            seed: novel.seed,
          )
        : null;
    await saveAsScheme(
      context,
      PromptSchemeSource(
        draft: draft,
        record: record,
        workflow:
            local &&
                computer.canvasOperation(
                      ref.read(imageWorkflowControllerProvider),
                      current,
                    ) ==
                    'txt2img'
            ? computer.canvasTextParameters
            : null,
        characters: characters,
        useCoords:
            novel?.useCoords ??
            (isCanvas
                ? !ref.read(characterPromptNotifierProvider).globalAiChoice
                : work.metadata?.characterUseCoords ?? false),
      ),
    );
  }

  Widget buildCanvas(CanvasPrompts canvas) {
    final binding = ref.watch(canvasPromptBindingProvider);
    canvasState.binding = binding;
    if (canvas.visible || canvasState.published != null) {
      ref.watch(
        generationParamsNotifierProvider.select(
          (p) => (p.model, p.prompt, p.negativePrompt),
        ),
      );
      ref.watch(characterPromptNotifierProvider);
      ref.watch(localGenerationProvider);
      ref.watch(imageWorkflowControllerProvider);
      readCanvas();
      listenToLibrary();
      binding.lockedTerms = lockedCanvasTerms;
      binding.edit = editCanvasPrompt;
    }
    final opening = canvas.visible && !canvasState.visible;
    canvasState.visible = canvas.visible;
    if (!canvas.visible) {
      editingWord = null;
      return canvas.workspace(null, shuffleCanvas);
    }
    if (library == null && !loadingLibrary && (opening || !libraryFailed)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            canvasState.visible &&
            !loadingLibrary &&
            library == null) {
          unawaited(loadLibrary(doc.libraryId));
        }
      });
    }
    final theme = CreationTheme.of(context);
    final panel = Theme(
      key: const ValueKey('generation-studio-panel'),
      data: theme,
      child: StudioTranslations(
        key: _panelKey,
        labels: tab == 2 ? const [] : doc.words.map((w) => w.label),
        editorLanguage: true,
        offerDictionary: tab != 2,
        child: promptWithWordEditor(
          overview(canvas.keyboardVisible, theme.colorScheme),
        ),
      ),
    );
    return canvas.workspace(panel, shuffleCanvas);
  }

  Future<void> requestCanvasTool(String goal, List<AgentTool> tools) async {
    final request = ++commandId;
    final source = doc;
    if (!await activateChat(ref, newImageTarget) || !mounted || source != doc) {
      return;
    }
    final command = canvasCommand(
      ref,
      goal,
      onlyTools: tools,
      mounted: () => mounted && commandId == request && doc == source,
      updated: () {},
    );
    if (command == null) {
      AppToast.warning(context, context.l10n.studio_unavailable);
      return;
    }
    final failure = await dispatchCreation(ref, command);
    if (mounted && failure != null) AppToast.warning(context, failure);
  }
}
