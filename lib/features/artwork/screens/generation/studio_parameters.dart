part of 'studio_editor.dart';

extension _StudioParameters on _StudioEditorState {
  Future<bool> changeParameters(String key, CreationParameters next) async {
    if (!flush() || saving) return false;
    refreshParameters(() {
      parameterEdits = {...parameterEdits, key: next.encode()};
      edit = CreationEdit.parameters;
    });
    return persist();
  }

  Future<void> browseModels() async {
    if (saving || !flush() || !await persist() || !mounted) return;
    final target = work;
    final progress = target.progress;
    final cloud = target.selected == ''
        ? binding?.model ?? target.metadata?.importableModel
        : null;
    await openModelShowroom(
      context,
      current: target.selected,
      cloudModel: cloud ?? const ImageParams().model,
      apply: (page, id, model, {recipe}) => bindModel(
        id,
        model,
        recipe: recipe,
        current: () =>
            mounted &&
            page.mounted &&
            work == target &&
            target.progress == progress &&
            !dirty,
        page: page,
      ),
    );
  }

  Future<bool> bindModel(
    String id,
    String cloud, {
    required bool Function() current,
    DisplayRecipe? recipe,
    BuildContext? page,
  }) async {
    if (!current() || saving) return false;
    final pc = ref.read(localGenerationProvider);
    if (pc.busy || pc.hasJob) return false;
    final before = work.version(doc, pc);
    final local = id.isEmpty
        ? null
        : matchWorkflow(
            pc,
            id,
            work.operation,
            preferred: recipe?.workflow.id ?? before.workflow?.id,
          );
    if (id.isNotEmpty && (local == null || doc.fields.length > 2)) {
      return ModelChange.unavailable(page);
    }
    final next = (model: id.isEmpty ? cloud : id, workflow: local?.id);
    final after = work.version(doc, pc, candidate: next);
    final parameters = after.parameters;
    if (parameters == null ||
        after.base != null && !canUseCloud(after.base!, work.operation)) {
      return ModelChange.unavailable(page);
    }
    final change = ModelChange.prepare(before.parameters, parameters);
    var nextDoc = doc;
    var nextParameters = change.parameters;
    if (recipe != null) {
      if (work.selected != id &&
          before.parameters?.locks.contains('model') == true) {
        return ModelChange.unavailable(page, page?.l10n.studio_locked);
      }
      try {
        nextParameters = recipe.apply(nextParameters);
      } on FormatException {
        return ModelChange.unavailable(page, page?.l10n.studio_locked);
      }
      for (final (index, role) in ['prompt', 'negative_prompt'].indexed) {
        final text = recipe.prompt(role);
        if (text == null || index >= nextDoc.fields.length) continue;
        final updated = nextDoc.replaceField(index, text);
        if (updated == null) {
          return ModelChange.unavailable(page, page?.l10n.studio_locked);
        }
        nextDoc = updated;
      }
    }
    if (!await change.confirm(page) ||
        !current() ||
        pc.busy ||
        pc.hasJob ||
        local != null && !pc.models.contains(local)) {
      return false;
    }
    refreshParameters(() {
      candidates = null;
      binding = next;
      doc = nextDoc.reconcile(allPresets, modelKey);
      if (session != null && session!.controller.text != doc.fields[field]) {
        session!.controller.text = doc.fields[field];
      }
      parameterEdits = {
        ...parameterEdits,
        after.parameterKey: nextParameters.encode(),
      };
      edit = CreationEdit.parameters;
    });
    return persist();
  }

  CreationParameters? canvasParameters(ArtworkVersion version) {
    final base = version.parameters;
    final saved = parameterEdits[version.parameterKey];
    return base == null || saved == null ? base : base.restore(saved);
  }

  ValueChanged<CreationParameters> editCanvasParameters(
    ArtworkVersion version,
  ) {
    final target = work;
    final edits = parameterEdits;
    final key = version.parameterKey;
    return (next) {
      if (!mounted ||
          target != work ||
          edits != parameterEdits ||
          work.version(doc, ref.read(localGenerationProvider)).parameterKey !=
              key) {
        return;
      }
      unawaited(changeParameters(key, next));
    };
  }

