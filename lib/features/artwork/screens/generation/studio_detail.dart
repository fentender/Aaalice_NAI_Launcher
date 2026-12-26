part of 'studio_editor.dart';

/// 沿用原标签编辑器的分组、权重和禁用语法，按字符位置定位选中项。
StudioDraft? _editTags(
  StudioDraft source,
  int field,
  Iterable<StudioWord> words,
  void Function(TagEditorSession) action, {
  int? group,
  int Function(StudioWord)? matchGroup,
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
    return source.editField(
      field,
      text.text,
      group: group,
      matchGroup: matchGroup,
    );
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
    final ai = isPreset ? null : advice;
    final first = field ~/ 2 * 2;
    final allowed = widget.allowedSide;
    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 6, 18, 24),
      children: [
        for (final index in [first, first + 1])
          if (allowed == null || index % 2 == allowed) ...[
            Row(
              children: [
                Flexible(
                  child: Text(
                    side(index),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: doc.groupLocked(index, group)
                      ? l.creation_unlock
                      : l.studio_locked,
                  onPressed: () => update(doc.toggleGroup(index, group)),
                  icon: Icon(
                    doc.groupLocked(index, group)
                        ? Icons.lock
                        : Icons.lock_open,
                  ),
                ),
                if (!isPreset && selected.any((w) => w.field == index))
                  IconButton(
                    tooltip: l.studioPicker_preset,
                    icon: const Icon(Icons.bookmark_add_outlined),
                    onPressed: () =>
                        saveWords(selected.where((w) => w.field == index)),
                  ),
                IconButton(
                  tooltip: l.studioPicker_mine,
                  onPressed: () => pickTags(index, mine: true),
                  icon: const Icon(
                    Icons.bookmarks_outlined,
                    size: 20,
                    color: _muted,
                  ),
                ),
                if (selected.any((w) => w.field == index && !isProtected(w)))
                  IconButton(
                    tooltip: l.studioPicker_replace,
                    onPressed: doc.groupLocked(index, group)
                        ? null
                        : () => pickTags(index, replace: true),
                    icon: const Icon(Icons.swap_horiz),
                  ),
              ],
            ),
            Wrap(
              spacing: 7,
              runSpacing: 8,
              children: [
                for (final w in selected.where((w) => w.field == index))
                  chip(w),
                ActionChip(
                  key: ValueKey('studio-add-$index'),
                  shape: const StadiumBorder(),
                  onPressed: () => pickTags(index),
                  avatar: const Icon(Icons.add, size: 16),
                  backgroundColor: _surface,
                  label: Text(l.common_add),
                ),
              ],
            ),
            const SizedBox(height: 14),
          ],
        if (ai != null && ai.edits.isNotEmpty) ...[
          Text(l.studio_suggestions),
          for (final w in selected)
            if (ai.edits.containsKey(w.id) && !isProtected(w))
              ListTile(
                title: suggestion(w, ai.edits[w.id]!),
                trailing: const Icon(Icons.check, color: _gold),
                onTap: () => replaceWord(w, ai.edits[w.id]!),
              ),
        ],
      ],
    );
  }

  List<_WordOrigin> wordOrigins(StudioWord word) {
    final sources = doc.sources(word);
    if (sources.isEmpty) return const [];
    final presets = allPresets;
    return [
      for (final source in sources)
        (
          name:
              presets.where((p) => p.id == source.id).firstOrNull?.name ??
              context.l10n.studio_unknown,
          original: source.original,
          changed: source.changed,
          enabled: source.enabled,
        ),
    ];
  }

  String originText(StudioWord word, [List<_WordOrigin>? known]) {
    final l = context.l10n;
    return [
      for (final source in known ?? wordOrigins(word))
        [
          source.changed ? l.studio_override : l.studio_source,
          source.name,
          if (source.changed) '${source.original} → ${word.display}',
          source.enabled ? l.studio_used : l.tagMode_disable,
        ].join(' · '),
    ].join('\n');
  }

  Widget? originIcon(StudioWord word) {
    final sources = wordOrigins(word);
    if (sources.isEmpty) return null;
    return Tooltip(
      message: originText(word, sources),
      child: _originMark(
        sources.any((s) => s.changed),
        active: doc.active(word),
      ),
    );
  }

  Widget chip(StudioWord w) {
    final locked = isProtected(w);
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: locked ? const BorderSide(color: _gold) : BorderSide.none,
    );
    // 先留出锁和内边距，再按实际可用宽度换行。ActionChip 会按单行预估高度。
    return keepEditingWordVisible(
      w,
      Builder(
        builder: (ctx) {
          final colors = Theme.of(ctx).colorScheme;
          return Material(
            shape: shape,
            color: selectedWords.contains(w.id)
                ? colors.primaryContainer
                : controlSurfaceColor(colors),
            child: InkWell(
              customBorder: shape,
              onTap: () {
                if (multi) {
                  selectWord(w);
                } else {
                  editWord(w.field, w);
                }
              },
              onLongPress: isPreset ? null : () => selectWord(w),
              child: Container(
                constraints: const BoxConstraints(minHeight: 44),
                padding: const EdgeInsets.symmetric(
                  horizontal: 13,
                  vertical: 8,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (originIcon(w) case final icon?) ...[
                      icon,
                      const SizedBox(width: 4),
                    ],
                    if (locked) ...[
                      protectionIcon(w, _gold),
                      const SizedBox(width: 7),
                    ],
                    Flexible(
                      child: StudioTagLabel(
                        w.display,
                        label: w.label,
                        style: TextStyle(
                          color: doc.active(w)
                              ? colors.onSurface
                              : colors.onSurfaceVariant,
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
        },
      ),
    );
  }

  bool replaceWord(StudioWord w, String text) => update(
    _editTags(
      doc,
      w.field,
      [w],
      (editor) => editor.replaceLabel(editor.selected.single, text),
      group: doc.group(w),
    ),
  );

  void selectWord(StudioWord word) {
    refresh(() {
      multi = true;
      if (!selectedWords.add(word.id)) selectedWords.remove(word.id);
    });
  }

  Widget protectionIcon(StudioWord word, Color color) {
    if (fixed(word)) {
      return Icon(
        Icons.push_pin_outlined,
        size: 15,
        color: color,
        semanticLabel: context.l10n.studio_fixedSource,
      );
    }
    if (doc.locked(word)) {
      return Icon(Icons.lock_outline, size: 15, color: color);
    }
    return Icon(
      Icons.warning_amber_rounded,
      size: 17,
      color: Theme.of(context).colorScheme.error,
      semanticLabel: context.l10n.studio_syntaxWarning,
    );
  }

  Future<void> repairFragment(StudioWord word) async {
    final source = doc;
    final span = word.span;
    final repair = PromptEditDocument.repairBrackets(span);
    var text = span.raw;
    final l = context.l10n;
    final result = await showDialog<String>(
      context: panelContext,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(l.studio_syntaxWarning),
        content: TextFormField(
          initialValue: text,
          maxLines: null,
          decoration: InputDecoration(labelText: l.studio_raw),
          onChanged: (value) => text = value,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l.common_cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, ''),
            child: Text(l.common_delete),
          ),
          if (repair != null)
            TextButton(
              onPressed: () => Navigator.pop(ctx, repair),
              child: Text(l.studio_repairBrackets),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, text),
            child: Text(l.common_apply),
          ),
        ],
      ),
    );
    if (!mounted || result == null || source != doc || result == span.raw) {
      return;
    }
    update(source.repairFragment(word, result));
  }

  Future<void> editWord(int index, StudioWord word) async {
    cancelWordEdit();
    if (!word.span.complete && !fixed(word) && !doc.locked(word)) {
      return repairFragment(word);
    }
    final group = doc.group(word);
    final position = doc.words.indexOf(word);
    var current = word;
    var source = doc;
    final result = await showModalBottomSheet<_WordCommand>(
      context: panelContext,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: false,
      backgroundColor: sectionSurfaceColor(Theme.of(panelContext).colorScheme),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => _EditLabel(
        initial: word,
        group: groupName(group),
        groupKey: library?.groups.elementAtOrNull(group)?.category?.key,
        direction: side(index),
        sources: wordOrigins,
        locked: isProtected(word),
        protectionReason: fixed(word)
            ? context.l10n.studio_fixedSource
            : doc.groupLocked(index, group)
            ? context.l10n.studio_groupProtected
            : null,
        canLock: !fixed(word) && !doc.groupLocked(index, group),
        canClassify: library != null,
        editorLanguage: !detail && !checking,
        changeWeight: (weight) {
          if (!mounted || source != doc) return current;
          final next = _editTags(
            doc,
            index,
            [current],
            (editor) => TagEditorCommands(editor).adjustWeight(value: weight),
            group: group,
          );
          // 调权只改语法，不改词序。重新取该位置的词以使用新偏移、权重和来源键。
          if (update(next)) {
            source = doc;
            current = doc.words[position];
          }
          return current;
        },
        rate: () => rateWord(current),
      ),
    );
    if (!mounted || result == null || source != doc) return;
    switch (result.action) {
      case _WordAction.lock:
        update(doc.toggle(current));
      case _WordAction.enable:
        update(
          _editTags(doc, index, [
            current,
          ], (editor) => editor.toggleEnabled(editor.selected.toList())),
        );
      case _WordAction.replace:
        if (result.value != current.label) replaceWord(current, result.value);
      case _WordAction.delete:
        update(
          _editTags(doc, index, [current], (editor) => editor.deleteSelected()),
        );
      case _WordAction.classify:
        final id = await chooseGroup(index);
        if (mounted && id != null && source == doc) {
          update(doc.classify({current.key: id}));
        }
      case _WordAction.previous:
      case _WordAction.next:
        update(
          doc.shift(current, result.action == _WordAction.previous ? -1 : 1),
        );
    }
  }

  StudioResources resourcesFor(int group) => StudioResources(
    ref.read(secureStorageServiceProvider),
    group,
    library: library,
  );
  StudioResources get resources => resourcesFor(widget.group!);

  Future<void> rateWord(StudioWord word) async {
    final l = context.l10n;
    final limited = await showDialog<bool>(
      context: panelContext,
      builder: (ctx) => SimpleDialog(
        title: Text(l.studio_rating),
        children: [
          for (final restricted in [false, true])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, restricted),
              child: Text(restricted ? l.studio_restricted : l.studio_general),
            ),
        ],
      ),
    );
    if (mounted && limited != null) {
      await resourcesFor(doc.group(word)).rate(word.span.raw, limited);
    }
  }

  Future<void> pickTags(
    int index, {
    bool mine = false,
    int? category,
    bool replace = false,
  }) async {
    final group = category ?? widget.group!;
    if (doc.groupLocked(index, group)) {
      AppToast.warning(context, context.l10n.studio_protected);
      return;
    }
    final resources = resourcesFor(group);
    // 预设草稿的正向也不继承电脑画布或作品的固定词。
    final pc = isPreset ? null : ref.read(localGenerationProvider);
    final pinned =
        index.isEven &&
            pc != null &&
            (isCanvas ||
                pc.canvas.selection ==
                    work.image.computerReceipt?.canvas?.model)
        ? pc.canvas.pinnedTerms.map(PromptAudit.normalize).toSet()
        : const <String>{};
    final selection = StudioSelection(
      doc,
      index,
      group,
      (w) => isProtected(w) || pinned.contains(w.normalized),
    )..replace = replace;
    final theme = Theme.of(panelContext);
    final confirmed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => Theme(
          data: theme,
          child: _StudioPicker(
            selection: selection,
            resources: resources,
            category: groupName(group),
            side: side(index),
            mine: mine,
          ),
        ),
      ),
    );
    if (!mounted || confirmed != true || selection.source != doc) return;
    if (selection.current.any((word) => !word.span.complete)) {
      AppToast.warning(context, context.l10n.studioPicker_invalid);
      return;
    }
    final next = _editTags(doc, index, selection.deletions, (editor) {
      if (editor.selected.isNotEmpty) editor.deleteSelected();
      editor.insert(selection.insertion);
    }, group: group);
    if (update(next) && !isPreset) {
      if (mainEditor) {
        if (await persist()) await resources.remember(selection.picks.values);
      } else {
        pendingRecent.insertAll(0, selection.picks.values);
      }
    }
  }
}

