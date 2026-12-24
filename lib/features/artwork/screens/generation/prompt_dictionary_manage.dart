import 'package:flutter/material.dart';
import '../../../../design_system/collection_controls.dart';
import '../../../../design_system/components/compact_icon_button.dart';
import '../../../../design_system/components/local_menu_anchor.dart';
import '../../../../design_system/feedback/app_state_view.dart';
import '../../../../design_system/page_top_bar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/utils/localization_extension.dart';
import '../../../../design_system/components/themed_input_dialog.dart';
import '../../../prompt/data/models/prompt/random_category.dart';
import '../../../prompt/data/models/prompt/random_preset.dart';
import '../../../prompt/data/models/prompt/random_tag_group.dart';
import '../../../prompt/providers/random_preset_provider.dart';
import '../../../prompt/widgets/prompt/diy/dialogs/preset_import_dialog.dart';
import '../../../prompt/widgets/prompt/random_manager/category_card.dart';
import '../../../prompt/widgets/prompt/random_manager/random_config_l10n.dart';
import '../../../prompt/widgets/prompt/random_manager/tag_group_edit_dialog.dart';
import '../../../prompt/domain/studio_draft.dart';
import '../../../prompt/application/studio_library.dart';
import '../../../../app/composition/creation_feedback.dart';
import 'prompt_dictionary_presets.dart';
import '../../../prompt/screens/dictionary/prompt_dictionary_sources.dart';
import 'prompt_dictionary_terms.dart';
import 'studio_presets.dart';

class PromptDictionaryManage extends ConsumerStatefulWidget {
  const PromptDictionaryManage({super.key, required this.library});
  final RandomPreset library;
  @override
  ConsumerState<PromptDictionaryManage> createState() => _ManageState();
}

enum _Arrange { rename, previous, next, delete }

class _ManageState extends ConsumerState<PromptDictionaryManage> {
  final expanded = <String>{};
  String query = '';

  bool get template => widget.library.id == StudioLibrary.template.id;
  bool get writable => !template && !widget.library.isDefault;
  RandomPreset? libraryIn(RandomPresetState state) => template
      ? StudioLibrary.template
      : state.presets.where((p) => p.id == widget.library.id).firstOrNull;

  Future<void> change(RandomPreset Function(RandomPreset) update) async {
    final state = ref.read(randomPresetNotifierProvider);
    final current = libraryIn(state);
    if (current == null || !writable) return;
    final notifier = ref.read(randomPresetNotifierProvider.notifier);
    await saveCreation(context, () => notifier.updatePreset(update(current)));
  }

  Future<void> newCategory() async {
    final label = context.l10n.tagLibrary_newCategory;
    final value = await _name(label);
    if (value == null || !mounted) return;
    final store = ref.read(randomPresetNotifierProvider.notifier);
    await saveCreation(context, () async {
      final next = await store.createLibraryCategory(widget.library.id, value);
      if (next != null && mounted) setState(() => expanded.add(next.id));
    });
  }

  Future<String?> _name(String title, [String? initial]) =>
      ThemedInputDialog.show(
        context: context,
        title: title,
        initialValue: initial,
        validator: (text) =>
            text.trim().isEmpty ? context.l10n.category_nameRequired : null,
      );

