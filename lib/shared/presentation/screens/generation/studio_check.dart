part of 'studio_editor.dart';

extension _StudioCheck on _StudioEditorState {
  List<StudioIssue> get issues => [...doc.issues, ...advice.issues];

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
    final review = ref.read(studioReviewProvider);
    final list = issues;
    final edits = advice.edits;
    final ready = ref.watch(
      agentChatNotifierProvider.select((v) => v.routeReady),
    );
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 26),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '${l.studio_reviewLocal}   ${list.length}',
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            TextButton.icon(
              onPressed: () => ask(l.studio_review),
              icon: const Icon(Icons.auto_awesome, size: 17),
              label: Text(l.studio_ask),
            ),
          ],
        ),
        if (!ready)
          Text(
            l.studio_localOnly,
            style: const TextStyle(color: _muted, fontSize: 12),
          ),
        if (list.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Text(
              l.studio_noConflict,
              style: const TextStyle(fontSize: 16),
            ),
          ),
        if (list.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              l.studio_choose,
              style: const TextStyle(fontSize: 12, color: _muted),
            ),
          ),
        for (final item in list) issuePanel(item),
        if (edits.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(l.studio_suggestions, style: const TextStyle(color: _gold)),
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
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: review.preflight,
          onChanged: (v) {
            review.preflight = v;
            changed();
          },
          title: Text(
            '${l.studio_global} · ${l.studio_preflight}',
            style: const TextStyle(fontSize: 14),
          ),
        ),
      ],
    );
  }

  Widget issuePanel(StudioIssue item) {
    final l = context.l10n;
    final selected = choices[item.id];
    Widget term(StudioWord w, StudioWord other, int index) {
      final kept = selected == index || selected == 1;
      final restricted = isProtected(other);
      final source = work.fixed(w)
          ? l.promptToken_fixedTags
          : work.localEdit && work.instruction.words.any((v) => v.key == w.key)
          ? l.studio_patch
          : work.record.words.any((v) => v.key == w.key)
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
            color: kept ? const Color(0xff423522) : _paper,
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
                      children: [
                        Expanded(
                          child: Text(
                            '${side(w.field)} · $source #$position',
                            style: TextStyle(
                              fontSize: 11,
                              color: w.field.isEven
                                  ? _gold
                                  : const Color(0xffffb199),
                            ),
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
                      w.span.raw,
                      label: w.label,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: kept
                            ? _gold
                            : selected != null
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
      padding: const EdgeInsets.fromLTRB(10, 1, 10, 10),
      decoration: BoxDecoration(
        color: _surface,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${l.studio_issues.split(",")[item.kind.index]}  ·  ${scope(item.left.field)}  ·  ${groups[doc.group(item.left)]}',
                  style: const TextStyle(
                    color: _gold,
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
              ),
              TextButton(
                onPressed: () => choose(item.id, 1),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  foregroundColor: selected == 1 ? _gold : _muted,
                ),
                child: Text(l.studio_keep.split(',')[1]),
              ),
            ],
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              term(item.left, item.right, 0),
              const SizedBox(width: 7),
              term(item.right, item.left, 2),
            ],
          ),
          if (item.reason.isNotEmpty ||
              isProtected(item.left) ||
              isProtected(item.right))
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                [
                  if (item.reason.isNotEmpty) item.reason,
                  if (isProtected(item.left) || isProtected(item.right))
                    l.studio_readonly,
                ].join(' · '),
                style: const TextStyle(fontSize: 12, color: _muted),
              ),
            ),
        ],
      ),
    );
  }
}
