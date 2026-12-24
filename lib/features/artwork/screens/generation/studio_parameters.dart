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
    await openModelShowroom(
      context,
      current: target.selected,
      apply: (page, id, {recipe}) => bindModel(
        id,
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
    String id, {
    required bool Function() current,
    DisplayRecipe? recipe,
    BuildContext? page,
  }) async {
    if (!current() || saving) return false;
    final pc = ref.read(localGenerationProvider);
    if (pc.busy || pc.hasJob) return false;
    if (doc.fields.length > 2) return ModelChange.unavailable(page);
    final before = work.version(doc, pc);
    final local = await chooseWorkflow(
      page,
      pc,
      id,
      work.operation,
      preferred: recipe?.workflow.id ?? before.workflow?.id,
    );
    if (page != null && !page.mounted) return false;
    if (local == null || !current()) return false;
    final next = (model: id, workflow: local.id);
    final after = work.version(doc, pc, candidate: next);
    final parameters = after.parameters!;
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
        !pc.models.contains(local)) {
      return false;
    }
    refreshParameters(() {
      candidates = null;
      binding = next;
      operationVersion = local.operationVersion;
      doc = nextDoc.reconcile(allPresets, modelKey);
      if (session != null && session!.controller.text != doc.fields[field]) {
        session!.controller.text = doc.fields[field];
      }
      parameterEdits = {
        ...parameterEdits,
        after.parameterKey!: nextParameters.encode(),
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
      if (key == null ||
          !mounted ||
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
    final singleReference = references.length == 1;
    final referenceSize = singleReference
        ? DecodedImageSize.readDeclaredSize(references.single)
        : null;
    final capacity = referenceLimit(computer, work.selected);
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
          reference: SourceImageButton(
            count: references.length,
            onPressed: capacity > 0 && references.length <= capacity
                ? () => action(_EditAction.reference)
                : null,
          ),
        ),
        if (version.workflow?.composition != null || !conditions.isEmpty)
          TextButton.icon(
            onPressed: saving || generatingVersion
                ? null
                : editVersionConditions,
            icon: const Icon(Icons.tune),
            label: Text(context.l10n.composition_title),
          ),
        if (references.isNotEmpty)
          ReferenceStrip(
            images: references,
            sourceSize: referenceSize,
            onRemove: (i) => action(_EditAction.removeReference, index: i),
            onReplace: (i) => action(_EditAction.reference, index: i),
          ),
      ],
    );
  }

  Future<void> editVersionConditions() async {
    if (!flush()) return;
    final computer = ref.read(localGenerationProvider);
    final target = work;
    final version = work.version(doc, computer);
    final model = version.workflow;
    final suggestions = LoraSuggestions(
      computer.registry,
      canvasParameters(version),
    );
    final previous = conditions;
    final value = await editConditions(
      context,
      model,
      computer.models,
      previous,
      suggestions: suggestions,
    );
    if (!mounted ||
        value == null ||
        work != target ||
        conditions != previous ||
        work.versionWorkflow(computer) != model) {
      return;
    }
    if (suggestions.hasTriggers &&
        !update(
          doc.replaceField(0, suggestions.withTriggers(doc.fields.first)),
        )) {
      return;
    }
    refreshParameters(() {
      if (suggestions.appliedParameters case final parameters?) {
        parameterEdits = {
          ...parameterEdits,
          version.parameterKey!: parameters.encode(),
        };
      }
      conditions = value;
      edit = CreationEdit.parameters;
    });
    await persist();
  }

  // 确认框只描述本次已校验的作品版本，素材顺序与条件编辑器保持一致。
  String _generationSummary(
    ArtworkVersion version,
    LocalGenerationController computer,
  ) {
    final l = context.l10n;
    final workflow = version.workflow!;
    final selected = version.work.conditions;
    final lines = [
      '${workflow.name} · ${l.showroomLabel(version.work.operation)}',
      if (version.work.operation == 'inpaint')
        version.progress!.strict ? l.studio_strict : l.studio_blend,
    ];
    for (final (index, image) in selected.references.indexed) {
      final role = workflow.composition!.roles[image.role]!;
      lines.add(
        '${l.creation_imageNumber(index + 1)} · ${role.name} ${image.strength}',
      );
    }
    for (final item in selected.loras) {
      final option = workflow.composition!.loras[item.id]!;
      lines.add([
        'LoRA · ${option.name}',
        '${l.composition_modelStrength} ${item.model}',
        if (item.clip != null) '${l.composition_clipStrength} ${item.clip}',
      ].join(' · '));
    }
    if (selected.upscaler case final id?) {
      final upscale = postUpscalers(
        workflow,
        computer.models,
      ).singleWhere((model) => model.canvas!.model == id);
      lines.add('${l.composition_postUpscale} · ${upscale.canvas!.name}');
      for (final field in postUpscaleFields(upscale)) {
        final value = selected.upscaleInputs[field['id']] ?? field['default'];
        if (value != null) lines.add("${field['name']} $value");
      }
    }
    return lines.join('\n');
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
          current: current,
          apply: (page, id, {recipe}) => bindModel(
            id,
            recipe: recipe,
            current: () => page.mounted && current(),
            page: page,
          ),
          close: () => refreshParameters(() => candidates = null),
        );
      }),
      selectModel: (model) async {
        if (!await bindModel(model, current: current) ||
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
        await recordModelUse(model);
        return current();
      },
      describe: () => {
        'image': target.image.id,
        'model': version().workflow?.canvas?.model,
        'operation': target.operation,
        'prompts': doc.effectiveFields,
        'locked_terms': [
          for (final word in doc.words)
            if (isProtected(word)) word.span.raw,
        ],
        'locked_positive_terms': [
          for (final word in doc.words)
            if (word.field.isEven && isProtected(word)) word.span.raw,
        ],
        'locked_negative_terms': [
          for (final word in doc.words)
            if (word.field.isOdd && isProtected(word)) word.span.raw,
        ],
      },
      parameters: () => version().parameters,
      apply: (p) => applied(changeParameters(version().parameterKey!, p)),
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
        Set<String> fixedTerms(int i) => {
          if (i == 0)
            ...?work.metadata?.fixedPrefixTags.expand(PromptAudit.terms),
          if (i == 0)
            ...?work.metadata?.fixedSuffixTags.expand(PromptAudit.terms),
          if (i == 1)
            ...?work.metadata?.fixedNegativePrefixTags.expand(
              PromptAudit.terms,
            ),
          if (i == 1)
            ...?work.metadata?.fixedNegativeSuffixTags.expand(
              PromptAudit.terms,
            ),
        };
        final check = doc.checkPromptsEdit(
          positive: positive,
          negative: negative,
          fixedTerms: fixedTerms,
          protectIncomplete: true,
        );
        if (check.violation != null) {
          throw LockedTermsException(check.violation!);
        }
        if (!update(check.draft)) return false;
        return applied(persist());
      },
      generate: (signal) async {
        if (!current()) return const GenerationCancelledBeforeStart();
        GenerationTask? task;
        void cancel(String? _) {
          if (task case final active?) unawaited(active.cancel());
        }

        signal?.addListener(cancel);
        try {
          return await version().submit(
            container,
            agent: true,
            onTask: (value) {
              task = value;
              if (signal?.aborted == true) unawaited(value.cancel());
            },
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