typedef _WordOrigin = ({
  String name,
  String original,
  bool changed,
  bool enabled,
});

Widget _originMark(bool changed, {bool active = true}) => Icon(
  changed ? Icons.swap_horiz : Icons.layers_outlined,
  color: !active
      ? _muted
      : changed
      ? _gold
      : Colors.lightBlue.shade200,
  size: 16,
);

enum _WordAction { lock, enable, replace, delete, classify, previous, next }

typedef _WordCommand = ({_WordAction action, String value});

// 禁用标签保存的是转义后的整段内容。快捷修改与详情共用内层词的编辑范围。
extension _StudioEditableLabel on StudioWord {
  PromptEditSpan? get _disabledTerm => span.disabled
      ? PromptEditDocument.singleSelected(span.text, 0, span.text.length)
      : null;

  String get editableLabel => _disabledTerm?.label.trim() ?? label;

  String replacement(String value) {
    final inner = _disabledTerm;
    return inner == null
        ? value
        : span.text.replaceRange(inner.editStart, inner.editEnd, value);
  }
}

extension _StudioWordEditDock on _StudioEditorState {
  void startWordEdit(StudioWord word) {
    if (identical(editingWord, word)) return;
    _wordEditViewport = null;
    refresh(() => editingWord = word);
  }