  Widget canvasModel() {
    final pc = ref.watch(localGenerationProvider);
    final version = work.version(doc, pc);
    final parameters = canvasParameters(version);
    final name =
        version.workflow?.canvas?.name ??
        version.base?.model ??
        binding?.model ??
        (work.model.isEmpty ? context.l10n.generation_model : work.model);
    final locked = parameters?.locks.contains('model') ?? false;
    return InkWell(
      key: const ValueKey('studio-model'),
      onTap: browseModels,
      onLongPress: parameters == null
          ? null
          : () => editCanvasParameters(version)(parameters.toggle('model')),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            ModelThumbnail(id: work.selected ?? '', size: 32),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelLarge,
              ),
            ),
            if (locked) const Icon(Icons.lock_outline, size: 16),
            const Icon(Icons.chevron_right, size: 20),
          ],
        ),
      ),
    );
  }

  Widget canvasPrecisionDrawer() {
    final pc = ref.watch(localGenerationProvider);
    final version = work.version(doc, pc);
    final scaffold = _studioScaffoldKey;
    final apply = editCanvasParameters(version);
    return Drawer(
      width: precisionPanelWidth(context),
      child: PrecisionPanel(
        key: ValueKey((work.image.id, version.parameterKey)),
        parameters: canvasParameters(version),
        previousSeed: work.image.computerReceipt?.seed ?? work.metadata?.seed,
        close: () => scaffold.currentState!.closeDrawer(),
        confirm: (parameters) {
          apply(parameters);
          scaffold.currentState!.closeDrawer();
        },
      ),
    );
  }

  Widget parameterControls() {
    final computer = ref.watch(localGenerationProvider);
    final version = work.version(doc, computer);
    final p = canvasParameters(version);
    final singleReference = mask == null && references.length == 1;
    final referenceSize = singleReference
        ? DecodedImageSize.readDeclaredSize(references.single)
        : null;
    final capacity = mask == null
        ? referenceLimit(
            computer,
            work.selected,
            version.base,
            preferred:
                binding?.workflow ?? work.image.computerReceipt?.workflow,
          )
        : 0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        CreationControls(
          parameters: p,
          canvas: true,
          prompt: CreationPromptShortcut(
            key: const ValueKey('studio-prompts'),
            onPressed: () => expandEditor(true),
          ),
          openPrecision: () => _studioScaffoldKey.currentState!.openDrawer(),
          sourceSize: singleReference
              ? referenceSize
              : (work.image.width, work.image.height),
          previousSeed: work.image.computerReceipt?.seed ?? work.metadata?.seed,
          onChanged: editCanvasParameters(version),
          reference: mask == null
              ? ReferenceButton(
                  count: references.length,
                  onPressed: capacity > 0 && references.length <= capacity
                      ? () => action(_EditAction.reference)
                      : null,
                )
              : CreationShortcut(
                  label: context.l10n.studio_local,
                  icon: const Icon(Icons.gesture),
                  onPressed: () => action(_EditAction.mask),
                ),
        ),
        if (mask == null && references.isNotEmpty)
          ReferenceStrip(
            images: references,
            sourceSize: referenceSize,
            onRemove: (i) => action(_EditAction.removeReference, index: i),
            onReplace: (i) => action(_EditAction.reference, index: i),
          ),
      ],
    );
  }

  Future<void> sendInstruction(String goal, {List<AgentTool>? only}) async {
    if (isCanvas) {
      await requestCanvasTool(goal, only!);
      return;
    }
    final pc = ref.read(localGenerationProvider);
    final store = ref.read(artworkRepositoryProvider).store;
    final container = ProviderScope.containerOf(context, listen: false);
    final target = work;
    final id = ++commandId;
    final images = references;
    final originalMask = mask;
    final targetField = field;
    var expected = doc;
    var edits = parameterEdits;
    var revision = store.find(target.image.id)?.revision;
    ArtworkVersion version() => target.version(doc, pc);
    var workflow = version().workflow;
    final options = ModelOptions(
      pc,
      target.operation,
      version().base ?? const ImageParams(),
      localAllowed: doc.fields.length == 2,
    );
    bool current() =>
        mounted &&
        commandId == id &&
        field == targetField &&
        work == target &&
        references == images &&
        mask == originalMask &&
        doc == expected &&
        edits == parameterEdits &&
        (session == null || session!.controller.text == doc.fields[field]) &&
        !saving &&
        !dirty &&
        writing == null &&
        store.find(target.image.id)?.revision == revision &&
        version().workflow == workflow;
    final l = context.l10n;
    Future<bool> applied(Future<bool> save) async {
      final intended = doc;
      final parameters = parameterEdits;
      if (!await save ||
          !mounted ||
          work != target ||
          doc != intended ||
          parameterEdits != parameters) {
        return false;
      }
      expected = intended;
      edits = parameters;
      revision = store.find(target.image.id)?.revision;
      if (!current()) return false;
      refreshParameters(() => commandStatus = l.creation_updated);
      return true;
    }

    final command = CreationCommand(
      instruction: goal,
      references: only == null && originalMask == null ? images : const [],
      onlyTools: only,
      promptTools: only == null
          ? (available) => creationTools(available, () => applied(persist()))
          : null,
      current: current,
      options: options,
      recommend: (items) => refreshParameters(() {
        candidates = ModelCandidates(
          key: ObjectKey(items),
          items: items,
          selected: target.selected,
          cloudModel: version().base?.model ?? const ImageParams().model,
          current: current,
          apply: (page, id, cloud, {recipe}) => bindModel(
            id,
            cloud,
            recipe: recipe,
            current: () => page.mounted && current(),
            page: page,
          ),
          close: () => refreshParameters(() => candidates = null),
        );
      }),
      selectModel: (model) async {
        final chosen = ImageModels.supportedModels.contains(model) ? '' : model;
        if (!await bindModel(chosen, model, current: current) ||
            !mounted ||
            commandId != id ||
            work != target) {
          return false;
        }
        expected = doc;
        workflow = version().workflow;
        edits = parameterEdits;
        revision = store.find(target.image.id)?.revision;
        if (!current()) return false;
        refreshParameters(() => commandStatus = l.creation_updated);
        await recordModelUse(chosen);
        return current();
      },
      describe: () => {
        'image': target.image.id,
        'model': version().workflow?.canvas?.model ?? version().base?.model,
        'operation': target.operation,
        'prompts': doc.effectiveFields,
        'locked_terms': [
          for (final word in doc.words)
            if (isProtected(word)) word.span.raw,
        ],
      },
      parameters: () => version().parameters,
      apply: (p) => applied(changeParameters(version().parameterKey, p)),
      editPrompt: (positive, negative) async {
        final terms = resourcesFor(0);
        await terms.load();
        if (!current()) return false;
        final restricted = terms.hidden;
        final incoming = [
          if (positive != null) positive,
          if (negative != null) negative,
        ];
        if (incoming.expand(StudioSelection.keys).any(restricted.contains)) {
          return false;
        }
        var next = doc.replaceField(0, positive ?? doc.fields.first);
        if (negative != null) next = next?.replaceField(1, negative);
        if (!update(next)) return false;
        return applied(persist());
      },
      estimate: (estimator) async {
        final cloud = version().novel;
        if (cloud == null) return 0;
        return estimator.estimateFresh(cloud, requestCount: 1, batchSize: 1);
      },
      generate: (signal) async {
        GenerationTask? task;
        void cancel(String? _) {
          if (task != null) unawaited(task!.cancel());
        }

        signal?.addListener(cancel);
        try {
          return await version().submit(
            container,
            agent: true,
            confirmCost: (_) async => current(),
            onTask: (value) => task = value,
            onSubmitted: () {
              if (mounted && work == target) {
                refreshParameters(
                  () => commandStatus = l.generation_generating,
                );
              }
            },
          );
        } finally {
          signal?.removeListener(cancel);
        }
      },
    );
    refreshParameters(() {
      candidates = null;
      commandStatus = l.creation_working;
    });
    if (only == null) instruction.clear();
    final failure = await dispatchCreation(ref, command);
    if (!mounted || commandId != id) return;
    if (only != null || failure != null) {
      refreshParameters(() => commandStatus = null);
    }
    if (failure == null) return;
    if (only == null && instruction.text.isEmpty) instruction.text = goal;
    AppToast.warning(context, failure);
  }
}
