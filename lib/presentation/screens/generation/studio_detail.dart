part of 'studio_editor.dart';

/// 沿用原标签编辑器的分组、权重和禁用语法，按字符位置定位选中项。
StudioDraft? _editTags(
  StudioDraft source,
  int field,
  Iterable<StudioWord> words,
  void Function(TagEditorSession) action, {
  int? group,
}) {
  final text = TextEditingController(text: source.fields[field]);
  final editor = TagEditorSession(text);
  try {
    final starts = words.map((w) => w.span.start).toSet();
    final ids = editor.leaves
        .where((t) => starts.contains(t.span.start))
        .map((t) => t.id)
        .toList();
    if (ids.length != starts.length) return null;
    editor.setSelection(ids);
    action(editor);
    final next = source.replaceField(field, text.text);
    if (next == null || group == null) return next;
    final old = source.words.map((w) => w.key).toSet();
    return next.classify({
      for (final w in next.words)
        if (!old.contains(w.key) && w.field == field) w.key: group,
    });
  } finally {
    editor.dispose();
    text.dispose();
  }
}

extension _StudioDetail on _StudioEditorState {
  Widget detailPanel() {
    final l = context.l10n;
    final group = widget.group!;
    final selected = doc.words.where((w) => doc.group(w) == group);
    final ai = advice;
    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 6, 18, 24),
      children: [
        if (doc.fields.length > 2) scopePicker(),
        for (final index in [field, field + 1]) ...[
          Row(
            children: [
              Text(
                side(index),
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: index.isEven ? _gold : const Color(0xffefac98),
                ),
              ),
              const Spacer(),
              IconButton(
                tooltip: l.tagLibrary_addToLibrary,
                onPressed: () => library(index),
                icon: const Icon(
                  Icons.bookmarks_outlined,
                  size: 20,
                  color: _muted,
                ),
              ),
            ],
          ),
          Wrap(
            spacing: 7,
            runSpacing: 8,
            children: [
              for (final w in selected.where((w) => w.field == index)) chip(w),
              ActionChip(
                shape: const StadiumBorder(),
                onPressed: () => editWord(index),
                avatar: const Icon(Icons.add, size: 16, color: _gold),
                backgroundColor: _surface,
                side: const BorderSide(color: Color(0xff6f5636)),
                label: Text(l.common_add, style: const TextStyle(color: _gold)),
              ),
            ],
          ),
          const SizedBox(height: 14),
        ],
        if (ai.edits.isNotEmpty) Text(l.studio_suggestions),
        for (final w in selected)
          if (ai.edits.containsKey(w.id) && !isProtected(w))
            ListTile(
              title: suggestion(w, ai.edits[w.id]!),
              trailing: const Icon(Icons.check, color: _gold),
              onTap: () => replaceWord(w, ai.edits[w.id]!),
            ),
      ],
    );
  }

  Widget chip(StudioWord w) {
    final locked = isProtected(w);
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: BorderSide(color: locked ? _gold : Colors.white12),
    );
    // 先留出锁和内边距，再按实际可用宽度换行。ActionChip 会按单行预估高度。
    return Material(
      shape: shape,
      color: _surface,
      child: InkWell(
        customBorder: shape,
        onTap: () => editWord(w.field, w),
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (locked) ...[
                const Icon(Icons.lock_outline, size: 15, color: _gold),
                const SizedBox(width: 7),
              ],
              Flexible(
                child: StudioTagLabel(
                  w.span.raw,
                  label: w.label,
                  style: TextStyle(
                    color: w.span.disabled ? _muted : Colors.white,
                    fontSize: 13,
                    decoration: w.span.disabled
                        ? TextDecoration.lineThrough
                        : null,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void replaceWord(StudioWord w, String text) => update(
    _editTags(
      doc,
      w.field,
      [w],
      (editor) => editor.replaceLabel(editor.selected.single, text),
      group: doc.group(w),
    ),
  );

  Future<void> editWord(int index, [StudioWord? word]) async {
    final l = context.l10n;
    final label = word?.label ?? '';
    final pc = ref.read(localGenerationProvider);
    final value = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      backgroundColor: _surface,
      builder: (ctx) => _EditLabel(
        initial: label,
        title: '${groups[widget.group!]}  ·  ${side(index)}',
        locked: word != null && isProtected(word),
        actions: word == null
            ? []
            : [
                if (!work.fixed(word) && word.span.complete)
                  IconButton(
                    tooltip: l.studio_locked,
                    icon: Icon(
                      doc.locked(word) ? Icons.lock : Icons.lock_open,
                      color: _gold,
                    ),
                    onPressed: () {
                      Navigator.pop(ctx);
                      update(doc.toggle(word));
                    },
                  ),
                if (!isProtected(word)) ...[
                  for (final step in [-0.1, 0.1])
                    TextButton(
                      onPressed: () {
                        Navigator.pop(ctx);
                        update(
                          _editTags(
                            doc,
                            index,
                            [word],
                            (editor) => TagEditorCommands(
                              editor,
                            ).adjustWeight(step: step),
                            group: widget.group,
                          ),
                        );
                      },
                      child: Text(step < 0 ? '−0.1' : '+0.1'),
                    ),
                  IconButton(
                    tooltip: word.span.disabled
                        ? l.tagMode_enable
                        : l.tagMode_disable,
                    icon: Icon(
                      word.span.disabled
                          ? Icons.visibility_off
                          : Icons.visibility_outlined,
                    ),
                    onPressed: () {
                      Navigator.pop(ctx);
                      update(
                        _editTags(
                          doc,
                          index,
                          [word],
                          (editor) =>
                              editor.toggleEnabled(editor.selected.toList()),
                          group: widget.group,
                        ),
                      );
                    },
                  ),
                  IconButton(
                    tooltip: l.common_delete,
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () {
                      Navigator.pop(ctx);
                      update(
                        _editTags(doc, index, [
                          word,
                        ], (editor) => editor.deleteSelected()),
                      );
                    },
                  ),
                ],
                IconButton(
                  tooltip: l.tagLibrary_addToLibrary,
                  icon: const Icon(Icons.bookmark_add_outlined),
                  onPressed: () => AddToLibraryDialog.show(
                    ctx,
                    name: label,
                    content: word.span.raw,
                  ),
                ),
                TextButton(
                  onPressed: () => library(index, save: word.span.raw),
                  child: Text(l.studio_rating),
                ),
                if (index.isEven &&
                    pc.usesComputer &&
                    pc.selection == work.image.computerReceipt?.canvas?.model)
                  IconButton(
                    tooltip: '${l.studio_pin} · ${l.studio_global}',
                    icon: Icon(
                      pc.pinnedTerms.contains(word.span.raw)
                          ? Icons.push_pin
                          : Icons.push_pin_outlined,
                    ),
                    onPressed: () {
                      pc.toggleTerm(word.span.raw);
                      Navigator.pop(ctx);
                    },
                  ),
              ],
      ),
    );
    if (!mounted || value == null || value == label) return;
    if (word != null) {
      replaceWord(word, value);
    } else {
      appendWord(index, value);
    }
  }

  void appendWord(int index, String value) => update(
    _editTags(
      doc,
      index,
      [],
      (editor) => editor.insert(value),
      group: widget.group,
    ),
  );

  Future<void> library(int index, {String? save}) async {
    const key = 'studio.localResources';
    final storage = ref.read(secureStorageServiceProvider);
    final raw = await storage.read(key);
    if (!mounted) return;
    final data = raw == null
        ? <String, dynamic>{}
        : jsonDecode(raw) as Map<String, dynamic>;
    final group = widget.group!;
    final l = context.l10n;
    List<String> terms(String name) =>
        (data[name] as List? ?? const []).cast<String>();
    if (save != null) {
      final restricted = await showDialog<bool>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: Text(l.studio_rating),
          children: [
            for (final r in [false, true])
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, r),
                child: Text(r ? l.studio_restricted : l.studio_general),
              ),
          ],
        ),
      );
      if (restricted == null) return;
      for (final k in ['$group', 'restricted.$group']) {
        data[k] = [
          if (k.startsWith('restricted.') == restricted) save,
          ...terms(k).where((v) => v != save),
        ];
      }
      await storage.write(key, jsonEncode(data));
      return;
    }
    var reveal = false;
    final value = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: _surface,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) {
          final available = [
            ...terms('$group'),
            if (reveal) ...terms('restricted.$group'),
          ];
          return SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                ListTile(
                  leading: const Icon(Icons.search),
                  title: Text(l.studio_expanded),
                  onTap: () async {
                    final found = await searchStudioLibrary(ctx, ref);
                    if (ctx.mounted && found != null) Navigator.pop(ctx, found);
                  },
                ),
                SwitchListTile(
                  value: reveal,
                  title: Text(l.studio_restricted),
                  onChanged: (v) => refresh(() => reveal = v),
                ),
                if (available.isNotEmpty)
                  IconButton(
                    icon: const Icon(Icons.casino_outlined),
                    onPressed: () => Navigator.pop(
                      ctx,
                      available[Random().nextInt(available.length)],
                    ),
                  ),
                for (final v in available)
                  ListTile(title: Text(v), onTap: () => Navigator.pop(ctx, v)),
              ],
            ),
          );
        },
      ),
    );
    if (mounted && value != null) appendWord(index, value);
  }
}