  Widget keepEditingWordVisible(StudioWord word, Widget chip) =>
      identical(editingWord, word)
      ? KeyedSubtree(key: _editingAnchor, child: chip)
      : chip;

  void cancelWordEdit() {
    if (editingWord != null) refresh(() => editingWord = null);
  }

  Widget promptWithWordEditor(Widget browser) => LayoutBuilder(
    builder: (_, box) => Column(
      children: [
        Expanded(child: browser),
        if (editingWord != null) wordEditDock(box.maxHeight),
      ],
    ),
  );

  Widget wordEditDock(double height) {
    final word = editingWord!;
    if (_wordEditViewport != height) {
      _wordEditViewport = height;
      // 键盘与编辑面板只压缩浏览区；仅在选中词被挤到视口下方时补滚动。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !identical(editingWord, word)) return;
        if (_editingAnchor.currentContext case final anchor?) {
          unawaited(
            Scrollable.ensureVisible(
              anchor,
              alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
            ),
          );
        }
      });
    }
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: height * .74),
      child: _WordEditPanel(
        key: ObjectKey(word),
        original: word.editableLabel,
        cancel: cancelWordEdit,
        replace: (value) {
          if (identical(editingWord, word) &&
              doc.words.contains(word) &&
              !isProtected(word) &&
              replaceWord(word, word.replacement(value))) {
            cancelWordEdit();
          }
        },
      ),
    );
  }
}

class _WordEditPanel extends StatefulWidget {
  const _WordEditPanel({
    required super.key,
    required this.original,
    required this.cancel,
    required this.replace,
  });

  final String original;
  final VoidCallback cancel;
  final ValueChanged<String> replace;

  @override
  State<_WordEditPanel> createState() => _WordEditPanelState();
}

class _WordEditPanelState extends State<_WordEditPanel> {
  late final input = TextEditingController(text: widget.original);
  final focus = FocusNode();

  @override
  void dispose() {
    focus.dispose();
    input.dispose();
    super.dispose();
  }

