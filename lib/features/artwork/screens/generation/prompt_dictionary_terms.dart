import 'dart:async';

import 'package:flutter/material.dart';
import '../../../../design_system/collection_controls.dart';
import '../../../../design_system/components/local_menu_anchor.dart';
import '../../../../design_system/feedback/app_state_view.dart';
import '../../../../design_system/page_top_bar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../infrastructure/storage/secure_storage_service.dart';
import '../../../../core/utils/app_logger.dart';
import '../../../../design_system/theme/core/layered_surface_style.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../prompt/autocomplete/completion_models.dart';
import '../../../prompt/autocomplete/fast_tag_service_provider.dart';
import '../../../prompt/data/models/prompt/random_preset.dart';
import '../../../prompt/providers/random_preset_provider.dart';
import '../../../prompt/providers/tag_library_page_provider.dart';
import '../../../prompt/widgets/prompt/random_manager/random_config_l10n.dart';
import '../../../prompt/application/studio_catalog.dart';
import '../../../prompt/domain/studio_draft.dart';
import '../../../prompt/application/studio_library.dart';
import '../../../prompt/domain/studio_selection.dart';
import '../../../prompt/screens/dictionary/prompt_dictionary_sources.dart';
import 'studio_translations.dart';

typedef DictionarySelectionActions = Widget Function(WidgetRef, List<String>);

class DictionaryTerms extends ConsumerStatefulWidget {
  const DictionaryTerms({
    super.key,
    this.initialLibrary,
    this.favorites = false,
    this.actions,
  });
  final String? initialLibrary;
  final bool favorites;
  final DictionarySelectionActions? actions;

  @override
  ConsumerState<DictionaryTerms> createState() => _DictionaryTermsState();
}

class _DictionaryTermsState extends ConsumerState<DictionaryTerms> {
  late String library = widget.initialLibrary ?? StudioLibrary.template.id;
  late bool favorites = widget.favorites;
  final selected = <String, (String, String)>{};
  final search = TextEditingController();
  Timer? lookupTimer;
  String query = '', category = '';
  int shown = 120;
  Map<String, String> searchTranslations = const {};
  Set<String> hidden = const {};
  Set<String> saved = const {};
  bool ready = false;

  @override
  void initState() {
    super.initState();
    final resources = StudioResources(
      ref.read(secureStorageServiceProvider),
      0,
    );
    unawaited(
      resources
          .load()
          .then((_) {
            if (mounted) {
              setState(() {
                hidden = resources.hidden;
                saved = resources.allSaved;
                ready = true;
              });
            }
          })
          .catchError((Object error) {
            AppLogger.w(
              'Unable to load local word collections: $error',
              'Dictionary',
            );
            if (mounted) setState(() => ready = true);
          }),
    );
  }

  @override
  void dispose() {
    lookupTimer?.cancel();
    search.dispose();
    super.dispose();
  }

