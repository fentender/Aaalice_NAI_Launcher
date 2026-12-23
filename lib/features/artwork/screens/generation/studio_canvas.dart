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
  List<String>? published;
  String? model;
  bool visible = false;
  bool shuffling = false;
  bool syncScheduled = false;
}

extension _CanvasEditing on _StudioEditorState {
  Set<String> canvasTerms(int index) => ref
      .read(canvasPromptProvider.notifier)
      .fixedTermsFor(index, modelKey: modelKey);

  // 画布草稿与锁状态由 canvasPromptProvider 长期持有；此处仅同步本地视图状态。
  void readCanvas({bool mutate = false}) {
    final notifier = ref.read(canvasPromptProvider.notifier);
    final previous = canvasState.published;
    final previousModel = canvasState.model;
    final snapshot = mutate ? notifier.sync() : notifier.currentSnapshot();
    if (!mutate && ref.read(canvasPromptProvider) == null && !canvasState.syncScheduled) {
      canvasState.syncScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        canvasState.syncScheduled = false;
        if (mounted) ref.read(canvasPromptProvider.notifier).sync();
      });
    }
    if (previous == null) {
      releaseEditor();
      resetPanel();
      field = 0;
      canvasState.model = snapshot.model;
      original = doc = snapshot.draft;
      canvasState.published = snapshot.published;
      attachEditor();
      return;
    }
    final changed =
        !listEquals(previous, snapshot.published) ||
        doc != snapshot.draft ||
        previousModel != snapshot.model;
    if (!changed) return;
    original = doc = snapshot.draft;
    canvasState.model = snapshot.model;
    canvasState.published = snapshot.published;
    if (session != null && session!.controller.text != doc.fields[field]) {
      session!.controller.removeListener(changedListener);
      session!.controller.text = doc.fields[field];
      session!.controller.addListener(changedListener);
    }
    if (!listEquals(previous, snapshot.published)) {
      editingWord = null;
      beforeRandom = afterRandom = null;
      selectedWords.clear();
    }
  }

  void Function() get changedListener => changed;

  void writeCanvas() {
    final notifier = ref.read(canvasPromptProvider.notifier);
    notifier.commit(doc);
    final snapshot = ref.read(canvasPromptProvider);
    if (snapshot != null) {
      canvasState.published = snapshot.published;
      canvasState.model = snapshot.model;
    }
  }

  Future<void> shuffleCanvas() async {
    if (canvasState.shuffling || loadingLibrary) return;
    if (!ref.read(randomPromptToolsVisibilityProvider)) {
      AppToast.info(context, context.l10n.randomPromptToolsHiddenHint);
      return;
    }
    canvasState.shuffling = true;
    try {
      readCanvas(mutate: true);
      final prompt = await ref
          .read(imageGenerationNotifierProvider.notifier)
          .generateAndApplyRandomPrompt(current: () => mounted);
      if (mounted && prompt.isEmpty) {
        AppToast.warning(context, context.l10n.randomManager_generationFailed);
      }
    } on LibraryUnavailable {
      if (mounted) AppToast.warning(context, context.l10n.studioPicker_failed);
    } on Exception catch (error) {
      if (mounted) {
        AppToast.warning(
          context,
          context.l10n.tagLibrary_generateFailed(error.toString()),
        );
      }
    } finally {
      canvasState.shuffling = false;
    }
  }

  Future<void> savePromptScheme() async {
    if (!flush()) return;
    final current = ref.read(generationParamsNotifierProvider);
    final computer = ref.read(localGenerationProvider);
    final fields = doc.effectiveFields;
    final localText = isCanvas ? computer.canvasPrompts(current) : null;
    final characters = <CharacterPromptInfo>[];
    if (!isCanvas) {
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
        localText?.positive ?? fields[0],
        localText?.negative ?? fields[1],
        for (final c in characters) ...[c.prompt, c.negativePrompt ?? ''],
      ],
      links: const {},
    );
    if (draft.fields.every((field) => field.trim().isEmpty)) {
      AppToast.info(context, context.l10n.scheme_noPrompt);
      return;
    }
    await saveAsScheme(
      context,
      PromptSchemeSource(
        draft: draft,
        record: !isCanvas && work.image.computerReceipt == null &&
                work.progress?.binding?.workflow == null &&
                work.metadata?.importableModel != null
            ? work.metadata
            : null,
        workflow:
            isCanvas &&
                computer.canvasOperation(
                      ref.read(imageWorkflowControllerProvider),
                      current,
                    ) ==
                    'txt2img'
            ? computer.canvasTextParameters
            : null,
        characters: characters,
        useCoords: false,
      ),
    );
  }

  Widget buildCanvas(CanvasPrompts canvas) {
    ref.watch(canvasPromptProvider);
    ref.watch(
      generationParamsNotifierProvider.select(
        (p) => (p.model, p.prompt, p.negativePrompt),
      ),
    );
    ref.watch(localGenerationProvider);
    ref.watch(imageWorkflowControllerProvider);
    readCanvas();
    listenToLibrary();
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
