part of 'studio_editor.dart';

extension _StudioCheck on _StudioEditorState {
  List<StudioIssue> get issues => [...doc.issues, ...advice.issues];
  Future<void> openCheck() async {
    if (!flush() || !await persist() || !mounted) return;
    final l = context.l10n;
    final current = doc, target = _work;
    final model = reviewModel;
    final review = ref.read(studioReviewProvider);
    final terms = resourcesFor(0);
    await terms.load();
    if (!mounted || doc != current || _work != target) return;
    final request = review.request(
      reviewTarget,
      model,
      current,
      l.studio_review,
      hidden: terms.hidden,
      recorded: (_work?.record ?? original).words.map((w) => w.key).toSet(),
      fixed: doc.words.where(fixed).map((w) => w.key).toSet(),
    );
    final chat = ref.read(agentChatNotifierProvider.notifier);
    await chat.ensureInitialized();
    if (!mounted || doc != current || _work != target) return;
    if (ref.read(agentChatNotifierProvider).routeReady) {
      await sendInstruction(request, only: const []);
    }
    if (!mounted ||
        _work != target ||
        current != doc ||
        model != (reviewModel)) {
      return;
    }
    final result = advice;
    result.edits.removeWhere(
      (_, value) => terms.hidden.contains(PromptAudit.normalize(value)),
    );
    await presentReview(current, target, supplied: result);
  }

  Future<bool> presentReview(
    StudioDraft current,
    StudioWork? target, {
    StudioAdvice? supplied,
  }) async {
    final result = await showStudioForm<StudioDraft>(
      context: panelContext,
      expandCompact: true,
      builder: (_, scroll) => StudioEditor(
        work: target,
        checking: true,
        initial: current,
        reviewResult: supplied,
        openChat: widget.openChat,
      ),
    );
    if (mounted && result != null && current == doc && target == _work) {
      return update(result) && await persist();
    }
    return false;
  }

  void adopt() {
    final ai = advice;
    refresh(() {
      for (final issue in issues) {
        final side = ai.suggested[issue.id];
        if (side == null ||
            side == 0 && isProtected(issue.right) ||
            side == 2 && isProtected(issue.left)) {
          continue;
        }
        choices[issue.id] = side;
      }
      for (final w in doc.words) {
        if (ai.edits.containsKey(w.id) && !isProtected(w)) choices[w.id] = 1;
      }
    });
  }

  bool resolve() {
    final keep = <String>{}, drop = <String>{};
    for (final item in issues) {
      final choice = choices[item.id];
      if (choice == null) continue;
      (choice == 2 ? drop : keep).add(item.left.id);
      (choice == 0 ? drop : keep).add(item.right.id);
    }
    final replacements = advice.edits;
    final edits = doc.words.where((w) => choices.containsKey(w.id));
    if (drop.any(keep.contains) ||
        edits.any(
          (w) => drop.contains(w.id) || !replacements.containsKey(w.id),
        )) {
      AppToast.warning(context, context.l10n.studio_incompatible);
      return false;
    }
    var next = doc;
    for (var i = 0; i < doc.fields.length; i++) {
      final remove = doc.words.where(
        (w) => w.field == i && drop.contains(w.id),
      );
      final replace = edits.where((w) => w.field == i).toList();
      if (remove.isEmpty && replace.isEmpty) continue;
      if (remove.any(isProtected) || replace.any(isProtected)) {
        return update(null);
      }
      // 从后向前替换，保持前面标签的原文偏移。再按叶序删除，避免相同词误删其他分组。
      final edited = _editTags(next, i, [...remove, ...replace], (editor) {
        final leaves = editor.leaves.toList();
        final order = {
          for (final e in leaves.asMap().entries) e.value.span.start: e.key,
        };
        for (final w in replace.reversed) {
          editor.replaceLabel(
            leaves[order[w.span.start]!].id,
            replacements[w.id]!,
          );
        }
        if (remove.isNotEmpty) {
          final current = editor.leaves.toList();
          editor.setSelection(
            remove.map((w) => current[order[w.span.start]!].id),
          );
          editor.deleteSelected();
        }
      });
      if (edited == null) return update(null);
      next = edited;
    }
    return update(next);
  }

