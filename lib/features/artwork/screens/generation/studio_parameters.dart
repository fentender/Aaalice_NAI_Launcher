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
    if (!current() || saving || writing != null) return false;
    final pc = ref.read(localGenerationProvider);
    if (pc.busy || pc.hasJob) return false;
    final choices = workflowChoices(
      pc.models,
      id,
      work.operation,
      preferred: recipe?.workflow.id ?? work.versionWorkflow(pc)?.id,
    );
    if (choices.isEmpty) return showUnavailableModel(page);
    final workflow = choices.length == 1
        ? choices.single
        : await chooseWorkflowVersion(page, choices);
    if (page != null && !page.mounted) return false;
    if (workflow == null || !current() || !pc.models.contains(workflow)) {
      return false;
    }
    final target = work.modelTarget(
      doc,
      pc,
      id,
      preferredWorkflow: workflow.id,
    );
    if (target == null) return showUnavailableModel(page);
    final change = target.change;
    final nextDoc = target.reconcile(
      doc,
      allPresets,
      recipe: recipe,
      selectedModel: work.selected,
    );
    if (nextDoc == null) {
      return showUnavailableModel(page, page?.l10n.studio_locked);
    }
    final CreationParameters parameters;
    try {
      parameters = recipe?.apply(change.parameters) ?? change.parameters;
    } on FormatException {
      return showUnavailableModel(page, page?.l10n.studio_locked);
    }
    if (!await change.confirm(page) || !current()) return false;
    return (await saveModelBinding(
      target,
      nextDoc,
      parameters,
      current: current,
      autoAdjusted: const [],
    )).ok;
  }

  AgentToolPlan planArtworkModelSwitch(
    ModelSwitchRequest request,
    Set<String> requestedLocks, {
    required bool Function() current,
    required bool Function() sameTarget,
    required void Function() onCommitted,
    required AgentToolResult Function() applied,
  }) {
    if (!current() || saving || writing != null) {
      return AgentToolPlan.rejected(
        'target_changed',
        'The artwork changed before the model edit was prepared.',
      );
    }
    final pc = ref.read(localGenerationProvider);
    if (pc.busy || pc.hasJob) {
      return AgentToolPlan.rejected(
        'generation_busy',
        'The computer is busy. Finish the current generation first.',
      );
    }

    final source = work;
    final progress = source.progress;
    final pairing = pc.pairingTarget;
    final modelId = request.modelId;
    final target = source.modelTarget(doc, pc, modelId);
    if (target == null) {
      return AgentToolPlan.rejected(
        'model_unavailable',
        'The requested model is unavailable for this artwork operation.',
        details: {'model': modelId, 'operation': source.operation},
      );
    }
    final before = target.previousParameters;
    final locks = before?.locks ?? const <String>{};
    final tentativeLocks = requestedModelEditLocks(
      request,
      model: source.selected,
      locks: locks,
      requested: requestedLocks,
      previous: before,
      destination: target.parameters,
    );
    if (locks.contains('model') &&
        source.selected != modelId &&
        !tentativeLocks.contains('model')) {
      return AgentToolPlan.rejected(
        'model_locked',
        'The artwork model is locked. Ask the user to approve the change.',
        details: {
          'locked': ['model'],
        },
      );
    }
    final resolved = target.resolveAgent(
      ModelSwitchRequest(
        modelId: modelId,
        tier: request.tier,
        aspect: request.aspect,
        patch: request.patch,
        explicitLocked: tentativeLocks,
      ),
    );
    if (!resolved.ok) {
      return AgentToolPlan.rejected(
        resolved.code!,
        resolved.message!,
        details: resolved.details,
      );
    }

    final document = target.reconcile(doc, allPresets)!;
    final next = resolved.parameters!;
    final lockedChanges = changedModelEditLocks(
      tentativeLocks,
      previousModel: source.selected,
      nextModel: modelId,
      previous: before,
      next: next,
    );
    bool approvedTargetCurrent() =>
        current() &&
        source.progress == progress &&
        pc.pairingTarget == pairing &&
        target.isPublishedManually(pc);
    return AgentToolPlan(
      current: approvedTargetCurrent,
      approvalArgs: lockedChanges.isEmpty
          ? null
          : {
              'target': artworkTarget(source.image.id),
              'model': modelId,
              'workflow': target.workflow.id,
              'locked_changes': lockedChanges,
            },
      execute: (signal, _) async {
        bool stillCurrent() =>
            signal?.aborted != true && approvedTargetCurrent();
        if (!stillCurrent()) {
          return agentToolError('target_changed', 'The artwork changed.');
        }
        final outcome = await saveModelBinding(
          target,
          document,
          next,
          current: stillCurrent,
          autoAdjusted: resolved.autoAdjusted,
        );
        if (!outcome.ok) {
          return agentToolError(
            outcome.code!,
            outcome.message!,
            details: outcome.details,
          );
        }
        if (!sameTarget()) {
          return agentToolError('target_changed', 'The artwork changed.');
        }
        onCommitted();
        await recordModelUse(modelId);
        return applied();
      },
    );
  }

  Future<ModelSwitchOutcome> saveModelBinding(
    ArtworkModelTarget target,
    StudioDraft nextDoc,
    CreationParameters parameters, {
    required bool Function() current,
    required List<Map<String, Object?>> autoAdjusted,
  }) async {
    if (!mounted || saving || writing != null || !current()) {
      return ArtworkEditingDraft.targetChanged();
    }
    final pc = ref.read(localGenerationProvider);
    final repository = ref.read(artworkRepositoryProvider);
    final source = work;
    final savedBefore = source.progress;
    final beforePosition = (tab, field);
    final sourceText = session?.controller.text;
    bool attached() => mounted && work == source;
    pendingSave?.cancel();
    ModelSwitchOutcome? outcome;
    TagEditorSession? editorToSync;
    TextEditingValue? textBeforePublication;
    final operation = saveCreation(context, () async {
      outcome = await artworkDraft.bindModel(
        repository,
        source,
        pc,
        target,
        nextDoc,
        parameters,
        position: draftPosition,
        presets: allPresets,
        autoAdjusted: autoAdjusted,
        current: () =>
            attached() &&
            (tab, field) == beforePosition &&
            session?.controller.text == sourceText &&
            current(),
        attached: attached,
        hasPendingText: () {
          final editor = session;
          if (editor == null) return false;
          if (editor.controller.text != doc.fields[field]) return true;
          editorToSync = editor;
          textBeforePublication = editor.controller.value;
          return false;
        },
      );
    });
    refreshParameters(() {
      modelBindingWrite = operation;
      writing = operation;
    });
    final bool ok;
    try {
      ok = await operation;
    } finally {
      writing = modelBindingWrite = null;
    }
    if (!attached()) return ArtworkEditingDraft.targetChanged();
    refreshParameters(() {
      if (source.progress == savedBefore) return;
      failed = false;
      candidates = null;
      if (session case final editor?
          when editor == editorToSync &&
              editor.controller.value == textBeforePublication) {
        final text = doc.fields[field];
        if (editor.controller.text != text) editor.controller.text = text;
      }
    });
    if (dirty || moved) scheduleSave();
    return ok
        ? outcome!
        : ModelSwitchOutcome.error(
            'artwork_save_failed',
            'The artwork model switch could not be saved.',
          );
  }

  CreationParameters? canvasParameters(ArtworkVersion version) =>
      artworkDraft.parametersFor(version);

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
    final pairing = computer.pairingTarget;
    final connection = computer.agentConnectionIdentity;
    final originalParameters = parameterEdits;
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
        doc != version.changes ||
        parameterEdits != originalParameters ||
        computer.pairingTarget != pairing ||
        !identical(computer.agentConnectionIdentity, connection) ||
        (model != null && !version.currentDefinition(computer))) {
      return;
    }
    if (suggestions.hasTriggers &&
        !update(
          doc.replaceField(
            0,
            suggestions.withTriggers(doc.fields.first, value.loras),
          ),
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
      conditions = value.frozen();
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
    final selected = version.conditions;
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
      lines.add(
        [
          'LoRA · ${option.name}',
          '${l.composition_modelStrength} ${item.model}',
          if (item.clip != null) '${l.composition_clipStrength} ${item.clip}',
        ].join(' · '),
      );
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

  CreationCommand artworkCommand(
    String goal, {
    List<AgentTool>? only,
    bool attachReferences = true,
  }) {
    final pc = ref.read(localGenerationProvider);
    final store = ref.read(artworkRepositoryProvider).store;
    final container = ProviderScope.containerOf(context, listen: false);
    final target = work;
    final id = ++commandId;
    final pairing = pc.pairingTarget;
    final connection = pc.agentConnectionIdentity;
    final images = references;
    final originalMask = mask;
    final targetField = field;
    final targetSession = ref.read(agentChatNotifierProvider).activeSessionId;
    var expected = doc;
    var edits = parameterEdits;
    var revision = store.find(target.image.id)?.revision;
    ArtworkVersion version() => target.version(doc, pc);
    var capturedVersion = version();
    final options = ModelOptions(
      pc,
      target.operation,
      localAllowed: doc.fields.length == 2,
    );
    bool sameCommandTarget() =>
        mounted &&
        !switching &&
        commandId == id &&
        pc.pairingTarget == pairing &&
        identical(pc.agentConnectionIdentity, connection) &&
        ref.read(agentChatNotifierProvider).activeSessionId == targetSession &&
        field == targetField &&
        work == target &&
        references == images &&
        mask == originalMask;

    bool current({bool allowBindingWrite = false}) {
      final project = store.find(target.image.id);
      return sameCommandTarget() &&
          doc == expected &&
          edits == parameterEdits &&
          (session == null || session!.controller.text == doc.fields[field]) &&
          !saving &&
          !dirty &&
          (writing == null ||
              (allowBindingWrite && identical(writing, modelBindingWrite))) &&
          project?.revision == revision &&
          (project == null || project.current == target.image.id) &&
          (capturedVersion.workflow == null
              ? version().workflow == null
              : capturedVersion.currentDefinition(pc));
    }

    final l = context.l10n;
    void updateCommandTarget() {
      expected = doc;
      edits = parameterEdits;
      capturedVersion = version();
      revision = store.find(target.image.id)?.revision;
      refreshParameters(() => commandStatus = l.creation_updated);
    }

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

    return CreationCommand(
      instruction: goal,
      references: attachReferences && only == null && originalMask == null
          ? images
          : const [],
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
            current: () => page.mounted && current(allowBindingWrite: true),
            page: page,
          ),
          close: () => refreshParameters(() => candidates = null),
        );
      }),
      selectModel: (model) async {
        if (!await bindModel(
              model,
              current: () => current(allowBindingWrite: true),
            ) ||
            !sameCommandTarget()) {
          return false;
        }
        updateCommandTarget();
        await recordModelUse(model);
        return sameCommandTarget();
      },
      prepareModelSwitch: (request, requestedLocks, applied) =>
          planArtworkModelSwitch(
            request,
            requestedLocks,
            current: () => current(allowBindingWrite: true),
            sameTarget: sameCommandTarget,
            onCommitted: updateCommandTarget,
            applied: applied,
          ),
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
            stillCurrent: current,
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
  }

  Future<void> sendInstruction(String goal, {List<AgentTool>? only}) async {
    if (isCanvas) {
      await requestCanvasTool(goal, only!);
      return;
    }
    final command = artworkCommand(goal, only: only);
    final id = commandId;
    final l = context.l10n;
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
