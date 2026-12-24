import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../infrastructure/storage/secure_storage_service.dart';
import '../../../../design_system/collection_controls.dart';
import '../../../../design_system/components/local_menu_anchor.dart';
import '../../../../design_system/page_top_bar.dart';
import '../../../../design_system/theme/core/layered_surface_style.dart';
import '../../../../shared/widgets/common/app_toast.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../shared/widgets/app_branch_visibility.dart';
import '../../../../shared/utils/single_line_text_width.dart';
import '../../../agent/agent_chat/widgets/workspace_assistant.dart';
import '../../../prompt/data/models/prompt/random_preset.dart';
import '../../../prompt/providers/fixed_tags_provider.dart';
import '../../../prompt/providers/random_preset_provider.dart';
import '../../../prompt/providers/tag_library_page_provider.dart';
import '../../../prompt/schemes/prompt_scheme_detail.dart';
import '../../../prompt/schemes/prompt_scheme_list.dart';
import '../../../prompt/schemes/prompt_scheme_store.dart';
import '../../../prompt/screens/tag_library_page/tag_library_page_screen.dart';
import '../../../prompt/widgets/prompt/diy/dialogs/preset_import_dialog.dart';
import '../../../prompt/widgets/prompt/new_preset_dialog.dart';
import '../../../prompt/widgets/prompt/random_manager/random_config_l10n.dart';
import '../../../prompt/domain/studio_draft.dart';
import '../../../prompt/application/studio_library.dart';
import '../../../prompt/domain/studio_presets.dart';
import '../../../prompt/domain/studio_selection.dart';
import '../../../../app/composition/creation_feedback.dart';
import 'prompt_dictionary_manage.dart';
import 'prompt_dictionary_presets.dart';
import '../../../prompt/screens/dictionary/prompt_dictionary_sources.dart';
import 'studio_icons.dart';

class MobilePromptDictionary extends ConsumerStatefulWidget {
  const MobilePromptDictionary({super.key});

  @override
  ConsumerState<MobilePromptDictionary> createState() => _DictionaryState();
}

enum _LibraryMenu { open, rules, export, tags }

enum _PresetMenu { edit, duplicate, delete }

class _DictionaryState extends ConsumerState<MobilePromptDictionary> {
  final search = [for (var i = 0; i < 3; i++) TextEditingController()];
  final filters = <String>{};
  final picked = <String>{};
  int tab = 0;
  bool multi = false;
  bool compactPresets = false;
  Set<String> saved = const {}, hidden = const {};

  Future<void> _loadFavorites() async {
    final data = StudioResources(ref.read(secureStorageServiceProvider), 0);
    if (!await saveCreation(context, data.load) || !mounted) return;
    setState(() {
      saved = data.allSaved;
      hidden = data.hidden;
    });
  }

  String get query => PromptAudit.normalize(search[tab - 1].text);
  bool matches(String text) => PromptAudit.normalize(text).contains(query);