  void pick() => Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => DictionaryTerms(
        initialLibrary: widget.library.id,
        actions: (_, terms) => DictionaryPresetActions(terms: terms),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final current = libraryIn(ref.watch(randomPresetNotifierProvider));
    final model = ref.watch(dictionaryModelProvider);
    final load = ref.watch(
      studioLibraryProvider((library: widget.library.id, model: model)),
    );
    if (current == null) {
      return Scaffold(
        appBar: AppBar(),
        body: Center(child: Text(l.studioPicker_failed)),
      );
    }
    return Scaffold(
      appBar: PageTopBar(
        context: context,
        title: dictionaryName(context, current),
        actions: [
          CompactIconButton(
            key: const ValueKey('dictionary-open-picker'),
            tooltip: l.studio_pickFromLibrary,
            onPressed: pick,
            icon: Icons.add,
          ),
          LocalMenuAnchor(
            menuChildren: [
              if (writable)
                MenuItemButton(
                  onPressed: () async {
                    final value = await _name(l.common_rename, current.name);
                    if (mounted && value != null) {
                      await change((p) => p.copyWith(name: value));
                    }
                  },
                  child: Text(l.common_rename),
                ),
              MenuItemButton(
                onPressed: () => PresetImportDialog.showExport(
                  context,
                  current,
                  asLibrary: true,
                ),
                child: Text(l.dictionary_exportLibrary),
              ),
              MenuItemButton(
                onPressed: () async {
                  final value = await _name(l.common_copy, current.name);
                  if (!context.mounted || value == null) return;
                  final copy = RandomPreset.copyFrom(current, name: value)
                      .copyWith(
                        isBasedOnDefault:
                            current.isDefault || current.isBasedOnDefault,
                      );
                  await saveCreation(
                    context,
                    () => ref
                        .read(randomPresetNotifierProvider.notifier)
                        .saveFromArtwork(copy),
                  );
                },
                child: Text(l.common_copy),
              ),
              if (writable)
                MenuItemButton(
                  onPressed: () async {
                    final confirmed = await confirmCreationAction(
                      context,
                      l.randomManager_deletePresetConfirm(current.name),
                    );
                    if (!confirmed || !context.mounted) return;
                    final deleted = await saveCreation(
                      context,
                      () => ref
                          .read(randomPresetNotifierProvider.notifier)
                          .deletePreset(current.id),
                    );
                    if (deleted && context.mounted) Navigator.pop(context);
                  },
                  child: Text(l.common_delete),
                ),
            ],
            builder: (_, controller, _) => CompactIconButton(
              tooltip: l.common_moreActions,
              icon: Icons.more_vert,
              onPressed: () =>
                  controller.isOpen ? controller.close() : controller.open(),
            ),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(14),
              child: CollectionSearchField(
                hintText: l.dictionary_searchGroups,
                onChanged: (value) =>
                    setState(() => query = PromptAudit.normalize(value)),
              ),
            ),
            Expanded(
              child: load.when(
                data: (data) => ListView(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            l.common_category,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                        if (writable)
                          TextButton.icon(
                            onPressed: newCategory,
                            icon: const Icon(Icons.add),
                            label: Text(l.tagLibrary_newCategory),
                          ),
                      ],
                    ),
                    const Divider(),
                    for (final group in data.groups)
                      if (_matches(group)) _group(current, group),
                    if (query.isEmpty ||
                        PromptAudit.normalize(l.studio_else).contains(query))
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(l.studio_else),
                        subtitle: Text(l.dictionary_otherHint),
                      ),
                  ],
                ),
                loading: () => AppStateView.loading(title: l.common_loading),
                error: (_, _) =>
                    AppStateView.error(title: l.studioPicker_failed),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(14),
              child: SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed:
                      current.isDefault && !supportsOfficialDictionary(model)
                      ? null
                      : () => openDictionaryRules(ref, current),
                  icon: const Icon(Icons.tune),
                  label: Text(l.dictionary_rules),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  bool _matches(StudioGroup group) {
    String categoryName(RandomCategory? category) => category == null
        ? group.name
        : context.l10n.randomCategoryName(category);
    if (query.isEmpty ||
        PromptAudit.normalize(categoryName(group.category)).contains(query)) {
      return true;
    }
    return group.sections.any(
      (s) =>
          PromptAudit.normalize(s.name).contains(query) ||
          s.terms.any((t) => PromptAudit.normalize(t).contains(query)),
    );
  }

  Widget _group(RandomPreset preset, StudioGroup group) {
    final l = context.l10n;
    final category = group.category;
    final open = expanded.contains(group.key) || query.isNotEmpty;
    return Column(
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(open ? Icons.expand_more : Icons.chevron_right),
          title: Text(
            category == null ? group.name : l.randomCategoryName(category),
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          onTap: () => setState(() {
            if (!expanded.add(group.key)) expanded.remove(group.key);
          }),
          trailing: !writable || category == null
              ? null
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: l.dictionary_rules,
                      icon: const Icon(Icons.tune),
                      onPressed: () => _categoryRules(preset, category),
                    ),
                    _menu(
                      (action) => _arrangeCategory(category, action),
                      preset.categories.indexWhere((c) => c.id == category.id),
                      preset.categories.length,
                      rename: !category.isBuiltin,
                      delete: !category.isBuiltin,
                    ),
                  ],
                ),
        ),
        if (open) ...[
          for (final (index, section) in group.sections.indexed)
            _section(preset, category, section, index, group.sections.length),
          if (writable && category != null)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Padding(
                padding: const EdgeInsetsDirectional.only(start: 26),
                child: TextButton.icon(
                  onPressed: () => AddTagGroupDialog.show(
                    context,
                    category: category,
                    presetId: preset.id,
                  ),
                  icon: const Icon(Icons.add),
                  label: Text(l.randomManager_addTagGroup),
                ),
              ),
            ),
        ],
        const Divider(height: 1),
      ],
    );
  }

  Widget _section(
    RandomPreset preset,
    RandomCategory? category,
    StudioSectionTerms section,
    int index,
    int length,
  ) {
    final group = section.group;
    return ListTile(
      contentPadding: const EdgeInsetsDirectional.only(start: 35),
      title: Text(
        group == null ? section.name : context.l10n.randomTagGroupName(group),
      ),
      onTap: group == null || category == null || !writable
          ? pick
          : () => TagGroupEditDialog.show(
              context,
              tagGroup: group,
              categoryId: category.id,
              presetId: preset.id,
            ),
      trailing: group == null || category == null || !writable
          ? null
          : _menu(
              (action) => _arrangeGroup(preset, category, group, action),
              index,
              length,
            ),
    );
  }

  Widget _menu(
    ValueChanged<_Arrange> action,
    int index,
    int count, {
    bool rename = true,
    bool delete = true,
  }) {
    final l = context.l10n;
    return LocalMenuAnchor(
      menuChildren: [
        if (rename)
          MenuItemButton(
            onPressed: () => action(_Arrange.rename),
            child: Text(l.common_rename),
          ),
        if (index > 0)
          MenuItemButton(
            onPressed: () => action(_Arrange.previous),
            child: Text(l.tagMode_movePrevious),
          ),
        if (index + 1 < count)
          MenuItemButton(
            onPressed: () => action(_Arrange.next),
            child: Text(l.tagMode_moveNext),
          ),
        if (delete)
          MenuItemButton(
            onPressed: () => action(_Arrange.delete),
            child: Text(l.common_delete),
          ),
      ],
      builder: (_, controller, _) => CompactIconButton(
        tooltip: l.common_moreActions,
        icon: Icons.more_vert,
        onPressed: () =>
            controller.isOpen ? controller.close() : controller.open(),
      ),
    );
  }

  Future<void> _arrangeCategory(
    RandomCategory category,
    _Arrange action,
  ) async {
    if (action == _Arrange.rename) {
      final name = await _name(context.l10n.common_rename, category.name);
      if (name != null && mounted) {
        await change((p) {
          final current = p.categories
              .where((c) => c.id == category.id)
              .firstOrNull;
          return current == null
              ? p
              : p.updateCategory(current.copyWith(name: name));
        });
      }
      return;
    }
    if (action == _Arrange.delete &&
        !await confirmCreationAction(
          context,
          context.l10n.common_confirmDelete,
        )) {
      return;
    }
    if (!mounted) return;
    await change(
      (p) => p.updateCategories(
        _arrange(p.categories, (c) => c.id == category.id, action),
      ),
    );
  }

  Future<void> _arrangeGroup(
    RandomPreset preset,
    RandomCategory category,
    RandomTagGroup group,
    _Arrange action,
  ) async {
    if (action == _Arrange.rename) {
      await TagGroupEditDialog.show(
        context,
        tagGroup: group,
        categoryId: category.id,
        presetId: preset.id,
      );
      return;
    }
    if (action == _Arrange.delete &&
        !await confirmCreationAction(
          context,
          context.l10n.common_confirmDelete,
        )) {
      return;
    }
    if (!mounted) return;
    await change((p) {
      final current = p.categories
          .where((c) => c.id == category.id)
          .firstOrNull;
      if (current == null) return p;
      return p.updateCategory(
        current.copyWith(
          groups: _arrange(current.groups, (g) => g.id == group.id, action),
        ),
      );
    });
  }

  List<T> _arrange<T>(
    List<T> source,
    bool Function(T) matches,
    _Arrange action,
  ) {
    final list = [...source];
    final at = list.indexWhere(matches);
    if (at < 0) return list;
    if (action == _Arrange.delete) {
      list.removeAt(at);
      return list;
    }
    final to = at + (action == _Arrange.previous ? -1 : 1);
    if (to >= 0 && to < list.length) list.insert(to, list.removeAt(at));
    return list;
  }

  Future<void> _categoryRules(RandomPreset preset, RandomCategory category) =>
      showStudioForm<void>(
        context: context,
        expandCompact: true,
        builder: (_, scroll) => Consumer(
          builder: (ctx, ref, _) {
            final p = ref
                .watch(randomPresetNotifierProvider)
                .presets
                .where((p) => p.id == preset.id)
                .firstOrNull;
            final current = p?.categories
                .where((c) => c.id == category.id)
                .firstOrNull;
            return ListView(
              controller: scroll,
              padding: const EdgeInsets.all(12),
              children: [
                ListTile(
                  title: Text(ctx.l10n.dictionary_rules),
                  trailing: IconButton(
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close),
                  ),
                ),
                if (current != null)
                  CategoryCard(
                    category: current,
                    presetId: preset.id,
                    initiallyExpanded: true,
                  ),
              ],
            );
          },
        ),
      );
}
