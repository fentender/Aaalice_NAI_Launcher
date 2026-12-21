part of 'studio_editor.dart';

class _StudioPicker extends ConsumerStatefulWidget {
  const _StudioPicker({
    required this.selection,
    required this.resources,
    required this.category,
    required this.scope,
    required this.side,
    required this.mine,
  });
  final StudioSelection selection;
  final StudioResources resources;
  final String category, scope, side;
  final bool mine;
  @override
  ConsumerState<_StudioPicker> createState() => _StudioPickerState();
}

enum _Source { browse, mine, recent, ai }

class _StudioPickerState extends ConsumerState<_StudioPicker> {
  late final selection = widget.selection;
  late final resources = widget.resources;
  late final assistant = ref.read(promptAssistantServiceProvider);
  late final sessionId = 'studio-picker-${identityHashCode(this)}';
  late _Source source = widget.mine || selection.group == 6
      ? _Source.mine
      : _Source.browse;
  final input = TextEditingController();
  final goal = TextEditingController();
  int section = 0;
  bool reveal = false, busy = false, ready = false, failed = false;
  String? aiStatus;
  List<String> suggestions = [];
  List<List<String>> sections = [];
  late final translations = PromptTranslationController(
    ref.read(tagTranslationLookupProvider),
  );
  Set<String> hidden = {};

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    final catalog = ref.read(tagCatalogRepositoryProvider);
    final data = selection.group < 6
        ? ref.read(studioCatalogProvider(selection.group).future)
        : null;
    try {
      await resources.load();
      final lists = await data ?? <List<String>>[];
      final records = await catalog.recordsByCanonicalTag(
        selection.current.map((w) => w.normalized.replaceAll(' ', '_')),
      );
      if (!mounted) return;
      hidden = resources.hidden;
      selection.identifyEditable(
        {...lists.expand((l) => l), ...records.keys.map(PromptAudit.normalize)}
          ..removeAll(hidden),
      );
      setState(() {
        sections = lists;
        ready = true;
      });
    } catch (_) {
      if (mounted) setState(() => failed = true);
      rethrow;
    }
    translate();
  }

  void translate() {
    translations.update(
      [
        ...sections.expand((l) => l),
        ...resources.recent,
        ...resources.saved,
        ...resources.restricted,
        ...suggestions,
      ].where((v) => !studioGlossary.containsKey(PromptAudit.normalize(v))),
      immediate: true,
    );
  }

  @override
  void dispose() {
    if (busy) unawaited(assistant.cancelCurrentTask(sessionId: sessionId));
    if (ready) translations.dispose();
    input.dispose();
    goal.dispose();
    super.dispose();
  }

  String? translation(String raw) =>
      studioGlossary[PromptAudit.normalize(raw)] ??
      translations.values[raw]?.text;

  bool visible(String raw) =>
      reveal ||
      hidden.isEmpty ||
      !StudioSelection.keys(raw).any(hidden.contains);

  void toggle(String raw) {
    FocusScope.of(context).unfocus();
    final l = context.l10n;
    if (!visible(raw)) {
      AppToast.warning(context, l.studio_restricted);
      return;
    }
    final error = selection.toggle(raw);
    if (error != null) {
      AppToast.warning(
        context,
        error == StudioPickError.invalid
            ? l.studioPicker_invalid
            : l.studioPicker_conflict,
      );
      return;
    }
    setState(() {});
  }

  Future<void> recommend() async {
    FocusScope.of(context).unfocus();
    final l = context.l10n;
    final config = ref.read(promptAssistantConfigProvider);
    if (!config.enabled || !config.providers.any((p) => p.enabled)) {
      setState(() => aiStatus = l.studioPicker_offline);
      return;
    }
    setState(() {
      busy = true;
      aiStatus = null;
      suggestions = [];
    });
    try {
      final result = await assistant.suggestStudioTags(
        sessionId: sessionId,
        category: widget.category,
        scope: widget.scope,
        side: widget.side,
        current: [
          for (final w in selection.current)
            if (selection.source.group(w) == selection.group &&
                !w.span.disabled &&
                visible(w.label))
              w.label,
        ],
        goal: goal.text.trim(),
      );
      if (!mounted) return;
      setState(() {
        suggestions = result.map(PromptAudit.normalize).toSet().toList();
        if (suggestions.isEmpty) aiStatus = l.studioPicker_empty;
      });
      translate();
    } on StateError {
      if (mounted) setState(() => aiStatus = l.studioPicker_offline);
    } on FormatException {
      if (mounted) setState(() => aiStatus = l.studioPicker_failed);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final side = selection.field.isEven ? _gold : const Color(0xffefac98);
    return Scaffold(
      backgroundColor: _paper,
      appBar: AppBar(
        backgroundColor: _paper,
        foregroundColor: Colors.white,
        titleSpacing: 0,
        title: Text(
          '${widget.category} · ${widget.scope} · ${widget.side}',
          style: TextStyle(fontSize: 16, color: side),
        ),
        actions: [
          if (hidden.isNotEmpty)
            IconButton(
              tooltip: l.studioPicker_show,
              icon: Icon(
                reveal ? Icons.visibility : Icons.visibility_off_outlined,
                color: reveal ? _gold : _muted,
              ),
              onPressed: () => setState(() {
                reveal = !reveal;
                if (!reveal) selection.picks.removeWhere((_, v) => !visible(v));
              }),
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Expanded(
              child: !ready
                  ? Center(
                      child: failed
                          ? Text(l.studioPicker_failed)
                          : const CircularProgressIndicator(),
                    )
                  : ListenableBuilder(
                      listenable: translations,
                      builder: (_, _) => body(),
                    ),
            ),
            if (ready && MediaQuery.viewInsetsOf(context).bottom == 0) footer(),
          ],
        ),
      ),
    );
  }

  Widget body() {
    final l = context.l10n;
    final query = PromptAudit.normalize(input.text);
    final names = selection.group == 6
        ? <String>[]
        : l.studioPicker_sections.split('|')[selection.group].split(',');
    final tabs = {
      if (names.isNotEmpty) _Source.browse: l.studioPicker_browse,
      _Source.mine: l.studioPicker_mine,
      _Source.recent: l.studioPicker_recent,
      _Source.ai: l.studioPicker_ai,
    };
    final items = candidates(query);
    final local = source == _Source.mine
        ? [
            for (final raw in [
              ...resources.saved,
              if (reveal) ...resources.restricted,
            ])
              if (items.containsKey(raw) &&
                  !selection.selected.containsAll(StudioSelection.keys(raw)) &&
                  !selection.retained.containsAll(StudioSelection.keys(raw)))
                raw,
          ]
        : const <String>[];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: CustomScrollView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          SliverList.list(
            children: [
              Wrap(
                spacing: 4,
                children: [
                  for (final entry in tabs.entries)
                    tab(
                      entry.value,
                      source == entry.key,
                      () => setState(() {
                        source = entry.key;
                        input.clear();
                        FocusScope.of(context).unfocus();
                      }),
                      primary: true,
                    ),
                ],
              ),
              const SizedBox(height: 8),
              if (source == _Source.ai)
                ...aiControls()
              else ...[
                search(),
                if (local.isNotEmpty)
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      icon: const Icon(Icons.casino_outlined),
                      label: Text(l.onlineGallery_random),
                      onPressed: () =>
                          toggle(local[Random().nextInt(local.length)]),
                    ),
                  ),
                if (query.isNotEmpty)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.add, color: _gold),
                    title: Text(l.studioPicker_custom),
                    subtitle: Text(input.text),
                    onTap: () => toggle(input.text.trim()),
                  ),
                if (source == _Source.browse && query.isEmpty) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (var i = 0; i < names.length; i++)
                        tab(
                          names[i],
                          i == section,
                          () => setState(() => section = i),
                        ),
                    ],
                  ),
                ],
              ],
              const SizedBox(height: 14),
              if (items.isEmpty && source != _Source.ai)
                Center(
                  child: Text(
                    l.studioPicker_empty,
                    style: const TextStyle(color: _muted),
                  ),
                ),
            ],
          ),
          rows(items),
          const SliverToBoxAdapter(child: SizedBox(height: 16)),
        ],
      ),
    );
  }

  Widget tab(
    String label,
    bool active,
    VoidCallback select, {
    bool primary = false,
  }) => Material(
    color: primary
        ? Colors.transparent
        : active
        ? const Color(0xff473824)
        : _surface,
    borderRadius: BorderRadius.circular(14),
    child: InkWell(
      onTap: select,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        constraints: BoxConstraints(minHeight: primary ? 42 : 38),
        padding: EdgeInsets.symmetric(
          horizontal: primary ? 8 : 12,
          vertical: 9,
        ),
        decoration: primary && active
            ? const BoxDecoration(
                border: Border(bottom: BorderSide(color: _gold, width: 2)),
              )
            : null,
        child: Text(
          label,
          style: TextStyle(
            color: active ? _gold : _muted,
            fontSize: primary ? 14 : 13,
            fontWeight: active ? FontWeight.bold : FontWeight.normal,
          ),
        ),
      ),
    ),
  );

  Widget search() => TextField(
    controller: input,
    onChanged: (_) => setState(() {}),
    textInputAction: TextInputAction.search,
    onSubmitted: (_) => FocusScope.of(context).unfocus(),
    decoration: InputDecoration(
      filled: true,
      fillColor: _surface,
      hintText: context.l10n.studioPicker_hint,
      hintStyle: const TextStyle(fontSize: 13, color: _muted),
      prefixIcon: const Icon(Icons.search, color: _muted),
      suffixIcon: input.text.isEmpty
          ? null
          : IconButton(
              icon: const Icon(Icons.clear),
              onPressed: () => setState(input.clear),
            ),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(15),
        borderSide: BorderSide.none,
      ),
    ),
  );

  List<Widget> aiControls() => [
    TextField(
      controller: goal,
      decoration: InputDecoration(hintText: context.l10n.studioPicker_goal),
    ),
    TextButton.icon(
      onPressed: busy ? null : recommend,
      icon: const Icon(Icons.auto_awesome, color: _gold),
      label: Text(
        context.l10n.studioPicker_request,
        style: const TextStyle(color: _gold),
      ),
    ),
    if (busy) const LinearProgressIndicator(),
    if (aiStatus != null)
      Text(aiStatus!, style: const TextStyle(color: _muted)),
  ];

  Map<String, String> candidates(String query) {
    final entries = <String, String>{};
    void add(String raw, [String? name]) {
      if (raw.isEmpty || !visible(raw)) return;
      final caption = name ?? translation(raw) ?? '';
      if (query.isNotEmpty &&
          !PromptAudit.normalize('$caption $raw').contains(query)) {
        return;
      }
      entries.putIfAbsent(raw, () => caption);
    }

    switch (source) {
      case _Source.browse:
        (query.isEmpty ? sections[section] : sections.expand((v) => v)).forEach(
          add,
        );
      case _Source.mine:
        resources.saved.forEach(add);
        if (reveal) resources.restricted.forEach(add);
        final library = ref.watch(
          tagLibraryPageNotifierProvider.select((s) => s.entries),
        );
        for (final e in library) {
          if (e.isFavorite) add(e.content, e.name);
        }
        for (final e in library) {
          if (!e.isFavorite) add(e.content, e.name);
        }
      case _Source.recent:
        resources.recent.forEach(add);
      case _Source.ai:
        suggestions.forEach(add);
    }
    return entries;
  }

  Widget rows(Map<String, String> items) {
    final list = items.entries.toList();
    final chosen = selection.selected;
    final retained = selection.retained;
    final columns =
        source == _Source.mine ||
            MediaQuery.sizeOf(context).width < 300 ||
            MediaQuery.textScalerOf(context).scale(14) > 18
        ? 1
        : 2;
    return SliverList.builder(
      itemCount: (list.length / columns).ceil(),
      itemBuilder: (_, row) {
        final i = row * columns;
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(
            children: [
              for (var j = 0; j < columns; j++) ...[
                if (j != 0) const SizedBox(width: 8),
                Expanded(
                  child: i + j >= list.length
                      ? const SizedBox.shrink()
                      : tile(list[i + j], chosen, retained),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget tile(
    MapEntry<String, String> e,
    Set<String> chosen,
    Set<String> retained,
  ) {
    final keys = StudioSelection.keys(e.key);
    final active = keys.isNotEmpty && chosen.containsAll(keys);
    final fixed = keys.isNotEmpty && retained.containsAll(keys);
    final color = active
        ? _gold
        : fixed
        ? _muted
        : Colors.white;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: BorderSide(color: active ? _gold : Colors.white12),
    );
    return Material(
      shape: shape,
      color: active ? const Color(0xff413323) : _surface,
      child: InkWell(
        customBorder: shape,
        onTap: fixed ? null : () => toggle(e.key),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      e.value.isEmpty ? e.key : e.value,
                      style: TextStyle(
                        fontSize: 14,
                        color: color,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 3),
                    if (e.value.isEmpty)
                      PromptTranslationLabel(
                        value: translations.values[e.key],
                        onRetry: translations.retry,
                      )
                    else
                      Text(
                        e.key,
                        style: const TextStyle(fontSize: 12, color: _muted),
                      ),
                  ],
                ),
              ),
              if (fixed)
                Text(
                  context.l10n.studioPicker_current,
                  style: const TextStyle(fontSize: 11, color: _muted),
                )
              else
                Icon(
                  active ? Icons.check_circle : Icons.add_circle_outline,
                  size: 18,
                  color: active ? _gold : _muted,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget footer() {
    final l = context.l10n;
    final values = selection.picks.values;
    final enabled =
        values.isNotEmpty &&
        (selection.insertion.isNotEmpty || selection.deletions.isNotEmpty);
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
      decoration: const BoxDecoration(
        color: Color(0xff1b1c21),
        border: Border(top: BorderSide(color: Colors.white12)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (values.isNotEmpty)
            SizedBox(
              height: 46,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  Center(
                    child: Text(
                      '${l.studioPicker_selected} ${values.length}  ',
                      style: const TextStyle(color: _gold),
                    ),
                  ),
                  for (final v in values)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: InputChip(
                        label: Text(translation(v) ?? v),
                        onDeleted: () => toggle(v),
                      ),
                    ),
                ],
              ),
            ),
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Wrap(
                  spacing: 6,
                  children: [
                    tab(
                      l.studio_append,
                      !selection.replace,
                      () => setState(() {
                        selection.replace = false;
                        selection.picks.removeWhere(
                          (_, v) => selection.existing.contains(
                            PromptAudit.normalize(v),
                          ),
                        );
                      }),
                    ),
                    if (selection.removable.isNotEmpty)
                      tab(
                        l.studioPicker_replace,
                        selection.replace,
                        () => setState(() => selection.replace = true),
                      ),
                  ],
                ),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    foregroundColor: _gold,
                    padding: const EdgeInsets.symmetric(horizontal: 5),
                  ),
                  label: Text(l.studioPicker_preset),
                  onPressed: values.isEmpty
                      ? null
                      : () => AddToLibraryDialog.show(
                          context,
                          name:
                              '${widget.category} · ${translation(values.first) ?? values.first}',
                          content: values.join(', '),
                        ),
                  icon: const Icon(Icons.bookmark_add_outlined, size: 18),
                ),
              ],
            ),
          ),
          if (selection.replace)
            Align(
              alignment: Alignment.centerLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 56),
                child: SingleChildScrollView(
                  child: Text(
                    '${l.studioPicker_remove} · ${selection.deletions.map((w) => w.label).join(', ')}',
                    style: const TextStyle(color: _gold),
                  ),
                ),
              ),
            ),
          const SizedBox(height: 4),
          SizedBox(
            width: double.infinity,
            child: StudioButton(
              onPressed: enabled ? () => Navigator.pop(context, true) : null,
              child: Text(
                '${l.common_confirm} · ${selection.replace ? l.studio_replace : l.studio_append} (${values.length})',
              ),
            ),
          ),
        ],
      ),
    );
  }
}