  Widget checkPanel() {
    final l = context.l10n;
    final list = issues;
    final edits = advice.edits;
    final ready = ref.watch(
      agentChatNotifierProvider.select((v) => v.routeReady),
    );
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 26),
      children: [
        if (widget.initial == null && ready)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => ask(l.studio_review),
              child: Text(l.studio_ask),
            ),
          ),
        if (widget.initial != null)
          Row(
            children: [
              Expanded(
                flex: 3,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    style: TextButton.styleFrom(padding: EdgeInsets.zero),
                    onPressed: () => Navigator.pop(context),
                    child: Text(l.common_close, textAlign: TextAlign.center),
                  ),
                ),
              ),
              Expanded(
                flex: 4,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.auto_awesome, size: 16, color: _gold),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        l.studio_check,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                flex: 3,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    style: TextButton.styleFrom(padding: EdgeInsets.zero),
                    onPressed: choices.isEmpty || saving ? null : () => save(),
                    child: Text(l.common_apply, textAlign: TextAlign.center),
                  ),
                ),
              ),
            ],
          ),
        StudioPromptTabs(
          labels: [
            for (final (i, title) in l.studio_reviewTabs.split(',').indexed)
              '$title ${i == 2 ? edits.length : list.where((e) => i == 1 ? e.kind == StudioIssueKind.duplicate : e.kind != StudioIssueKind.duplicate).length}',
          ],
          active: checkTab,
          choose: (i) => refresh(() => checkTab = i),
        ),
        if (!ready)
          Text(
            l.studio_localOnly,
            style: const TextStyle(color: _muted, fontSize: 12),
          ),
        if (list.isEmpty && edits.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Text(
              l.studio_noIssues,
              style: const TextStyle(fontSize: 16),
            ),
          ),
        for (final item in list)
          if (checkTab == 1
              ? item.kind == StudioIssueKind.duplicate
              : checkTab == 0 && item.kind != StudioIssueKind.duplicate)
            issuePanel(item),
        if (checkTab == 2 && edits.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(l.studio_suggestions),
          for (final word in doc.words)
            if (edits.containsKey(word.id) && !isProtected(word))
              CheckboxListTile(
                key: ValueKey('edit-${word.id}'),
                value: choices.containsKey(word.id),
                onChanged: (_) => choose(word.id, 1),
                contentPadding: EdgeInsets.zero,
                title: suggestion(word, edits[word.id]!),
                subtitle: Text('${scope(word.field)} · ${side(word.field)}'),
              ),
        ],
        const SizedBox(height: 12),
        Text(
          l.studio_exact,
          style: const TextStyle(fontSize: 12, color: _muted),
        ),
        if (widget.initial != null)
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            children: [
              TextButton(
                onPressed: advice.suggested.isEmpty && edits.isEmpty
                    ? null
                    : adopt,
                child: Text(l.studio_adopt),
              ),
              FilledButton(
                onPressed: choices.isEmpty || saving ? null : () => save(),
                child: Text(l.common_apply),
              ),
            ],
          ),
        ...requestDetails(),
      ],
    );
  }

  List<Widget> requestDetails() {
    final l = context.l10n;
    final v = _work?.version(doc, ref.read(localGenerationProvider));
    final old = _work?.record ?? original;
    final modes = {
      'fast': l.creation_fast,
      'daily': l.creation_daily,
      'fine': l.creation_fine,
    };
    final parameters = isCanvas
        ? ref
              .read(localGenerationProvider)
              .canvasParameters(
                ref.read(imageWorkflowControllerProvider),
                ref.read(generationParamsNotifierProvider),
              )
        : v!.parameters;
    return [
      ExpansionTile(
        title: Text(l.studio_changes),
        children: [
          for (final word in doc.words)
            if (doc.sources(word).any((s) => s.changed))
              ListTile(title: Text(originText(word))),
          for (final i in doc.fields.asMap().keys)
            ListTile(
              title: Text('${scope(i)} · ${side(i)}'),
              subtitle: Text(
                [
                  for (final w in doc.words.where((w) => w.field == i))
                    '${old.words.any((o) => o.key == w.key) ? l.studio_unchanged : "+"} ${groupName(doc.group(w))} · ${w.span.raw}',
                  for (final w in old.words.where(
                    (w) =>
                        w.field == i && !doc.words.any((o) => o.key == w.key),
                  ))
                    '− ${w.span.raw}',
                ].join('\n'),
              ),
            ),
        ],
      ),
      ExpansionTile(
        title: Text(l.studio_request),
        children: [
          ListTile(
            title: Text(v?.workflow?.name ?? v?.base?.model ?? reviewModel),
            subtitle: Text(
              [
                if (parameters != null) ...[
                  if (modes[parameters.mode] case final mode?) mode,
                  if (parameters.width != null && parameters.height != null)
                    '${parameters.width} × ${parameters.height}',
                  for (final e in parameters.values.entries)
                    if (e.key != 'width' && e.key != 'height')
                      '${creationParameterName(context, parameters, e.key)} ${e.value}',
                ],
                if (references.isNotEmpty)
                  '${l.studio_ref} ×${references.length}',
              ].join(' · '),
            ),
          ),
          for (final (i, s) in doc.effectiveFields.indexed)
            ListTile(
              title: Text('${scope(i)} · ${side(i)}'),
              subtitle: Text(s),
            ),
          for (final p in allPresets)
            if (doc.links[p.id]?.enabled == true)
              ListTile(
                title: Text(p.name),
                subtitle: Text(doc.linkedTerms(p.id).join(' ')),
              ),
        ],
      ),
    ];
  }

  Widget issuePanel(StudioIssue item) {
    final l = context.l10n;
    final selected = choices[item.id];
    Widget term(StudioWord w, StudioWord other, int index) {
      final kept = selected == index || selected == 1;
      final restricted = isProtected(other);
      final providers = allPresets
          .where((p) => doc.links[p.id]?.current.contains(w.key) == true)
          .map((p) => p.name);
      final source = providers.isNotEmpty
          ? providers.join(' · ')
          : fixed(w)
          ? l.promptToken_fixedTags
          : !isCanvas &&
                work.localEdit &&
                work.instruction.words.any((v) => v.key == w.key)
          ? l.studio_patch
          : !isCanvas && work.record.words.any((v) => v.key == w.key)
          ? work.parent == null
                ? l.studio_record
                : l.studio_parent
          : l.studio_work;
      final position =
          doc.words.where((v) => v.field == w.field).toList().indexOf(w) + 1;
      return Expanded(
        child: Semantics(
          selected: kept,
          button: true,
          enabled: !restricted,
          hint: restricted
              ? l.studio_protected
              : l.studio_keep.split(',')[index],
          child: Material(
            color: kept
                ? Theme.of(context).colorScheme.surfaceContainerHighest
                : _paper,
            shape: RoundedRectangleBorder(
              side: BorderSide(color: kept ? _gold : Colors.white10),
              borderRadius: BorderRadius.circular(12),
            ),
            child: InkWell(
              key: ValueKey('keep-${item.id}-$index'),
              borderRadius: BorderRadius.circular(12),
              onTap: restricted ? null : () => choose(item.id, index),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      spacing: 4,
                      children: [
                        Expanded(
                          child: Text(
                            '${scope(w.field)} · ${side(w.field)} · $source #$position',
                            style: const TextStyle(fontSize: 11, color: _muted),
                          ),
                        ),
                        if (isProtected(w))
                          const Icon(
                            Icons.lock_outline,
                            size: 14,
                            color: _gold,
                          ),
                        if (kept)
                          const Icon(
                            Icons.check_circle,
                            size: 16,
                            color: _gold,
                          ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    StudioTagLabel(
                      w.display,
                      label: w.label,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: selected != null && !kept
                            ? _muted
                            : Colors.white,
                        decoration: selected != null && !kept
                            ? TextDecoration.lineThrough
                            : null,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.only(top: 9),
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 2),
      decoration: BoxDecoration(
        color: _surface,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            groupName(doc.group(item.left)),
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          if (item.reason.isNotEmpty ||
              item.kind != StudioIssueKind.suggested ||
              isProtected(item.left) ||
              isProtected(item.right))
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                [
                  if (item.reason.isNotEmpty)
                    item.reason
                  else if (item.kind == StudioIssueKind.duplicate)
                    l.studio_duplicate
                  else
                    l.studio_impact,
                  if (isProtected(item.left) || isProtected(item.right))
                    l.studio_readonly,
                ].join(' · '),
                style: const TextStyle(fontSize: 13, color: _muted),
              ),
            ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              term(item.left, item.right, 0),
              const SizedBox(width: 7),
              term(item.right, item.left, 2),
            ],
          ),
          Align(
            alignment: Alignment.centerRight,
            child: Semantics(
              selected: selected == 1,
              child: TextButton(
                onPressed: () => choose(item.id, 1),
                style: TextButton.styleFrom(
                  foregroundColor: selected == 1 ? _gold : _muted,
                ),
                child: Text(l.studio_keepAll),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