  void searchChanged(String input) {
    final value = PromptAudit.normalize(input);
    setState(() {
      query = value;
      shown = 120;
      searchTranslations = const {};
    });
    lookupTimer?.cancel();
    if (!RegExp(r'[\u3400-\u9fff]').hasMatch(value)) return;
    lookupTimer = Timer(const Duration(milliseconds: 160), () async {
      final request = CompletionQuery(
        fullText: value,
        cursorPosition: value.length,
        token: value,
        replacementRange: TextReplacementRange(start: 0, end: value.length),
        existingTags: const {},
        limit: 1000,
        locale: 'zh-CN',
      );
      Future<List<CompletionCandidate>> local(
        Future<List<CompletionCandidate>> search,
      ) => search.onError((error, stack) {
        AppLogger.w(
          'Unable to search local translations: $error',
          'Dictionary',
        );
        return const [];
      });
      final sources = await Future.wait([
        local(
          ref.read(tagCatalogRepositoryProvider).searchTranslations(request),
        ),
        local(ref.read(zhDictionaryServiceProvider).search(request)),
      ]);
      if (!mounted || query != value) return;
      setState(
        () => searchTranslations = {
          for (final hit in sources.expand((s) => s))
            if (hit.translation case final name?)
              PromptAudit.normalize(hit.canonicalTag): name,
        },
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final model = ref.watch(dictionaryModelProvider);
    final state = ref.watch(randomPresetNotifierProvider);
    final options = dictionaryLibraries(state).toList();
    final item = options.where((p) => p.id == library).firstOrNull;
    final data = favorites
        ? null
        : ref.watch(studioLibraryProvider((library: library, model: model)));
    final standalone = widget.actions != null;
    final libraryChoice = _libraryChoice(options, item, model);
    return Scaffold(
      appBar: PageTopBar.withTitle(
        context: context,
        title: standalone
            ? libraryChoice
            : PageTitle(
                widget.favorites
                    ? l.dictionary_fromFavorites
                    : l.studio_pickFromLibrary,
              ),
        leadingWidth: widget.actions == null ? 70 : null,
        leading: widget.actions == null
            ? TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(l.common_cancel),
              )
            : null,
        actions: [
          if (!standalone)
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.primary,
              ),
              onPressed: selected.isEmpty
                  ? null
                  : () => Navigator.pop(context, selected.keys.toList()),
              child: Text(l.editor_done),
            )
          else
            _favoriteToggle(),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 8),
              child: Column(
                spacing: 8,
                children: [
                  if (!standalone && !widget.favorites)
                    Row(
                      children: [
                        Expanded(child: libraryChoice),
                        _favoriteToggle(),
                      ],
                    ),
                  CollectionSearchField(
                    controller: search,
                    hintText: l.dictionary_searchTerms,
                    onChanged: searchChanged,
                  ),
                ],
              ),
            ),
            Expanded(
              child: !ready
                  ? AppStateView.loading(title: l.common_loading)
                  : favorites
                  ? _favorites()
                  : data!.when(
                      data: (loaded) => _library(
                        loaded,
                        dictionaryName(context, loaded.preset),
                      ),
                      loading: () =>
                          AppStateView.loading(title: l.common_loading),
                      error: (_, _) =>
                          AppStateView.error(title: l.studioPicker_failed),
                    ),
            ),
            if (selected.isNotEmpty &&
                MediaQuery.viewInsetsOf(context).bottom == 0)
              _selection(),
          ],
        ),
      ),
    );
  }

  Widget _libraryChoice(
    List<RandomPreset> options,
    RandomPreset? item,
    String? model,
  ) {
    return LocalMenuAnchor(
      key: const ValueKey('dictionary-picker-library'),
      menuChildren: [
        for (final p in options)
          MenuItemButton(
            onPressed: !p.isDefault || supportsOfficialDictionary(model)
                ? () => setState(() {
                    library = p.id;
                    category = '';
                    favorites = false;
                    shown = 120;
                  })
                : null,
            child: Text(dictionaryName(context, p)),
          ),
      ],
      builder: (_, controller, _) => Tooltip(
        message: context.l10n.nav_dictionary,
        child: TextButton(
          style: TextButton.styleFrom(padding: EdgeInsets.zero),
          onPressed: () =>
              controller.isOpen ? controller.close() : controller.open(),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 6,
            children: [
              if (widget.actions == null) const Icon(Icons.menu_book_outlined),
              Flexible(
                child: Text(
                  item == null
                      ? context.l10n.nav_dictionary
                      : dictionaryName(context, item),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const Icon(Icons.expand_more),
            ],
          ),
        ),
      ),
    );
  }

  Widget _favoriteToggle() => TextButton.icon(
    onPressed: () => setState(() => favorites = !favorites),
    icon: Icon(favorites ? Icons.favorite : Icons.favorite_border),
    label: Text(context.l10n.common_favorite),
  );

  Widget _favorites() {
    final entries = ref.watch(tagLibraryPageNotifierProvider).entries;
    final all = {
      for (final raw in saved) raw: _caption(raw),
      for (final e in entries)
        if (e.isFavorite) e.content: e.name,
    };
    return _results([
      (
        context.l10n.common_favorite,
        [
          for (final entry in all.entries)
            if (_matches(entry.key, entry.value)) (entry.key, entry.value),
        ],
      ),
    ], context.l10n.common_favorite);
  }

  Widget _library(StudioLibrary value, String source) {
    final l = context.l10n;
    final groups = value.groups;
    final visible = category.isEmpty || !groups.any((g) => g.key == category)
        ? (query.isEmpty ? groups.take(1) : groups)
        : groups.where((g) => g.key == category);
    return Column(
      children: [
        SizedBox(
          height: 48,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            children: [
              for (final (i, g) in groups.indexed)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: CollectionFilterChip.choice(
                    label: Text(
                      g.category == null
                          ? g.name
                          : l.randomCategoryName(g.category!),
                    ),
                    selected:
                        category == g.key ||
                        category.isEmpty && query.isEmpty && i == 0,
                    onSelected: (_) => setState(() {
                      category = g.key;
                      shown = 120;
                    }),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: _results([
            for (final g in visible)
              for (final s in g.sections)
                (
                  s.group == null ? s.name : l.randomTagGroupName(s.group!),
                  [
                    for (final raw in {...s.terms})
                      if (_matches(raw, _caption(raw))) (raw, _caption(raw)),
                  ],
                ),
          ], source),
        ),
      ],
    );
  }

  String _caption(String raw) {
    final normalized = PromptAudit.normalize(raw);
    return searchTranslations[normalized] ?? studioGlossary[normalized] ?? '';
  }

  bool _matches(String raw, String caption) =>
      StudioSelection.isSingleTag(raw) &&
      !StudioSelection.keys(raw).any(hidden.contains) &&
      PromptAudit.normalize('$raw $caption').contains(query);

  Widget _results(
    List<(String, List<(String, String)>)> sections,
    String source,
  ) {
    final names = <String>[];
    var left = shown;
    final rows = <Widget>[];
    var remaining = false;
    final columns =
        MediaQuery.sizeOf(context).width >= 300 &&
            MediaQuery.textScalerOf(context).scale(14) <= 22
        ? 2
        : 1;
    for (final (heading, terms) in sections) {
      if (terms.isEmpty) continue;
      final list = terms.take(left).toList();
      remaining |= list.length < terms.length;
      left -= list.length;
      if (list.isEmpty) continue;
      rows.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 9),
          child: Text(
            heading,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
          ),
        ),
      );
      for (var i = 0; i < list.length; i += columns) {
        rows.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 8,
              children: [
                for (var j = i; j < i + columns; j++)
                  Expanded(
                    child: j >= list.length
                        ? const SizedBox.shrink()
                        : _TermTile(
                            raw: list[j].$1,
                            caption: list[j].$2,
                            selected: selected.containsKey(list[j].$1),
                            onTap: (caption) => setState(() {
                              if (selected.remove(list[j].$1) == null) {
                                selected[list[j].$1] = (caption, source);
                              }
                            }),
                          ),
                  ),
              ],
            ),
          ),
        );
      }
      names.addAll(list.where((e) => e.$2.isEmpty).map((e) => e.$1));
    }
    if (rows.isEmpty) {
      return AppStateView.empty(
        title: context.l10n.studioPicker_empty,
        icon: Icons.search_off_outlined,
      );
    }
    return StudioTranslations(
      labels: names,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(14, 2, 14, 8),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        children: [
          ...rows,
          if (remaining)
            TextButton(
              onPressed: () => setState(() => shown += 120),
              child: Text(context.l10n.common_expand),
            ),
        ],
      ),
    );
  }

  Widget _selection() => Material(
    key: const ValueKey('dictionary-selected-terms'),
    color: controlSurfaceColor(Theme.of(context).colorScheme),
    borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '${context.l10n.studioPicker_selected} ${selected.length}',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          if (widget.actions case final actions?) ...[
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                spacing: 6,
                children: [
                  for (final entry in selected.entries)
                    InputChip(
                      label: Text(entry.value.$1),
                      tooltip: entry.value.$2,
                      onDeleted: () =>
                          setState(() => selected.remove(entry.key)),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            actions(ref, selected.keys.toList()),
          ] else ...[
            const SizedBox(height: 6),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * .27,
              ),
              child: ListView.separated(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                itemCount: selected.length,
                separatorBuilder: (_, _) => const SizedBox(height: 5),
                itemBuilder: (_, index) {
                  final entry = selected.entries.elementAt(index);
                  final colors = Theme.of(context).colorScheme;
                  return Material(
                    color: colors.surface,
                    borderRadius: BorderRadius.circular(9),
                    child: Padding(
                      padding: const EdgeInsetsDirectional.only(start: 10),
                      child: Row(
                        spacing: 6,
                        children: [
                          Expanded(
                            flex: 4,
                            child: Text(
                              entry.value.$1,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Expanded(
                            flex: 3,
                            child: Text(
                              entry.value.$2,
                              textAlign: TextAlign.end,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(color: colors.onSurfaceVariant),
                            ),
                          ),
                          IconButton(
                            key: ValueKey('dictionary-remove-${entry.key}'),
                            tooltip: context.l10n.vibe_remove,
                            icon: const Icon(Icons.close, size: 18),
                            onPressed: () =>
                                setState(() => selected.remove(entry.key)),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    ),
  );
}

class _TermTile extends StatelessWidget {
  const _TermTile({
    required this.raw,
    required this.caption,
    required this.selected,
    required this.onTap,
  });
  final String raw, caption;
  final bool selected;
  final ValueChanged<String> onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final label = caption.isEmpty
        ? StudioTranslations.translated(context, raw)
        : caption;
    final title = label ?? raw;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(10),
      side: BorderSide(
        color: selected
            ? colors.primary
            : colors.outline.withValues(alpha: .36),
      ),
    );
    return Semantics(
      selected: selected,
      child: Material(
        color: controlSurfaceColor(colors),
        shape: shape,
        child: InkWell(
          customBorder: shape,
          onTap: () => onTap(title),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      if (title != raw)
                        Text(
                          raw,
                          style: TextStyle(color: colors.onSurfaceVariant),
                        ),
                    ],
                  ),
                ),
                if (selected)
                  Icon(Icons.check_circle, color: colors.primary, size: 17),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