class _EditLabel extends ConsumerStatefulWidget {
  const _EditLabel({
    required this.initial,
    required this.title,
    required this.actions,
    required this.locked,
  });
  final String initial, title;
  final List<Widget> actions;
  final bool locked;
  @override
  ConsumerState<_EditLabel> createState() => _EditLabelState();
}

class _EditLabelState extends ConsumerState<_EditLabel> {
  late final input = TextEditingController(text: widget.initial);
  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.title,
                style: const TextStyle(color: _gold, fontSize: 16),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: input,
                readOnly: widget.locked,
                autofocus: !widget.locked,
                minLines: 1,
                maxLines: 4,
                decoration: InputDecoration(
                  hintText: l.common_add,
                  suffixIcon: widget.locked
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.search),
                          onPressed: () async {
                            final result = await searchStudioLibrary(
                              context,
                              ref,
                            );
                            if (mounted && result != null) input.text = result;
                          },
                        ),
                ),
              ),
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                children: widget.actions,
              ),
              if (!widget.locked)
                StudioButton(
                  finish: StudioFinish.soft,
                  onPressed: () {
                    final value = input.text.trim();
                    if (value.isNotEmpty) Navigator.pop(context, value);
                  },
                  child: Text(
                    widget.initial.isEmpty ? l.common_add : l.studio_replace,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