  @override
  void dispose() {
    for (final field in search) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> createLibrary() async {
    final l = context.l10n;
    final choice = await NewPresetDialog.show(
      context,
      title: l.dictionary_newLibrary,
    );
    if (choice == null || !mounted) return;
    final item = choice.mode == PresetCreationMode.template
        ? RandomPreset.copyFrom(
            StudioLibrary.template,
            name: choice.name,
          ).copyWith(isBasedOnDefault: true, isDefault: false)
        : RandomPreset.create(name: choice.name);
    if (await saveCreation(
          context,
          () => ref
              .read(randomPresetNotifierProvider.notifier)
              .saveFromArtwork(item),
        ) &&
        mounted) {
      openLibrary(item);
    }
  }

  Future<void> importLibrary() async {
    final imported = await PresetImportDialog.showImport(
      context,
      asLibrary: true,
    );
    if (!mounted || imported == null) return;
    if (await saveCreation(
          context,
          () => ref
              .read(randomPresetNotifierProvider.notifier)
              .saveFromArtwork(imported),
        ) &&
        mounted) {
      AppToast.success(
        context,
        context.l10n.dictionary_libraryImported(imported.name),
      );
    }
  }

  void openLibrary(RandomPreset item) {
    Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        builder: (_) => PromptDictionaryManage(library: item),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final controls = Padding(
      padding: EdgeInsets.fromLTRB(
        dictionaryPageInset,
        4,
        dictionaryPageInset,
        tab == 0 ? 10 : 0,
      ),
      child: Column(
        spacing: 10,
        children: [
          SchemeSegments(
            key: const ValueKey('dictionary-tabs'),
            labels: [
              l.scheme_title,
              l.studio_preset,
              l.nav_dictionary,
              l.common_favorite,
            ],
            selected: tab,
            onChanged: (index) {
              FocusScope.of(context).unfocus();
              setState(() => tab = index);
              if (index == 3) _loadFavorites();
            },
          ),
          if (tab != 0)
            Row(
              spacing: 8,
              children: [
                Expanded(
                  child: CollectionSearchField(
                    key: ValueKey('dictionary-search-$tab'),
                    controller: search[tab - 1],
                    hintText: [
                      l.dictionary_searchPresets,
                      l.dictionary_searchLibraries,
                      l.dictionary_searchFavorites,
                    ][tab - 1],
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                if (tab == 1) ...[
                  DictionaryViewToggle(
                    key: const ValueKey('preset-view-toggle'),
                    compact: compactPresets,
                    onPressed: () =>
                        setState(() => compactPresets = !compactPresets),
                  ),
                  CollectionPrimaryAction(
                    key: const ValueKey('dictionary-new-preset'),
                    tooltip: l.config_newPreset,
                    label: l.common_new,
                    iconOnly: dictionaryUsesIconActions(context),
                    onPressed: () => editDictionaryPreset(ref),
                  ),
                ] else if (tab == 2)
                  _addLibrary(),
              ],
            ),
        ],
      ),
    );
    // 大字时列表与筛选区共用滚动空间，让整行词库及菜单可以同时进入视口。
    final scrollLibraryHeader =
        tab == 2 && MediaQuery.textScalerOf(context).scale(14) > 21;
    return Scaffold(
      appBar: PageTopBar(
        context: context,
        title: l.scheme_prompts,
        actions: const [GeneralAssistant(), SizedBox(width: 10)],
      ),
      body: SafeArea(
        top: false,
        child: scrollLibraryHeader
            ? NestedScrollView(
                headerSliverBuilder: (_, _) => [
                  SliverToBoxAdapter(child: controls),
                ],
                body: _dictionaryTab(),
              )
            : Column(
                children: [
                  controls,
                  Expanded(
                    child: IndexedStack(
                      index: tab == 0 ? 0 : 1,
                      sizing: StackFit.expand,
                      children: [
                        const PromptSchemeList(),
                        if (tab == 0)
                          const SizedBox.shrink()
                        else
                          _dictionaryTab(),
                      ],
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _dictionaryTab() {
    if (tab == 2) {
      return Column(
        children: [
          const SizedBox(height: 9),
          const DictionaryDivider(),
          Expanded(child: _libraries(ref.watch(randomPresetNotifierProvider))),
        ],
      );
    }
    final shelf = ref.watch(studioShelfProvider);
    final presets = shelf.available(
      ref.watch(fixedTagsNotifierProvider).entries,
    );
    if (tab == 1) return _presets(presets, shelf);
    return Column(
      children: [
        const SizedBox(height: 9),
        const DictionaryDivider(),
        Expanded(
          child: _favorites(
            presets,
            shelf,
            ref.watch(tagLibraryPageNotifierProvider),
          ),
        ),
      ],
    );
  }

  Widget _addLibrary() {
    final l = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final labelStyle = Theme.of(
      context,
    ).textTheme.bodyMedium!.copyWith(fontSize: 15, fontWeight: FontWeight.w500);
    final desiredWidth = [l.dictionary_newLibrary, l.dictionary_importLibrary]
        .map((label) => singleLineTextWidth(context, label, labelStyle) + 58)
        .fold(148.0, math.max);
    final width = math.min(
      desiredWidth,
      MediaQuery.sizeOf(context).width - dictionaryPageInset * 2,
    );
    final itemStyle = MenuItemButton.styleFrom(
      foregroundColor: colors.onSurface,
      iconColor: colors.onSurface,
      textStyle: labelStyle,
      minimumSize: Size(width, 48),
      padding: const EdgeInsets.symmetric(horizontal: 13),
    );
    return LocalMenuAnchor(
      active: AppBranchVisibility.of(context),
      style: MenuStyle(
        fixedSize: WidgetStatePropertyAll(Size(width, double.infinity)),
        padding: const WidgetStatePropertyAll(EdgeInsets.zero),
        backgroundColor: WidgetStatePropertyAll(controlSurfaceColor(colors)),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        shadowColor: WidgetStatePropertyAll(
          colors.shadow.withValues(alpha: .24),
        ),
        elevation: const WidgetStatePropertyAll(2),
        side: WidgetStatePropertyAll(
          BorderSide(color: colors.onSurface.withValues(alpha: .22)),
        ),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      menuChildren: [
        MenuItemButton(
          style: itemStyle,
          leadingIcon: const Icon(Icons.create_new_folder_outlined, size: 21),
          onPressed: createLibrary,
          child: Text(l.dictionary_newLibrary),
        ),
        Divider(
          height: 1,
          thickness: 1,
          indent: 10,
          endIndent: 10,
          color: colors.onSurface.withValues(alpha: .16),
        ),
        MenuItemButton(
          style: itemStyle,
          leadingIcon: const Icon(Icons.save_alt, size: 21),
          onPressed: importLibrary,
          child: Text(l.dictionary_importLibrary),
        ),
      ],
      builder: (buttonContext, controller, _) => CollectionPrimaryAction(
        key: const ValueKey('dictionary-add-library'),
        tooltip: l.dictionary_addLibrary,
        label: l.common_add,
        iconOnly: dictionaryUsesIconActions(buttonContext),
        dropdown: true,
        onPressed: () {
          if (controller.isOpen) {
            controller.close();
            return;
          }
          // 以锚点自身右边缘对齐菜单右边缘，避免贴近屏幕右侧时弹出越界。
          final box = buttonContext.findRenderObject() as RenderBox?;
          final position = box == null
              ? const Offset(0, 44)
              : Offset(box.size.width - width, box.size.height + 4);
          controller.open(position: position);
        },
      ),
    );
  }

  Widget _libraries(RandomPresetState state) {
    final l = context.l10n;
    if (state.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (state.error case final error?) return Center(child: Text(error));
    final model = ref.watch(dictionaryModelProvider);
    final all = dictionaryLibraries(state)
        .where(
          (p) => matches(
            '${dictionaryName(context, p)} ${p.description ?? ''} ${p.categories.map(l.randomCategoryName).join(' ')}',
          ),
        )
        .toList();
    final dividerColor = Theme.of(
      context,
    ).colorScheme.onSurface.withValues(alpha: .17);
    return ListView.separated(
      key: const PageStorageKey('dictionary-library-list'),
      padding: const EdgeInsets.fromLTRB(
        dictionaryPageInset,
        2,
        dictionaryPageInset,
        dictionaryPageInset,
      ),
      itemCount: all.length,
      itemBuilder: (_, index) => _libraryTile(all[index], model),
      separatorBuilder: (_, _) =>
          Divider(height: 1, thickness: .7, color: dividerColor),
    );
  }

  Widget _libraryTile(RandomPreset item, String? model) {
    final l = context.l10n;
    final template = item.id == StudioLibrary.template.id;
    final locked = item.isDefault && !supportsOfficialDictionary(model);
    final summary = item.isDefault
        ? l.dictionary_officialHint
        : (item.description?.trim().isNotEmpty == true
              ? item.description!
              : item.categories.take(4).map(l.randomCategoryName).join('、'));
    final colors = Theme.of(context).colorScheme;
    return ListTile(
      contentPadding: const EdgeInsetsDirectional.only(start: 9),
      horizontalTitleGap: 12,
      minLeadingWidth: 25,
      leading: Icon(
        Icons.auto_stories_outlined,
        size: 23,
        color: colors.onSurface,
      ),
      title: Row(
        spacing: 6,
        children: [
          Flexible(
            child: Text(
              dictionaryName(context, item),
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500),
            ),
          ),
          if (locked) Icon(Icons.lock_outline, size: 16, color: colors.primary),
        ],
      ),
      subtitle: summary.isEmpty || template
          ? null
          : Text(summary, maxLines: 1, overflow: TextOverflow.ellipsis),
      onTap: locked ? null : () => openLibrary(item),
      trailing: PopupMenuButton<_LibraryMenu>(
        icon: const Icon(Icons.more_horiz),
        tooltip: l.common_moreActions,
        onSelected: (action) {
          switch (action) {
            case _LibraryMenu.open:
              openLibrary(item);
            case _LibraryMenu.rules:
              openDictionaryRules(ref, item);
            case _LibraryMenu.export:
              PresetImportDialog.showExport(context, item, asLibrary: true);
            case _LibraryMenu.tags:
              Navigator.of(context, rootNavigator: true).push(
                MaterialPageRoute<void>(
                  builder: (_) => const TagLibraryPageScreen(),
                ),
              );
          }
        },
        itemBuilder: (_) => [
          if (!locked)
            PopupMenuItem(
              value: _LibraryMenu.open,
              child: Text(l.studio_pickFromLibrary),
            ),
          if (!locked)
            PopupMenuItem(
              value: _LibraryMenu.rules,
              child: Text(l.dictionary_rules),
            ),
          PopupMenuItem(
            value: _LibraryMenu.export,
            child: Text(l.dictionary_exportLibrary),
          ),
          if (template)
            PopupMenuItem(
              value: _LibraryMenu.tags,
              child: Text(l.studioPicker_mine),
            ),
        ],
      ),
    );
  }

  Widget _presets(List<StudioPreset> list, StudioShelf shelf) {
    final l = context.l10n;
    final active = shelf.categories
        .where((c) => filters.contains(c.id))
        .map((c) => c.id)
        .toSet();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            dictionaryPageInset,
            9,
            dictionaryPageInset,
            9,
          ),
          child: Row(
            spacing: 8,
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    spacing: 7,
                    children: [
                      CollectionFilterChip(
                        label: Text(l.showroom_all),
                        selected: active.isEmpty,
                        onSelected: (_) => setState(filters.clear),
                      ),
                      for (final c in shelf.categories)
                        CollectionFilterChip(
                          label: Text(c.name),
                          selected: active.contains(c.id),
                          onSelected: (on) => setState(() {
                            if (on) {
                              filters.add(c.id);
                            } else {
                              filters.remove(c.id);
                            }
                          }),
                        ),
                    ],
                  ),
                ),
              ),
              DictionaryCategoryButton(
                key: const ValueKey('preset-manage-categories'),
                tooltip: l.dictionary_presetCategories,
                onPressed: () => manageDictionaryPresetCategories(ref),
              ),
            ],
          ),
        ),
        const DictionaryDivider(),
        Expanded(
          child: Builder(
            builder: (context) {
              final matches = list
                  .where(
                    (p) =>
                        (active.isEmpty || p.categories.any(active.contains)) &&
                        _matchesPreset(p),
                  )
                  .toList();
              if (compactPresets) {
                return ListView.separated(
                  key: const PageStorageKey('dictionary-preset-list'),
                  padding: const EdgeInsets.fromLTRB(
                    dictionaryPageInset,
                    4,
                    dictionaryPageInset,
                    16,
                  ),
                  itemCount: matches.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, index) =>
                      _presetCompactRow(matches[index], shelf),
                );
              }
              return LayoutBuilder(
                builder: (context, bounds) {
                  final grid = dictionaryGridMetrics(
                    context,
                    bounds.maxWidth - dictionaryPageInset * 2,
                    bounds.maxHeight,
                  );
                  return GridView.builder(
                    key: const PageStorageKey('dictionary-preset-grid'),
                    padding: const EdgeInsets.fromLTRB(
                      dictionaryPageInset,
                      10,
                      dictionaryPageInset,
                      16,
                    ),
                    itemCount: matches.length,
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: grid.columns,
                      crossAxisSpacing: grid.spacing,
                      mainAxisSpacing: 12,
                      childAspectRatio: grid.aspectRatio,
                      mainAxisExtent: grid.shortLandscape
                          ? dictionaryCompactRowHeight
                          : null,
                    ),
                    itemBuilder: (_, index) => grid.shortLandscape
                        ? _presetCompactRow(matches[index], shelf)
                        : _presetCard(matches[index], shelf),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }

  bool _matchesPreset(StudioPreset p) =>
      matches('${p.name} ${p.fields.join(' ')}');

  List<PresetCategory> _presetCategories(StudioPreset p, StudioShelf shelf) => [
    for (final c in shelf.categories)
      if (p.categories.contains(c.id)) c,
  ];

  Widget _favorites(
    List<StudioPreset> list,
    StudioShelf shelf,
    TagLibraryPageState tags,
  ) {
    final l = context.l10n;
    final entries =
        {
              for (final raw in saved) raw: raw,
              for (final entry in tags.entries)
                if (entry.isFavorite) entry.content: entry.name,
            }.entries
            .where(
              (e) =>
                  StudioSelection.isSingleTag(e.key) &&
                  !StudioSelection.keys(e.key).any(hidden.contains) &&
                  matches('${e.value} ${e.key}'),
            )
            .toList();
    final selection = entries.where((e) => picked.contains(e.key)).toList();
    final favorites = list
        .where((p) => p.favorite && _matchesPreset(p))
        .toList();
    final schemes = ref
        .watch(promptSchemeShelfProvider)
        .schemes
        .where(
          (scheme) =>
              scheme.favorite &&
              [scheme.name, ...scheme.draft.fields].any(matches),
        )
        .toList();
    return CustomScrollView(
      key: const PageStorageKey('dictionary-favorites-list'),
      slivers: [
        if (entries.isNotEmpty)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(
              dictionaryPageInset,
              6,
              dictionaryPageInset,
              0,
            ),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(child: _heading(l.tagLibrary_tags)),
                      TextButton(
                        onPressed: () => setState(() {
                          multi = !multi;
                          picked.clear();
                        }),
                        child: Text(
                          multi ? l.common_cancel : l.common_multiSelect,
                        ),
                      ),
                    ],
                  ),
                  Wrap(
                    spacing: 7,
                    runSpacing: 7,
                    children: [
                      for (final e in entries)
                        CollectionFilterChip(
                          label: Text(e.value),
                          selected: multi && picked.contains(e.key),
                          onSelected: (on) {
                            if (!multi) {
                              showDictionaryPickedActions(ref, [e.key]);
                              return;
                            }
                            setState(() {
                              if (on) {
                                picked.add(e.key);
                              } else {
                                picked.remove(e.key);
                              }
                            });
                          },
                        ),
                    ],
                  ),
                  if (selection.isNotEmpty)
                    DictionaryPresetActions(
                      terms: selection.map((e) => e.key).toList(),
                    ),
                ],
              ),
            ),
          ),
        if (favorites.isNotEmpty) ...[
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              dictionaryPageInset,
              entries.isNotEmpty ? 10 : 6,
              dictionaryPageInset,
              0,
            ),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (entries.isNotEmpty) const Divider(height: 1),
                  _heading(l.studio_preset),
                ],
              ),
            ),
          ),
          _favoriteCardGrid(
            count: favorites.length,
            itemBuilder: (index, shortLandscape) => shortLandscape
                ? _presetCompactRow(favorites[index], shelf)
                : _presetCard(favorites[index], shelf),
          ),
        ],
        if (schemes.isNotEmpty) ...[
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              dictionaryPageInset,
              entries.isNotEmpty || favorites.isNotEmpty ? 10 : 6,
              dictionaryPageInset,
              0,
            ),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (entries.isNotEmpty || favorites.isNotEmpty)
                    const Divider(height: 1),
                  _heading(l.scheme_title),
                ],
              ),
            ),
          ),
          _favoriteCardGrid(
            count: schemes.length,
            itemBuilder: (index, shortLandscape) => shortLandscape
                ? PromptSchemeRow(schemes[index])
                : PromptSchemeCard(schemes[index]),
          ),
        ],
        const SliverPadding(padding: EdgeInsets.only(bottom: 16)),
      ],
    );
  }

  Widget _favoriteCardGrid({
    required int count,
    required Widget Function(int index, bool shortLandscape) itemBuilder,
  }) => SliverLayoutBuilder(
    builder: (context, constraints) {
      final grid = dictionaryGridMetrics(
        context,
        constraints.crossAxisExtent - dictionaryPageInset * 2,
        constraints.viewportMainAxisExtent,
      );
      return SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: dictionaryPageInset),
        sliver: SliverGrid(
          delegate: SliverChildBuilderDelegate(
            (_, index) => itemBuilder(index, grid.shortLandscape),
            childCount: count,
          ),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: grid.columns,
            crossAxisSpacing: grid.spacing,
            mainAxisSpacing: 12,
            childAspectRatio: grid.aspectRatio,
            mainAxisExtent: grid.shortLandscape
                ? dictionaryCompactRowHeight
                : null,
          ),
        ),
      );
    },
  );

  Widget _presetCard(StudioPreset p, StudioShelf shelf) {
    final categories = _presetCategories(p, shelf);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: InkWell(
            onTap: () => editDictionaryPreset(ref, preset: p),
            borderRadius: BorderRadius.circular(dictionaryCardRadius),
            child: _presetCoverBox(p, categories),
          ),
        ),
        Row(
          children: [
            Expanded(
              child: InkWell(
                onTap: () => editDictionaryPreset(ref, preset: p),
                child: Padding(
                  padding: const EdgeInsets.only(left: 2),
                  child: Text(
                    p.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 15,
                    ),
                  ),
                ),
              ),
            ),
            _presetFavoriteButton(p, inCard: true),
            _presetMoreMenu(p, inCard: true),
          ],
        ),
      ],
    );
  }

  Widget _presetCoverBox(
    StudioPreset p,
    List<PresetCategory> categories, {
    bool compact = false,
  }) {
    final colors = Theme.of(context).colorScheme;
    final cover = p.cover;
    final hasCover = cover != null && cover.isNotEmpty;
    final radius = BorderRadius.circular(
      compact ? dictionaryCompactCoverRadius : dictionaryCardRadius,
    );
    return ClipRRect(
      borderRadius: radius,
      child: DecoratedBox(
        decoration: BoxDecoration(color: colors.surfaceContainerHigh),
        child: hasCover
            ? Stack(
                fit: StackFit.expand,
                children: [
                  Image.memory(
                    cover,
                    fit: BoxFit.cover,
                    cacheWidth: compact ? 128 : 480,
                    gaplessPlayback: true,
                    frameBuilder: (_, child, frame, _) => frame == null
                        ? ColoredBox(
                            color: colors.surfaceContainerHigh,
                            child: Center(
                              child: Icon(
                                Icons.collections_outlined,
                                size: compact ? 20 : 28,
                                color: colors.onSurfaceVariant.withValues(
                                  alpha: .55,
                                ),
                              ),
                            ),
                          )
                        : child,
                  ),
                  if (!compact && categories.isNotEmpty)
                    PositionedDirectional(
                      top: 8,
                      start: 8,
                      end: 8,
                      child: Align(
                        alignment: AlignmentDirectional.topStart,
                        child: _presetCategoryBadge(categories, onCover: true),
                      ),
                    ),
                ],
              )
            : Stack(
                fit: StackFit.expand,
                children: [
                  Center(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: compact
                            ? Colors.transparent
                            : colors.onSurface.withValues(alpha: .06),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Padding(
                        padding: EdgeInsets.all(compact ? 0 : 12),
                        child: IconTheme.merge(
                          data: IconThemeData(
                            color: colors.onSurfaceVariant.withValues(
                              alpha: .80,
                            ),
                          ),
                          child: categories.isNotEmpty
                              ? categoryIcon(
                                  context,
                                  categories.first.icon,
                                  size: compact ? 22 : 28,
                                )
                              : Icon(
                                  Icons.collections_outlined,
                                  size: compact ? 22 : 28,
                                ),
                        ),
                      ),
                    ),
                  ),
                  if (!compact && categories.isNotEmpty)
                    PositionedDirectional(
                      top: 8,
                      start: 8,
                      end: 8,
                      child: Align(
                        alignment: AlignmentDirectional.topStart,
                        child: _presetCategoryBadge(categories, onCover: false),
                      ),
                    ),
                ],
              ),
      ),
    );
  }

  Widget _presetCategoryBadge(
    List<PresetCategory> categories, {
    required bool onCover,
  }) {
    final colors = Theme.of(context).colorScheme;
    final first = categories.first;
    final label = categories.length > 1
        ? '${first.name} +${categories.length - 1}'
        : first.name;
    final fg = onCover ? Colors.white : colors.onSurfaceVariant;
    final bg = onCover
        ? Colors.black.withValues(alpha: .60)
        : colors.surfaceContainerHighest.withValues(alpha: .88);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 3,
          children: [
            IconTheme.merge(
              data: IconThemeData(color: fg),
              child: categoryIcon(context, first.icon, size: 12),
            ),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: fg,
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  height: 1.15,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _presetCompactRow(StudioPreset p, StudioShelf shelf) {
    final categories = _presetCategories(p, shelf);
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(vertical: 6),
      leading: SizedBox.square(
        dimension: 54,
        child: _presetCoverBox(p, categories, compact: true),
      ),
      title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: categories.isEmpty
          ? null
          : Text(
              categories.map((c) => c.name).join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [_presetFavoriteButton(p), _presetMoreMenu(p)],
      ),
      onTap: () => editDictionaryPreset(ref, preset: p),
    );
  }

  Widget _presetFavoriteButton(StudioPreset p, {bool inCard = false}) {
    final l = context.l10n;
    final compactWidth =
        MediaQuery.sizeOf(context).width <= dictionaryCompactBreakpoint;
    final width = compactWidth ? 34.0 : 36.0;
    return IconButton(
      tooltip: p.favorite ? l.common_unfavorite : l.common_favorite,
      iconSize: inCard ? (compactWidth ? 18 : 20) : null,
      style: inCard
          ? IconButton.styleFrom(
              fixedSize: Size(width, 40),
              minimumSize: Size(width, 40),
              padding: EdgeInsets.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              visualDensity: VisualDensity.standard,
            )
          : null,
      icon: Icon(
        p.favorite ? Icons.favorite : Icons.favorite_border,
        color: p.favorite ? Theme.of(context).colorScheme.primary : null,
      ),
      onPressed: () => saveCreation(
        context,
        () => ref
            .read(studioShelfProvider.notifier)
            .change((s) => s.put(p.copy(favorite: !p.favorite))),
      ),
    );
  }

  Widget _presetMoreMenu(StudioPreset p, {bool inCard = false}) {
    final l = context.l10n;
    final compactWidth =
        MediaQuery.sizeOf(context).width <= dictionaryCompactBreakpoint;
    final width = compactWidth ? 34.0 : 36.0;
    return PopupMenuButton<_PresetMenu>(
      icon: const Icon(Icons.more_horiz),
      iconSize: inCard ? (compactWidth ? 18 : 20) : null,
      padding: inCard ? EdgeInsets.zero : const EdgeInsets.all(8.0),
      style: inCard
          ? IconButton.styleFrom(
              fixedSize: Size(width, 40),
              minimumSize: Size(width, 40),
              padding: EdgeInsets.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              visualDensity: VisualDensity.standard,
            )
          : null,
      tooltip: l.common_moreActions,
      onSelected: (action) {
        switch (action) {
          case _PresetMenu.edit:
            editDictionaryPreset(ref, preset: p);
          case _PresetMenu.duplicate:
            editDictionaryPreset(
              ref,
              preset: StudioPreset.create(
                p.name,
                p.fields,
              ).copy(cover: p.cover, categories: p.categories),
            );
          case _PresetMenu.delete:
            dictionaryPresetContext(ref).delete(ref, p);
        }
      },
      itemBuilder: (_) => [
        PopupMenuItem(value: _PresetMenu.edit, child: Text(l.common_edit)),
        PopupMenuItem(
          value: _PresetMenu.duplicate,
          child: Text(l.studio_saveAs),
        ),
        PopupMenuItem(value: _PresetMenu.delete, child: Text(l.common_delete)),
      ],
    );
  }

  Widget _heading(String title) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 10),
    child: Text(
      title,
      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
    ),
  );
}
