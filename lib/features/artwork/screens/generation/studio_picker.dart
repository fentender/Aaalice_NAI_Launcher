part of 'studio_editor.dart';

class _StudioPicker extends ConsumerStatefulWidget {
  const _StudioPicker({
    required this.selection,
    required this.resources,
    required this.category,
    required this.side,
    required this.mine,
    required this.savePreset,
  });
  final StudioSelection selection;
  final StudioResources resources;
  final String category, side;
  final bool mine;
  final Future<void> Function(List<String>) savePreset;
  @override
  ConsumerState<_StudioPicker> createState() => _StudioPickerState();
}

enum _Source { browse, recent, favorites, mine }

class _StudioPickerState extends ConsumerState<_StudioPicker> {
  late final selection = widget.selection;
  late final resources = widget.resources;
  late final groups =
      (selection.source.library as StudioLibrary?)?.groups
          .elementAtOrNull(selection.group)
          ?.sections ??
      const <StudioSectionTerms>[];
  late _Source source = widget.mine ? _Source.mine : _Source.browse;
  final input = TextEditingController();
  int? section = 0;
  bool reveal = false, ready = false, failed = false;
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
    try {
      await resources.load();
      final lists = [for (final g in groups) g.terms];
      final records = await catalog.recordsByCanonicalTag(
        selection.current.map((w) => w.normalized.replaceAll(' ', '_')),
      );
      if (!mounted) return;
      hidden = resources.hidden;
      selection.identifyEditable(
        {
          ...lists.expand((l) => l).map(PromptAudit.normalize),
          ...records.keys.map(PromptAudit.normalize),
        }..removeAll(hidden),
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
      ].where((v) => !studioGlossary.containsKey(PromptAudit.normalize(v))),
      immediate: true,
    );
  }

  @override
  void dispose() {
    if (ready) translations.dispose();
    input.dispose();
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

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: _paper,
      appBar: AppBar(
        backgroundColor: _paper,
        foregroundColor: colors.onSurface,
        titleSpacing: 0,
        title: Text(
          '${widget.category} · ${widget.side}',
          style: const TextStyle(fontSize: 16),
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
    final names = [
      for (final section in groups)
        section.group == null
            ? section.name
            : l.randomTagGroupName(section.group!),
    ];
    final tabs = {
      _Source.browse: l.common_category,
      _Source.recent: l.studio_recent,
      _Source.favorites: l.common_favorite,
      _Source.mine: l.nav_dictionary,
    };
    final items = candidates(query);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: CustomScrollView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          SliverList.list(
            children: [
              search(),
              StudioPromptTabs(
                labels: tabs.values.toList(),
                active: tabs.keys.toList().indexOf(source),
                choose: (i) => setState(() {
                  source = tabs.keys.elementAt(i);
                  input.clear();
                  FocusScope.of(context).unfocus();
                }),
              ),
              const Divider(height: 1),
              if (query.isNotEmpty)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.add),
                  title: Text(l.studioPicker_custom),
                  subtitle: Text(input.text),
                  onTap: () => toggle(input.text.trim()),
                ),
              if (source == _Source.browse && query.isEmpty) ...[
                const SizedBox(height: 10),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      if (names.length > 1)
                        tab(
                          l.showroom_all,
                          section == null,
                          () => setState(() => section = null),
                        ),
                      for (var i = 0; i < names.length; i++)
                        tab(
                          names[i],
                          i == section,
                          () => setState(() => section = i),
                        ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 14),
              if (items.isEmpty)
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

  Widget tab(String label, bool active, VoidCallback select) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      selected: active,
      button: true,
      child: Material(
        color: active
            ? colors.surfaceContainerHighest
            : colors.surfaceContainer,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          onTap: select,
          borderRadius: BorderRadius.circular(14),
          child: Container(
            constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            child: Text(
              label,
              style: TextStyle(
                color: active ? colors.onSurface : colors.onSurfaceVariant,
                fontSize: 13,
                fontWeight: active ? FontWeight.bold : FontWeight.normal,
              ),
            ),
          ),
        ),
      ),
    );
  }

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
        if (sections.isNotEmpty) {
          final current = section;
          final terms = query.isEmpty && current != null
              ? sections[current]
              : sections.expand((v) => v);
          terms.forEach(add);
        }
      case _Source.favorites:
      case _Source.mine:
        resources.saved.forEach(add);
        if (reveal) resources.restricted.forEach(add);
        final library = ref.watch(
          tagLibraryPageNotifierProvider.select((s) => s.entries),
        );
        for (final e in library) {
          if (e.isFavorite || source == _Source.mine) add(e.content, e.name);
        }
      case _Source.recent:
        resources.recent.forEach(add);
    }
    return entries;
  }

  Widget rows(Map<String, String> items) {
    final list = items.entries.toList();
    final chosen = selection.selected;
    final retained = selection.retained;
    final columns =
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
    final colors = Theme.of(context).colorScheme;
    final color = fixed ? colors.onSurfaceVariant : colors.onSurface;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: BorderSide(color: active ? colors.primary : colors.outlineVariant),
    );
    return Material(
      shape: shape,
      color: active ? colors.surfaceContainerHighest : colors.surfaceContainer,
      child: InkWell(
        customBorder: shape,
        onTap: fixed ? null : () => toggle(e.key),
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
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
                    if (e.value.isNotEmpty ||
                        !RegExp(r'[\u3400-\u9fff]').hasMatch(e.key))
                      const SizedBox(height: 3),
                    if (e.value.isEmpty &&
                        !RegExp(r'[\u3400-\u9fff]').hasMatch(e.key))
                      PromptTranslationLabel(
                        value: translations.values[e.key],
                        onRetry: translations.retry,
                      )
                    else if (e.value.isNotEmpty)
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
                  color: active ? colors.primary : colors.onSurfaceVariant,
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
                      style: const TextStyle(color: _muted),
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
                    padding: const EdgeInsets.symmetric(horizontal: 5),
                  ),
                  label: Text(l.studioPicker_preset),
                  onPressed: values.isEmpty
                      ? null
                      : () => widget.savePreset(values.toList()),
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
                    style: const TextStyle(color: _muted),
                  ),
                ),
              ),
            ),
          const SizedBox(height: 4),
          SizedBox(
            width: double.infinity,
            child: StudioButton(
              onPressed: enabled ? () => Navigator.pop(context, true) : null,
              child: Text('${l.common_confirm} (${values.length})'),
            ),
          ),
        ],
      ),
    );
  }
}