  Future<void> pick() async {
    final result = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: false,
      backgroundColor: sectionSurfaceColor(Theme.of(context).colorScheme),
      builder: (_) => const _EditPrompt.pick(),
    );
    if (!mounted) return;
    if (result != null) {
      input.value = TextEditingValue(
        text: result,
        selection: TextSelection.collapsed(offset: result.length),
      );
    }
    focus.requestFocus();
  }

  Widget header(String text) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final title = Text(
      l.studio_editTag,
      textAlign: TextAlign.center,
      style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
    );
    final buttonStyle = TextButton.styleFrom(
      minimumSize: const Size(52, 44),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      textStyle: theme.textTheme.labelLarge,
    );
    final cancel = TextButton(
      key: const ValueKey('studio-inline-cancel'),
      style: buttonStyle,
      onPressed: widget.cancel,
      child: Text(l.common_cancel, softWrap: false),
    );
    final replace = TextButton(
      key: const ValueKey('studio-inline-replace'),
      style: buttonStyle.merge(
        TextButton.styleFrom(
          foregroundColor: theme.colorScheme.primary,
          backgroundColor: theme.colorScheme.primary.withValues(alpha: .12),
        ),
      ),
      onPressed: text == widget.original || !StudioSelection.isSingleTag(text)
          ? null
          : () => widget.replace(text),
      child: Text(l.studio_replace, softWrap: false),
    );
    return LayoutBuilder(
      builder: (ctx, box) {
        final style = theme.textTheme.labelLarge;
        final side = max(
          52.0,
          max(
                singleLineTextWidth(ctx, l.common_cancel, style),
                singleLineTextWidth(ctx, l.studio_replace, style),
              ) +
              20,
        );
        if (side * 2 + singleLineTextWidth(ctx, l.studio_editTag, title.style) >
            box.maxWidth) {
          return Column(
            children: [
              title,
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                children: [cancel, replace],
              ),
            ],
          );
        }
        return Row(
          children: [
            SizedBox(
              width: side,
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: cancel,
              ),
            ),
            Expanded(child: title),
            SizedBox(
              width: side,
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: replace,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget field(String text) {
    final l = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final corners = BorderRadius.circular(10);
    final largeText = MediaQuery.textScalerOf(context).scale(14) > 24;
    return TextField(
      key: const ValueKey('studio-inline-input'),
      controller: input,
      focusNode: focus,
      autofocus: true,
      textInputAction: TextInputAction.done,
      style: const TextStyle(fontSize: 16),
      decoration: InputDecoration(
        filled: true,
        fillColor: inputSurfaceFillColor(colors),
        enabledBorder: inputSurfaceBorder(colors, corners),
        focusedBorder: inputSurfaceBorder(colors, corners, focused: true),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 10,
        ),
        suffixIcon: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: l.common_clear,
              onPressed: text.isEmpty ? null : input.clear,
              icon: const Icon(Icons.close, size: 19),
            ),
            if (largeText)
              IconButton(
                tooltip: l.studio_pickFromLibrary,
                onPressed: pick,
                icon: const Icon(Icons.menu_book_outlined, size: 19),
              )
            else
              Tooltip(
                message: l.studio_pickFromLibrary,
                child: TextButton.icon(
                  onPressed: pick,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  icon: const Icon(Icons.menu_book_outlined, size: 17),
                  label: Text(l.nav_dictionary),
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Material(
    key: const ValueKey('studio-word-edit-panel'),
    color: sectionSurfaceColor(Theme.of(context).colorScheme),
    borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
    child: SingleChildScrollView(
      primary: false,
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
      child: ValueListenableBuilder(
        valueListenable: input,
        builder: (_, value, _) {
          final text = value.text.trim();
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 5,
            children: [
              header(text),
              field(value.text),
              _WordTranslation(input: input),
            ],
          );
        },
      ),
    ),
  );
}

class _WordTranslation extends ConsumerStatefulWidget {
  const _WordTranslation({required this.input, this.onTranslated});

  final TextEditingController input;
  final VoidCallback? onTranslated;

  @override
  ConsumerState<_WordTranslation> createState() => _WordTranslationState();
}

class _WordTranslationState extends ConsumerState<_WordTranslation> {
  late final _session = 'studio-tag-${identityHashCode(this)}';
  PromptAssistantService? _service;
  bool _english = true;
  bool _translating = false;

  @override
  void dispose() {
    if (_service case final service?) {
      unawaited(service.cancelCurrentTask(sessionId: _session));
    }
    super.dispose();
  }

  Future<void> _translate() async {
    final input = widget.input;
    final original = input.text;
    final source = original.trim();
    setState(() => _translating = true);
    try {
      final matches = await _dictionaryTranslations(source);
      if (!mounted || input.text != original) return;
      if (matches.length > 1) {
        AppToast.warning(context, context.l10n.tagMode_missingTranslation);
        return;
      }
      var translated = matches.singleOrNull;
      if (translated == null) {
        final service = ref.read(promptAssistantServiceProvider);
        _service = service;
        final result = StringBuffer();
        await for (final chunk in service.translatePrompt(
          source,
          sessionId: _session,
          targetLanguage: _english ? 'English' : 'Simplified Chinese',
        )) {
          if (!chunk.done) result.write(chunk.delta);
        }
        translated = result.toString().trim();
      }
      if (!mounted || input.text != original) return;
      if (!StudioSelection.isSingleTag(translated)) {
        AppToast.warning(context, context.l10n.studioPicker_invalid);
        return;
      }
      input.value = TextEditingValue(
        text: translated,
        selection: TextSelection.collapsed(offset: translated.length),
      );
      widget.onTranslated?.call();
    } on Object catch (error, stack) {
      AppLogger.e('Tag translation failed', error, stack, 'Studio');
      if (mounted && input.text == original) {
        AppToast.error(
          context,
          context.l10n.promptAssistant_requestFailed(error),
        );
      }
    } finally {
      _service = null;
      if (mounted) setState(() => _translating = false);
    }
  }

  Future<Set<String>> _dictionaryTranslations(String source) async {
    if (!_english) {
      final translation =
          studioGlossary[PromptAudit.normalize(source)] ??
          await ref.read(tagTranslationLookupProvider).translate(source);
      return translation == null ? const {} : {translation};
    }
    final glossaryMatches = {
      for (final entry in studioGlossary.entries)
        if (entry.value == source) entry.key,
    };
    if (glossaryMatches.isNotEmpty) return glossaryMatches;

    final query = CompletionQuery(
      fullText: source,
      cursorPosition: source.length,
      token: source,
      replacementRange: TextReplacementRange(start: 0, end: source.length),
      existingTags: const {},
      limit: 20,
      locale: 'zh',
    );
    if (!query.isChinese) return const {};
    final matches = await ref
        .read(tagCatalogRepositoryProvider)
        .searchTranslations(query);
    return {
      for (final match in matches)
        if (match.translation == source)
          match.canonicalTag.replaceAll('_', ' '),
    };
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ValueListenableBuilder(
      valueListenable: widget.input,
      builder: (_, value, _) => Wrap(
        spacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          TextButton.icon(
            onPressed: !_translating && StudioSelection.isSingleTag(value.text)
                ? _translate
                : null,
            icon: _translating
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.translate, size: 18),
            label: Text(l.promptAssistant_translate),
          ),
          DropdownButton<bool>(
            value: _english,
            underline: const SizedBox.shrink(),
            onChanged: _translating
                ? null
                : (value) => setState(() => _english = value!),
            items: [
              DropdownMenuItem(value: true, child: Text(l.scheme_en)),
              DropdownMenuItem(value: false, child: Text(l.scheme_zh)),
            ],
          ),
        ],
      ),
    );
  }
}

class _EditPrompt extends ConsumerStatefulWidget {
  const _EditPrompt(this.original);
  const _EditPrompt.pick() : original = null;

  final String? original;

  @override
  ConsumerState<_EditPrompt> createState() => _EditPromptState();
}

class _EditPromptState extends ConsumerState<_EditPrompt> {
  late final input = TextEditingController(text: widget.original);
  final search = TextEditingController();
  String? selectedId;

  @override
  void dispose() {
    input.dispose();
    search.dispose();
    super.dispose();
  }

  Widget header() {
    final l = context.l10n;
    final theme = Theme.of(context);
    final value = input.text.trim();
    final changed =
        value != widget.original!.trim() && StudioSelection.isSingleTag(value);
    final style = theme.textTheme.labelLarge?.copyWith(fontSize: 14);
    final title = Text(
      l.studio_editTag,
      style: theme.textTheme.titleMedium?.copyWith(
        fontSize: 17,
        fontWeight: FontWeight.w700,
      ),
      textAlign: TextAlign.center,
    );
    final cancel = TextButton(
      onPressed: () => Navigator.pop(context),
      style: TextButton.styleFrom(
        foregroundColor: theme.colorScheme.onSurfaceVariant,
        textStyle: style,
        alignment: Alignment.centerLeft,
        minimumSize: const Size(48, 40),
        padding: EdgeInsets.zero,
      ),
      child: Text(l.common_cancel),
    );
    final replace = FilledButton(
      style: FilledButton.styleFrom(
        minimumSize: const Size(58, 34),
        textStyle: style?.copyWith(fontWeight: FontWeight.w600),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        backgroundColor: theme.colorScheme.primary,
        foregroundColor: theme.colorScheme.onPrimary,
        disabledBackgroundColor: Colors.transparent,
        disabledForegroundColor: theme.colorScheme.onSurface.withValues(
          alpha: .52,
        ),
      ),
      onPressed: changed ? () => Navigator.pop(context, value) : null,
      child: Text(l.studio_replace, textAlign: TextAlign.center),
    );
    return LayoutBuilder(
      builder: (ctx, box) {
        final side = max(
          58.0,
          max(
            singleLineTextWidth(ctx, l.common_cancel, style),
            singleLineTextWidth(
                  ctx,
                  l.studio_replace,
                  style?.copyWith(fontWeight: FontWeight.w600),
                ) +
                10,
          ),
        );
        if (side * 2 +
                singleLineTextWidth(ctx, l.studio_editTag, title.style) +
                40 >
            box.maxWidth) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: title,
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 4,
                  children: [cancel, replace],
                ),
              ),
            ],
          );
        }
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              SizedBox(
                width: side,
                child: Align(alignment: Alignment.centerLeft, child: cancel),
              ),
              Expanded(child: title),
              SizedBox(
                width: side,
                child: Align(alignment: Alignment.centerRight, child: replace),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget field(TextEditingController controller, {required bool searching}) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final corners = BorderRadius.circular(11);
    void changed(String value) {
      setState(() {
        if (!searching) selectedId = null;
      });
    }

    return TextField(
      key: ValueKey(searching ? 'studio-word-search' : 'studio-word-input'),
      autofocus: widget.original == null,
      controller: controller,
      onChanged: changed,
      textInputAction: searching
          ? TextInputAction.search
          : TextInputAction.done,
      maxLines: searching ? 1 : 4,
      minLines: 1,
      style: theme.textTheme.bodyLarge?.copyWith(fontSize: searching ? 15 : 16),
      decoration: InputDecoration(
        isDense: true,
        hintText: searching
            ? l.tagLibraryPicker_searchHint
            : l.studio_originalWord,
        hintMaxLines: 1,
        prefixIcon: Icon(
          searching ? Icons.search : Icons.edit_outlined,
          size: 19,
        ),
        prefixIconColor: colors.onSurfaceVariant,
        suffixIcon: controller.text.isEmpty
            ? null
            : IconButton(
                tooltip: l.common_clear,
                icon: const Icon(Icons.close, size: 18),
                color: colors.onSurfaceVariant,
                onPressed: () {
                  controller.clear();
                  changed('');
                },
              ),
        filled: true,
        fillColor: searching
            ? controlSurfaceColor(colors)
            : inputSurfaceFillColor(colors),
        enabledBorder: inputSurfaceBorder(colors, corners),
        focusedBorder: inputSurfaceBorder(colors, corners, focused: true),
      ),
    );
  }

  Widget matches() {
    if (search.text.trim().isEmpty) return const SizedBox.shrink();
    final entries = ref
        .read(aliasResolverServiceProvider.notifier)
        .searchEntries(search.text)
        .where((entry) => StudioSelection.isSingleTag(entry.content));
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Column(
      children: [
        for (final (i, entry) in entries.indexed) ...[
          if (i > 0)
            Divider(
              height: 4,
              indent: 8,
              endIndent: 8,
              color: colors.onSurface.withValues(alpha: .1),
            ),
          Material(
            color: selectedId == entry.id
                ? colors.primary.withValues(alpha: .09)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(11),
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              selected: selectedId == entry.id,
              selectedColor: colors.onSurface,
              selectedTileColor: Colors.transparent,
              contentPadding: const EdgeInsets.symmetric(horizontal: 12),
              minVerticalPadding: 6,
              minTileHeight: 48,
              title: Text(
                entry.name,
                style: theme.textTheme.bodyLarge?.copyWith(
                  fontSize: 15,
                  color: colors.onSurface,
                ),
              ),
              subtitle: Text(
                entry.content,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontSize: 13,
                  color: colors.onSurfaceVariant,
                ),
              ),
              trailing: selectedId == entry.id
                  ? Icon(Icons.check, color: colors.primary, size: 20)
                  : null,
              onTap: () {
                if (widget.original == null) {
                  Navigator.pop(context, entry.content);
                  return;
                }
                FocusScope.of(context).unfocus();
                setState(() {
                  selectedId = entry.id;
                  input.text = entry.content;
                });
              },
            ),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return _WordSheet(
      children: [
        const SizedBox(height: 4),
        if (widget.original != null) header(),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.original != null) ...[
                field(input, searching: false),
                _WordTranslation(
                  input: input,
                  onTranslated: () => setState(() => selectedId = null),
                ),
                Divider(
                  height: 32,
                  color: theme.colorScheme.onSurface.withValues(alpha: .14),
                ),
              ],
              Text(
                context.l10n.studio_pickFromLibrary,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              field(search, searching: true),
              const SizedBox(height: 6),
              matches(),
            ],
          ),
        ),
      ],
    );
  }
}

