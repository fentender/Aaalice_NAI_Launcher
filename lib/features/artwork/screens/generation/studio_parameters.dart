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
    final before = work.version(doc, pc);
    final local = matchWorkflow(
      pc,
      id,
      work.operation,
      preferred: recipe?.workflow.id ?? before.workflow?.id,
    );
    if (local == null || doc.fields.length > 2) {
      return ModelChange.unavailable(page);
    }
    final next = (model: id, workflow: local.id);
    final beforeDoc = doc;
    final after = work.version(beforeDoc, pc, candidate: next);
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

  /// Agent 专用模型切换。沿用作品当前版本的目标与锁，成功后才提交绑定。
  Future<ModelSwitchOutcome> bindModelForAgent(
    String id, {
    required ModelSwitchRequest request,
    required bool Function() current,
  }) async {
    if (!current() || saving) {
      return ModelSwitchOutcome.error(
        'target_changed',
        'The artwork target changed before the model switch started.',
      );
    }
    final pc = ref.read(localGenerationProvider);
    if (pc.busy || pc.hasJob) {
      return ModelSwitchOutcome.error(
        'generation_busy',
        'The computer is busy. Finish the current generation first.',
      );
    }
    final before = work.version(doc, pc);
    if (before.parameters?.locks.contains('model') == true &&
        !request.explicitLocked.contains('model')) {
      return ModelSwitchOutcome.error(
        'model_locked',
        'The artwork model is locked. Unlock it before switching models.',
        details: {
          'locked': ['model'],
        },
      );
    }
    final local = matchWorkflow(
      pc,
      id,
      work.operation,
      preferred: before.workflow?.id,
    );
    if (local == null || doc.fields.length > 2) {
      return ModelSwitchOutcome.error(
        'model_unavailable',
        'The requested model is unavailable for this artwork operation.',
        details: {'model': id, 'operation': work.operation},
      );
    }
    final next = (model: id, workflow: local.id);
    final beforeDoc = doc;
    final beforeBinding = binding;
    final beforeEdits = parameterEdits;
    final beforeEdit = edit;
    final beforeCandidates = candidates;
    final beforeFailed = failed;
    final beforeWork = work;
    final beforeField = field;
    final beforeSessionText = session?.controller.text;
    final after = work.version(beforeDoc, pc, candidate: next);
    final currentParameters = before.parameters;
    final resolved = ModelChange.resolveForAgent(
      currentParameters,
      after.parameters!,
      locks: currentParameters?.locks ?? const {},
      request: request,
    );
    if (!resolved.ok) return resolved;
    if (!current() || pc.busy || pc.hasJob || !pc.models.contains(local)) {
      return ModelSwitchOutcome.error(
        'target_changed',
        'The artwork target changed before the model switch was applied.',
      );
    }
    final nextDoc = beforeDoc.reconcile(allPresets, modelKey);
    final nextEdits = {
      ...beforeEdits,
      after.parameterKey!: resolved.parameters!.encode(),
    };
    refreshParameters(() {
      candidates = null;
      binding = next;
      doc = nextDoc;
      if (session != null && session!.controller.text != doc.fields[field]) {
        session!.controller.text = doc.fields[field];
      }
      parameterEdits = nextEdits;
      edit = CreationEdit.parameters;
    });
    if (!await persist()) {
      if (mounted &&
          work == beforeWork &&
          field == beforeField &&
          work.version(doc, pc).workflow?.id == next.workflow &&
          doc == nextDoc &&
          parameterEdits == nextEdits &&
          binding == next &&
          edit == CreationEdit.parameters &&
          candidates == null &&
          (session == null || session!.controller.text == doc.fields[field])) {
        refreshParameters(() {
          candidates = beforeCandidates;
          binding = beforeBinding;
          doc = beforeDoc;
          parameterEdits = beforeEdits;
          edit = beforeEdit;
          failed = beforeFailed;
          if (session != null &&
              session!.controller.text != doc.fields[field]) {
            session!.controller.text = beforeSessionText ?? doc.fields[field];
          }
        });
      }
      return ModelSwitchOutcome.error(
        'target_changed',
        'The artwork model switch could not be saved because the target changed.',
      );
    }
    if (!mounted ||
        work.version(doc, pc).workflow?.id != next.workflow ||
        doc != nextDoc ||
        parameterEdits != nextEdits ||
        binding != next ||
        edit != CreationEdit.parameters) {
      return ModelSwitchOutcome.error(
        'target_changed',
        'The artwork target changed before the model switch was confirmed.',
      );
    }
    return ModelSwitchOutcome.ok(
      parameters: work.version(doc, pc).parameters,
      autoAdjusted: resolved.autoAdjusted,
      modelId: work.version(doc, pc).workflow?.canvas?.model,
      workflowId: work.version(doc, pc).workflow?.id,
    );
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
    final singleReference = mask == null && references.length == 1;
    final referenceSize = singleReference
        ? DecodedImageSize.readDeclaredSize(references.single)
        : null;
    final capacity = mask == null
        ? referenceLimit(
            computer,
            work.selected,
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
    final images = references;
    final originalMask = mask;
    final targetField = field;
    final targetSession = ref.read(agentChatNotifierProvider).activeSessionId;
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
    bool current() {
      final project = store.find(target.image.id);
      return mounted &&
          !switching &&
          commandId == id &&
          ref.read(agentChatNotifierProvider).activeSessionId == targetSession &&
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
          project?.revision == revision &&
          (project == null || project.current == target.image.id) &&
          version().workflow == workflow;
    }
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
      switchModel: (request) async {
        final outcome = await bindModelForAgent(
          request.modelId,
          request: request,
          current: current,
        );
        if (outcome.ok) {
          final actualVersion = version();
          final actualParameters = canvasParameters(actualVersion);
          if (!mounted ||
              work != target ||
              actualVersion.workflow?.canvas?.model != outcome.modelId ||
              actualVersion.workflow?.id != outcome.workflowId ||
              actualParameters == null ||
              outcome.parameters == null ||
              jsonEncode(actualParameters.encode()) !=
                  jsonEncode(outcome.parameters!.encode())) {
            return ModelSwitchOutcome.error(
              'target_changed',
              'The artwork target changed before the model switch was confirmed.',
            );
          }
          expected = doc;
          workflow = actualVersion.workflow;
          edits = parameterEdits;
          revision = store.find(target.image.id)?.revision;
          if (!current()) {
            return ModelSwitchOutcome.error(
              'target_changed',
              'The artwork target changed after switching models.',
            );
          }
          refreshParameters(() => commandStatus = l.creation_updated);
          await recordModelUse(outcome.modelId ?? request.modelId);
        }
        return outcome;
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
