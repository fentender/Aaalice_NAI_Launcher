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

  Widget parameterHeader(
    String name, {
    VoidCallback? lock,
    bool locked = false,
  }) => LayoutBuilder(
    builder: (context, constraints) {
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      final accent = colors.primary;
      final label = context.l10n.studio_editPrompt;
      final labelStyle = theme.textTheme.labelLarge!.copyWith(
        fontSize: 13,
        height: 1.12,
        fontWeight: FontWeight.w600,
      );
      final textWidth = singleLineTextWidth(context, label, labelStyle);
      const tagSize = 15.0;
      const arrowSize = 16.0;
      const padding = 9.0;
      const gap = 5.0;
      final buttonWidth = textWidth + tagSize + arrowSize + 2 * padding + gap;
      const thumbnail = 32.0;
      const spacing = 6.0;
      const chevron = 18.0;
      const lockSize = 15.0;
      final modelIcons =
          thumbnail + spacing + chevron + (locked ? lockSize : 0);
      final modelText = singleLineTextWidth(context, name);
      final narrow =
          buttonWidth +
              modelIcons +
              modelText.clamp(0, kMinInteractiveDimension) >
          constraints.maxWidth;
      final model = InkWell(
        key: const ValueKey('studio-model'),
        onTap: browseModels,
        onLongPress: lock,
        child: SizedBox(
          height: kMinInteractiveDimension,
          width: narrow ? kMinInteractiveDimension : null,
          child: Row(
            children: [
              ModelThumbnail(id: work.selected ?? '', size: thumbnail),
              if (!narrow) ...[
                const SizedBox(width: spacing),
                Flexible(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
              if (locked) const Icon(Icons.lock_outline, size: lockSize),
              if (!narrow || !locked)
                Icon(Icons.chevron_right, size: narrow ? 16 : chevron),
            ],
          ),
        ),
      );
      final editPrompt = OutlinedButton(
        key: const ValueKey('studio-prompts'),
        onPressed: () => expandEditor(true),
        style: OutlinedButton.styleFrom(
          foregroundColor: colors.onSurface,
          backgroundColor: accent.withValues(alpha: .09),
          side: BorderSide(color: accent.withValues(alpha: .4)),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(11),
          ),
          minimumSize: const Size(0, 38),
          tapTargetSize: MaterialTapTargetSize.padded,
          padding: EdgeInsets.symmetric(
            horizontal: narrow ? 3 : padding,
            vertical: 2,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.sell_outlined, size: tagSize, color: accent),
            SizedBox(width: narrow ? 2 : gap),
            Text(label, style: labelStyle),
            Icon(Icons.expand_less, size: arrowSize, color: accent),
          ],
        ),
      );
      if (!narrow) {
        return Row(
          children: [
            Expanded(child: model),
            editPrompt,
          ],
        );
      }

      return _narrowHeader(name, model, editPrompt, lock, constraints.maxWidth);
    },
  );

  Widget _narrowHeader(
    String name,
    Widget model,
    Widget editPrompt,
    VoidCallback? lock,
    double availableWidth,
  ) {
    // 极窄大字时固定模型缩略图，右边初始显示编辑入口，横滑可读完整模型名。
    return Row(
      children: [
        Semantics(label: name, button: true, child: model),
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            reverse: true,
            child: Row(
              children: [
                ExcludeSemantics(
                  child: InkWell(
                    onTap: browseModels,
                    onLongPress: lock,
                    child: Container(
                      alignment: Alignment.center,
                      height: kMinInteractiveDimension,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Text(name),
                    ),
                  ),
                ),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    minWidth: max(0, availableWidth - kMinInteractiveDimension),
                  ),
                  child: editPrompt,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget parameterControls() {
    final computer = ref.watch(localGenerationProvider);
    final version = work.version(doc, computer);
    final base = version.parameters;
    final name =
        version.workflow?.canvas?.name ??
        version.base?.model ??
        binding?.model ??
        (work.model.isEmpty ? context.l10n.generation_model : work.model);
    final singleReference = mask == null && references.length == 1;
    final referenceSize = singleReference
        ? DecodedImageSize.readDeclaredSize(references.single)
        : null;
    final strip = mask == null && references.isNotEmpty
        ? ReferenceStrip(
            images: references,
            sourceSize: referenceSize,
            onRemove: (i) => action(_EditAction.removeReference, index: i),
            onReplace: (i) => action(_EditAction.reference, index: i),
          )
        : null;
    if (base == null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [parameterHeader(name), ?strip],
      );
    }
    final key = version.parameterKey;
    final saved = parameterEdits[key];
    final p = saved == null ? base : base.restore(saved);
    final l = context.l10n;
    final target = work;
    final current = parameterEdits;
    void apply(CreationParameters next) {
      if (!mounted ||
          target != work ||
          current != parameterEdits ||
          work.version(doc, computer).parameterKey != key) {
        return;
      }
      unawaited(changeParameters(key, next));
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        parameterHeader(
          name,
          lock: () => apply(p.toggle('model')),
          locked: p.locks.contains('model'),
        ),
        ?strip,
        CreationControls(
          parameters: p,
          sourceSize: singleReference
              ? referenceSize
              : (work.image.width, work.image.height),
          previousSeed: work.image.computerReceipt?.seed ?? work.metadata?.seed,
          onChanged: apply,
          reference: mask == null
              ? ReferenceButton(
                  count: references.length,
                  onPressed: () => action(_EditAction.reference),
                )
              : CreationShortcut(
                  label: l.studio_local,
                  icon: const Icon(Icons.gesture),
                  onPressed: () => action(_EditAction.mask),
                ),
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