class _WordSheet extends StatelessWidget {
  const _WordSheet({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(top: 12, bottom: 18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: Theme.of(
                    context,
                  ).colorScheme.onSurface.withValues(alpha: .32),
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ),
            ...children,
          ],
        ),
      ),
    ),
  );
}

class _EditLabel extends StatefulWidget {
  const _EditLabel({
    required this.initial,
    required this.group,
    required this.groupKey,
    required this.direction,
    required this.sources,
    required this.changeWeight,
    required this.locked,
    required this.canLock,
    required this.protectionReason,
    required this.canClassify,
    required this.editorLanguage,
    required this.rate,
  });

  final StudioWord initial;
  final String group, direction;
  final String? groupKey;
  final List<_WordOrigin> Function(StudioWord) sources;
  final StudioWord Function(double) changeWeight;
  final bool locked, canLock, canClassify, editorLanguage;
  final String? protectionReason;
  final VoidCallback rate;

  @override
  State<_EditLabel> createState() => _EditLabelState();
}

class _EditLabelState extends State<_EditLabel> {
  late StudioWord word = widget.initial;
  double get currentWeight =>
      PromptWeightEditing.parseWeightSyntax(word.span.text).weight;
  late double weight = currentWeight;
  bool showSources = false;
  bool editing = false;

  void finish(_WordAction action, [String? replacement]) {
    Navigator.pop<_WordCommand>(context, (
      action: action,
      value: replacement ?? word.label,
    ));
  }

  Future<void> editPrompt() async {
    // 详情和编辑共用一层遮罩。返回详情时保留来源展开和滚动位置。
    setState(() => editing = true);
    final replacement = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: false,
      barrierColor: Colors.transparent,
      backgroundColor: sectionSurfaceColor(Theme.of(context).colorScheme),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (_) => _EditPrompt(word.editableLabel),
    );
    if (!mounted) return;
    if (replacement == null) {
      setState(() => editing = false);
      return;
    }
    finish(_WordAction.replace, word.replacement(replacement));
  }

  void changeWeight(double value) {
    final updated = widget.changeWeight(value);
    setState(() {
      word = updated;
      weight = currentWeight;
    });
  }

  Widget more() {
    final l = context.l10n;
    return PopupMenuButton<VoidCallback>(
      tooltip: l.nav_more,
      icon: const Icon(Icons.more_horiz),
      onSelected: (action) => action(),
      itemBuilder: (ctx) => [
        if (!widget.locked) ...[
          PopupMenuItem(
            value: () => finish(_WordAction.previous),
            child: Text(l.tagMode_movePrevious),
          ),
          PopupMenuItem(
            value: () => finish(_WordAction.next),
            child: Text(l.tagMode_moveNext),
          ),
        ],
        PopupMenuItem(value: widget.rate, child: Text(l.studio_rating)),
      ],
    );
  }

  Widget header() {
    final l = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final label = word.editableLabel;
    final titleStyle = theme.textTheme.titleLarge?.copyWith(
      color: colors.onSurface,
      fontSize: 20,
      fontWeight: FontWeight.w700,
      height: 1.25,
    );
    return StudioTranslations(
      labels: [label],
      editorLanguage: widget.editorLanguage,
      child: Builder(
        builder: (ctx) {
          final translation = StudioTranslations.of(ctx)?.values[label]?.text;
          final translated =
              translation != null &&
              translation.isNotEmpty &&
              translation != label;
          final name = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (translated) Text(translation, style: titleStyle),
              Row(
                children: [
                  Flexible(
                    child: Text(
                      label,
                      style: translated
                          ? theme.textTheme.bodyMedium?.copyWith(
                              color: colors.onSurfaceVariant,
                            )
                          : titleStyle,
                    ),
                  ),
                  if (!widget.locked) ...[
                    const SizedBox(width: 8),
                    Icon(
                      Icons.edit_outlined,
                      size: 17,
                      color: colors.onSurfaceVariant,
                    ),
                  ],
                ],
              ),
            ],
          );
          return Row(
            children: [
              Expanded(
                child: widget.locked
                    ? name
                    : Tooltip(
                        message: l.studio_editPrompt,
                        child: InkWell(
                          key: const ValueKey('studio-word-edit'),
                          onTap: editPrompt,
                          child: Container(
                            constraints: const BoxConstraints(minHeight: 48),
                            alignment: AlignmentDirectional.centerStart,
                            child: name,
                          ),
                        ),
                      ),
              ),
              IconButton(
                tooltip: l.common_favorite,
                onPressed: () => AddToLibraryDialog.show(
                  context,
                  defaultName: word.label,
                  content: word.span.raw,
                ),
                icon: const Icon(Icons.favorite_border),
              ),
              more(),
            ],
          );
        },
      ),
    );
  }

  Widget metadata() {
    final l = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final style = Theme.of(
      context,
    ).textTheme.bodyMedium?.copyWith(color: colors.onSurface);
    final sources = widget.sources(word);
    final sourceName = sources.isEmpty
        ? ''
        : sources.length == 1
        ? sources.first.name
        : '${sources.first.name} +${sources.length - 1}';
    final buttonStyle = TextButton.styleFrom(
      foregroundColor: colors.onSurfaceVariant,
      padding: EdgeInsets.zero,
      minimumSize: const Size(44, 44),
    );
    Widget attribute(
      String label,
      _WordAction action,
      bool available, {
      bool icon = false,
    }) {
      final editable = !widget.locked && available;
      final content = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon) ...[
            Icon(
              widget.groupKey == 'clothing' ||
                      widget.group == l.studio_group_outfit
                  ? Icons.checkroom_outlined
                  : Icons.category_outlined,
              size: 18,
              color: colors.onSurfaceVariant,
            ),
            const SizedBox(width: 6),
          ],
          Text(label, style: style),
          if (editable) const Icon(Icons.expand_more, size: 16),
        ],
      );
      if (!editable) return content;
      return TextButton(
        style: buttonStyle,
        onPressed: () => finish(action),
        child: content,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (ctx, box) {
            final textWidth =
                singleLineTextWidth(ctx, widget.group, style) +
                (word.field.isOdd
                    ? singleLineTextWidth(ctx, widget.direction, style) + 4
                    : 0) +
                (sources.isEmpty
                    ? 0
                    : singleLineTextWidth(ctx, sourceName, style) + 28);
            // 短标签优先完整显示，先收起分类装饰，再收窄两侧空白。
            final remaining = box.maxWidth - textWidth - 16;
            final showArrow = sources.isNotEmpty && remaining >= 28;
            final inset = ((remaining - (showArrow ? 20 : 0)) / 2).clamp(
              4.0,
              16.0,
            );
            return SingleChildScrollView(
              padding: EdgeInsets.symmetric(horizontal: inset),
              scrollDirection: Axis.horizontal,
              child: ConstrainedBox(
                constraints: BoxConstraints(minWidth: box.maxWidth - inset * 2),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  spacing: 4,
                  children: [
                    Row(
                      spacing: 4,
                      children: [
                        attribute(
                          widget.group,
                          _WordAction.classify,
                          widget.canClassify,
                          icon: remaining >= (showArrow ? 76 : 56),
                        ),
                        if (word.field.isOdd)
                          Text(widget.direction, style: style),
                      ],
                    ),
                    if (sources.isNotEmpty)
                      Semantics(
                        expanded: showSources,
                        child: TextButton.icon(
                          style: buttonStyle,
                          onPressed: () =>
                              setState(() => showSources = !showSources),
                          icon: themeOrigin(sources),
                          label: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(sourceName, style: style),
                              if (showArrow) ...[
                                const SizedBox(width: 4),
                                Icon(
                                  showSources
                                      ? Icons.expand_less
                                      : Icons.expand_more,
                                  size: 16,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
        if (showSources)
          for (final source in sources)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                [
                  if (sources.length > 1) source.name,
                  '${l.studio_originalWord}　${source.original}',
                  if (!source.enabled || sources.length > 1)
                    source.enabled ? l.studio_used : l.tagMode_disable,
                ].join(' · '),
                style: style,
              ),
            ),
      ],
    );
  }

  Widget themeOrigin(List<_WordOrigin> sources) {
    final changed = sources.any((source) => source.changed);
    final colors = Theme.of(context).colorScheme;
    if (colors.brightness == Brightness.dark) return _originMark(changed);
    return Icon(
      changed ? Icons.swap_horiz : Icons.layers_outlined,
      color: changed ? colors.primary : colors.onSurfaceVariant,
      size: 16,
    );
  }

  Widget actions() {
    final l = context.l10n;
    final theme = Theme.of(context);
    final options = [
      if (widget.canLock)
        (
          _WordAction.lock,
          widget.locked ? Icons.lock_open_outlined : Icons.lock_outline,
          widget.locked ? l.creation_unlock : l.studio_locked,
        ),
      if (!widget.locked) ...[
        (
          _WordAction.enable,
          word.span.disabled
              ? Icons.visibility_outlined
              : Icons.visibility_off_outlined,
          word.span.disabled ? l.tagMode_enable : l.tagMode_disable,
        ),
        (_WordAction.delete, Icons.delete_outline, l.common_delete),
      ],
    ];
    if (widget.protectionReason case final reason?) return Text(reason);
    if (options.isEmpty) return const SizedBox.shrink();
    final style = theme.textTheme.labelMedium;
    return LayoutBuilder(
      builder: (ctx, box) {
        var requiredWidth = kMinInteractiveDimension;
        for (final (_, _, label) in options) {
          requiredWidth = max(
            requiredWidth,
            singleLineTextWidth(ctx, label, style) + 2,
          );
        }
        final room = box.maxWidth - requiredWidth * options.length;
        final gap = (room / (options.length + 1)).clamp(4.0, 8.0);
        final gaps = gap * (options.length - 1);
        final inset = ((room - gaps) / 2).clamp(4.0, 16.0);
        final width = max(
          requiredWidth,
          (box.maxWidth - inset * 2 - gaps) / options.length,
        );
        return SingleChildScrollView(
          padding: EdgeInsets.symmetric(horizontal: inset),
          scrollDirection: Axis.horizontal,
          child: Row(
            spacing: gap,
            children: [
              for (final (action, icon, label) in options)
                SizedBox(
                  width: width,
                  child: Tooltip(
                    message: label,
                    excludeFromSemantics: true,
                    child: TextButton(
                      onPressed: () => finish(action),
                      style: TextButton.styleFrom(
                        backgroundColor:
                            theme.colorScheme.surfaceContainerHighest,
                        minimumSize: const Size(48, 66),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(11),
                        ),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        foregroundColor: theme.colorScheme.onSurface,
                        iconColor: theme.colorScheme.onSurface,
                        textStyle: style,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(icon, size: 21),
                          const SizedBox(height: 4),
                          Text(label),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget weightControl() {
    final label = context.l10n.tagMode_weight;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final style = theme.textTheme.bodyMedium?.copyWith(fontSize: 15);
    final valueStyle = style?.copyWith(fontWeight: FontWeight.w600);
    String displayWeight(double value) => value.toStringAsFixed(2);
    final slider = SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: 4,
        activeTrackColor: colors.primary,
        thumbColor: colors.primary,
      ),
      child: NamedSlider(
        label: label,
        valueText: displayWeight,
        min: 0.1,
        max: 3,
        divisions: 58,
        value: weight.clamp(0.1, 3.0),
        onChanged: widget.locked ? null : (v) => setState(() => weight = v),
        onChangeEnd: widget.locked ? null : changeWeight,
      ),
    );
    return LayoutBuilder(
      builder: (ctx, box) {
        // 先给滑轨和读数留出空间，长译名或放大字号时仅将标签移到上方。
        final value = displayWeight(weight);
        final available =
            box.maxWidth -
            singleLineTextWidth(ctx, label, style) -
            singleLineTextWidth(ctx, value, valueStyle);
        final stacked = available < kMinInteractiveDimension * 3;
        final title = Text(label, style: style);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (stacked) title,
            Row(
              children: [
                if (!stacked) title,
                Expanded(child: slider),
                Text(value, style: valueStyle),
              ],
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Offstage(
      offstage: editing,
      child: _WordSheet(
        children: [
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: header(),
          ),
          const SizedBox(height: 8),
          Divider(
            height: 1,
            indent: 16,
            endIndent: 16,
            color: colors.onSurface.withValues(alpha: .14),
          ),
          metadata(),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: weightControl(),
          ),
          const SizedBox(height: 8),
          actions(),
        ],
      ),
    );
  }
}
