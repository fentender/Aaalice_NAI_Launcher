import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image/image.dart' as img;

import '../../../../design_system/collection_controls.dart';
import '../../../../design_system/layouts/adaptive_presenter.dart';
import '../../../../design_system/theme/core/layered_surface_style.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../prompt/domain/studio_draft.dart';
import '../../../prompt/domain/studio_presets.dart';
import '../../../prompt/domain/studio_selection.dart';
import '../../../prompt/providers/fixed_tags_provider.dart';
import '../../../prompt/utils/prompt_edit_document.dart';
import '../../../../app/composition/creation_feedback.dart';
import 'material_picker.dart';
import 'studio_button.dart';
import 'studio_editor.dart' show StudioEditor;
import 'studio_icons.dart';

/// 桌面弹窗挂到顶层导航器，显式带入当前作品的标题、按钮和强调色。
Future<T?> showStudioForm<T>({
  required BuildContext context,
  required AdaptivePanelBuilder builder,
  bool expandCompact = false,
}) {
  final theme = Theme.of(context);
  return AdaptivePresenter.showForm<T>(
    context: context,
    showHeader: false,
    expandCompact: expandCompact,
    builder: (ctx, scroll) => Theme(data: theme, child: builder(ctx, scroll)),
  );
}

class DictionaryPromptSides extends StatelessWidget {
  const DictionaryPromptSides({
    super.key,
    required this.side,
    required this.changed,
  });
  final int side;
  final ValueChanged<int> changed;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final colors = Theme.of(context).colorScheme;
    return SegmentedButton<int>(
      showSelectedIcon: false,
      style: ButtonStyle(
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
        side: WidgetStatePropertyAll(BorderSide(color: colors.outlineVariant)),
        backgroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? colors.primary
              : colors.surfaceContainerHighest,
        ),
        foregroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? colors.onPrimary
              : colors.onSurface,
        ),
      ),
      segments: [
        ButtonSegment(value: 0, label: Text(l.studio_positive)),
        ButtonSegment(value: 1, label: Text(l.studio_negative)),
      ],
      selected: {side},
      onSelectionChanged: (value) => changed(value.single),
    );
  }
}

typedef PresetLabel = String Function(int field);
typedef PresetTermPicker =
    Future<List<String>?> Function(BuildContext, int side);

class PresetContext {
  const PresetContext(
    this.doc,
    this.image,
    this.scope,
    this.draw,
    this.hidden, {
    this.pickTerms,
    this.model,
  });
  final PresetTermPicker? pickTerms;
  final String? model;
  final StudioDraft doc;
  final Uint8List? image;
  final PresetLabel scope;
  final DrawIcon draw;
  final Set<String> hidden;

  Future<StudioPreset?> browse(BuildContext context) =>
      showStudioForm<StudioPreset>(
        context: context,
        expandCompact: true,
        builder: (ctx, scroll) => _Library(this, scroll),
      );

  Future<StudioPreset?> edit(BuildContext context, StudioPreset preset) =>
      showStudioForm<StudioPreset>(
        context: context,
        expandCompact: true,
        builder: (ctx, scroll) => _Edit(this, preset, scroll),
      );

  Future<List<String>?> chooseWorkTerms(BuildContext context, int? side) =>
      showStudioForm<List<String>>(
        context: context,
        expandCompact: true,
        builder: (_, scroll) => _Choose(this, scroll, side),
      );

  Future<void> delete(WidgetRef ref, StudioPreset preset) async {
    if (!await confirmCreationAction(
          ref.context,
          ref.context.l10n.config_deletePreset,
        ) ||
        !ref.context.mounted) {
      return;
    }
    await saveCreation(ref.context, () async {
      if (preset.fixed case final entry?) {
        await ref
            .read(fixedTagsNotifierProvider.notifier)
            .deleteEntry(entry.id);
      }
      await ref
          .read(studioShelfProvider.notifier)
          .change((s) => s.remove(preset.id));
    });
  }
}

Widget presetCover(StudioPreset p, {double? size}) {
  final bytes = p.cover;
  return ClipRRect(
    borderRadius: BorderRadius.circular(8),
    child: SizedBox(
      width: size,
      height: size,
      child: bytes == null
          ? ColoredBox(
              color: const Color(0xff343237),
              child: Center(
                child: Icon(
                  Icons.collections_outlined,
                  size: size == null ? 36 : 18,
                ),
              ),
            )
          : Image.memory(
              bytes,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              frameBuilder: (_, child, frame, _) => frame == null
                  ? const ColoredBox(
                      color: Color(0xff343237),
                      child: Icon(Icons.collections_outlined, size: 18),
                    )
                  : child,
            ),
    ),
  );
}

class _Library extends ConsumerStatefulWidget {
  const _Library(this.data, this.scroll);
  final PresetContext data;
  final ScrollController? scroll;
  @override
  ConsumerState<_Library> createState() => _LibraryState();
}

enum _Action { edit, duplicate, favorite, delete }

class _LibraryState extends ConsumerState<_Library> {
  final _search = TextEditingController();
  String query = '';
  int tab = 0;
  final filter = <String>{};

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> menu(_Action action, StudioPreset p) async {
    final store = ref.read(studioShelfProvider.notifier);
    switch (action) {
      case _Action.edit:
        await widget.data.edit(context, p);
      case _Action.duplicate:
        await widget.data.edit(
          context,
          StudioPreset.create(
            p.name,
            p.fields,
          ).copy(cover: p.cover, categories: p.categories),
        );
      case _Action.favorite:
        await saveCreation(
          context,
          () => store.change((s) => s.put(p.copy(favorite: !p.favorite))),
        );
      case _Action.delete:
        await widget.data.delete(ref, p);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final shelf = ref.watch(studioShelfProvider);
    final all = shelf.available(ref.watch(fixedTagsNotifierProvider).entries);
    final activeFilter = {
      for (final category in shelf.categories)
        if (filter.contains(category.id)) category.id,
    };
    final entries = all.where((p) {
      if (tab == 1 && !shelf.recent.contains(p.id) || tab == 2 && !p.favorite) {
        return false;
      }
      if (activeFilter.isNotEmpty && !p.categories.any(activeFilter.contains)) {
        return false;
      }
      if (p.fields
          .expand(StudioSelection.keys)
          .any(widget.data.hidden.contains)) {
        return false;
      }
      return PromptAudit.normalize(
        [
          p.name,
          ...p.fields,
          for (final c in shelf.categories)
            if (p.categories.contains(c.id)) c.name,
        ].join(' '),
      ).contains(query);
    }).toList();
    if (tab == 1) {
      entries.sort(
        (a, b) =>
            shelf.recent.indexOf(a.id).compareTo(shelf.recent.indexOf(b.id)),
      );
    }
    return CustomScrollView(
      controller: widget.scroll,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.all(12),
          sliver: SliverList.list(
            children: [
              _Header(
                l.studio_presets,
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(l.common_close),
                ),
                IconButton(
                  tooltip: l.common_new,
                  icon: const Icon(Icons.add),
                  onPressed: () => widget.data.edit(
                    context,
                    StudioPreset.create('', const ['', '']),
                  ),
                ),
              ),
              CollectionSearchField(
                controller: _search,
                hintText: l.studio_findPreset,
                clearTooltip: l.common_clear,
                onChanged: (s) =>
                    setState(() => query = PromptAudit.normalize(s)),
              ),
              Row(
                children: [
                  Expanded(
                    child: StudioPromptTabs(
                      labels: [
                        l.showroom_all,
                        l.studio_recent,
                        l.common_favorite,
                      ],
                      active: tab,
                      choose: (i) => setState(() => tab = i),
                    ),
                  ),
                  if (shelf.categories.isNotEmpty)
                    TextButton(
                      onPressed: () async {
                        final next = await chooseCategories(
                          context,
                          ref,
                          widget.data.draw,
                          filter,
                        );
                        if (mounted && next != null) {
                          setState(() {
                            filter
                              ..clear()
                              ..addAll(next);
                          });
                        }
                      },
                      child: Text(l.common_filter),
                    ),
                ],
              ),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final c in shelf.categories)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: FilterChip(
                          avatar: categoryIcon(context, c.icon),
                          showCheckmark: false,
                          side: filter.contains(c.id)
                              ? BorderSide(
                                  color: Theme.of(context).colorScheme.primary,
                                )
                              : null,
                          selectedColor: Theme.of(
                            context,
                          ).colorScheme.surfaceContainerHighest,
                          labelStyle: TextStyle(
                            color: Theme.of(context).colorScheme.onSurface,
                            fontWeight: filter.contains(c.id)
                                ? FontWeight.w600
                                : null,
                          ),
                          label: Text(c.name),
                          selected: filter.contains(c.id),
                          onSelected: (selected) => setState(() {
                            if (selected) {
                              filter.add(c.id);
                            } else {
                              filter.remove(c.id);
                            }
                          }),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        SliverList.builder(
          itemCount: (entries.length + 1) ~/ 2,
          itemBuilder: (_, row) => Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final index in [row * 2, row * 2 + 1])
                Expanded(
                  child: index < entries.length
                      ? card(entries[index])
                      : const SizedBox.shrink(),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget card(StudioPreset p) {
    final l = context.l10n;
    return Padding(
      padding: const EdgeInsets.all(8),
      child: Column(
        children: [
          InkWell(
            onTap: () => Navigator.pop(context, p),
            child: AspectRatio(aspectRatio: 1.35, child: presetCover(p)),
          ),
          Row(
            children: [
              Expanded(
                child: Text(
                  p.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              PopupMenuButton<_Action>(
                onSelected: (a) => menu(a, p),
                itemBuilder: (_) => [
                  for (final (i, label) in [
                    l.common_edit,
                    l.studio_saveAs,
                    p.favorite ? l.common_unfavorite : l.common_favorite,
                    l.common_delete,
                  ].indexed)
                    CheckedPopupMenuItem(
                      value: _Action.values[i],
                      checked: i == 2 && p.favorite,
                      child: Text(label),
                    ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header(this.title, this.left, this.right);
  final String title;
  final Widget left, right;
  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: Align(alignment: Alignment.centerLeft, child: left),
      ),
      Expanded(
        flex: 2,
        child: Text(
          title,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.titleMedium,
        ),
      ),
      Expanded(
        child: Align(alignment: Alignment.centerRight, child: right),
      ),
    ],
  );
}

class _Edit extends ConsumerStatefulWidget {
  const _Edit(this.data, this.preset, this.scroll);
  final PresetContext data;
  final StudioPreset preset;
  final ScrollController? scroll;
  @override
  ConsumerState<_Edit> createState() => _EditState();
}

class _EditState extends ConsumerState<_Edit> {
  late final name = TextEditingController(text: widget.preset.name);
  late var terms = StudioDraft(
    widget.preset.fixed == null
        ? widget.preset.fields
        : [
            for (final value in widget.preset.fields)
              value.isEmpty ? '' : widget.preset.fixed!.content,
          ],
    library: widget.data.doc.library,
    libraryId: widget.data.doc.libraryId,
    groupKeys: widget.data.doc.groupKeys,
  );
  late var categories = {...widget.preset.categories};
  late Uint8List? cover = widget.preset.cover;
  bool busy = false;
  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  Future<void> chooseCover() async {
    final materials = await pickCreationMaterials(
      context,
      source: MaterialSource.library,
    );
    final material = materials?.firstOrNull;
    if (!mounted || material == null) return;
    setCover(material.bytes);
  }

  void setCover(Uint8List bytes) {
    final image = img.decodeImage(bytes);
    if (image == null) throw const FormatException('Invalid cover');
    setState(
      () => cover = img.encodeJpg(
        img.copyResizeCropSquare(image, size: 320),
        quality: 85,
      ),
    );
  }

  Future<void> editTerms() async {
    final data = widget.data;
    final preset = widget.preset;
    final theme = Theme.of(context);
    final next = await Navigator.of(context, rootNavigator: true)
        .push<StudioDraft>(
          MaterialPageRoute(
            builder: (_) => Theme(
              data: theme,
              child: StudioEditor.preset(
                source: data,
                initial: terms,
                allowedSide: preset.fixed == null
                    ? null
                    : preset.fields.indexWhere((raw) => raw.isNotEmpty),
              ),
            ),
          ),
        );
    if (mounted && next != null) setState(() => terms = next);
  }

  Future<void> _chooseCategories() async {
    final next = await chooseCategories(
      context,
      ref,
      widget.data.draw,
      categories,
    );
    if (mounted && next != null) setState(() => categories = next);
  }

  Future<void> save() async {
    setState(() => busy = true);
    final currentCategories = ref.read(studioShelfProvider).categories;
    final preset = widget.preset.copy(
      name: name.text.trim(),
      fields: terms.fields,
      categories: {
        for (final c in currentCategories)
          if (categories.contains(c.id)) c.id,
      },
      cover: cover,
    );
    final saved = await saveStudioPreset(ref, preset);
    if (!mounted) return;
    if (saved != null) {
      Navigator.pop(context, saved);
    } else {
      setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final shelf = ref.watch(studioShelfProvider);
    final isNew =
        widget.preset.fixed == null &&
        !shelf.presets.containsKey(widget.preset.id);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 14, 4),
          child: PresetFormHeader(
            title: isNew ? l.config_newPreset : l.studio_editPreset,
            action: l.common_save,
            onCancel: busy ? null : () => Navigator.pop(context),
            onAction: busy || name.text.trim().isEmpty || terms.words.isEmpty
                ? null
                : save,
          ),
        ),
        Flexible(
          child: ListView(
            controller: widget.scroll,
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
            children: [
              coverPicker(),
              const SizedBox(height: 16),
              TextField(
                key: const ValueKey('dictionary-preset-name'),
                controller: name,
                readOnly: busy,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(labelText: l.preset_presetName),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(l.studio_categories),
                  for (final c in shelf.categories)
                    if (categories.contains(c.id))
                      Chip(
                        avatar: categoryIcon(context, c.icon, size: 16),
                        label: Text(c.name),
                        side: BorderSide.none,
                      ),
                  IconButton.filledTonal(
                    tooltip: l.studio_categories,
                    onPressed: busy ? null : _chooseCategories,
                    icon: const Icon(Icons.add),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              promptEntry(),
            ],
          ),
        ),
      ],
    );
  }

  Widget coverPicker() {
    final l = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final workImage = widget.data.image;
    return Material(
      color: sectionSurfaceColor(colors),
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        alignment: AlignmentDirectional.bottomEnd,
        children: [
          Semantics(
            button: true,
            label: l.tagLibrary_selectImage,
            child: InkWell(
              key: const ValueKey('studio-preset-cover-picker'),
              onTap: busy ? null : chooseCover,
              child: SizedBox(
                width: double.infinity,
                height: 184,
                child: cover == null
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          spacing: 8,
                          children: [
                            Icon(
                              Icons.add_photo_alternate_outlined,
                              size: 28,
                              color: colors.onSurfaceVariant,
                            ),
                            Text(l.dictionary_cover),
                          ],
                        ),
                      )
                    : presetCover(widget.preset.copy(cover: cover)),
              ),
            ),
          ),
          if (cover != null || workImage != null)
            Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 4,
                children: [
                  if (workImage != null)
                    IconButton.filledTonal(
                      tooltip: l.dictionary_fromWork,
                      onPressed: busy ? null : () => setCover(workImage),
                      icon: const Icon(Icons.image_outlined),
                    ),
                  if (cover != null)
                    IconButton.filledTonal(
                      tooltip: l.tagLibrary_selectImage,
                      onPressed: busy ? null : chooseCover,
                      icon: const Icon(Icons.add_photo_alternate_outlined),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget promptEntry() {
    final l = context.l10n;
    final theme = Theme.of(context);
    return Material(
      color: sectionSurfaceColor(theme.colorScheme),
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        leading: const Icon(Icons.sell_outlined),
        title: Text(l.promptToken_prompt),
        trailing: const Icon(Icons.edit_outlined),
        onTap: busy ? null : editTerms,
        subtitle: terms.words.isEmpty
            ? null
            : Text(
                terms.fields.where((raw) => raw.trim().isNotEmpty).join(' · '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
      ),
    );
  }
}

List<String> mergeStudioPresetFields(
  List<String> existing,
  List<String> added,
) {
  final merged = [...existing];
  for (final (i, text) in added.indexed) {
    if (i == merged.length) merged.add('');
    if (text.isEmpty) continue;
    final seen = {
      for (final span in PromptEditDocument.parse(merged[i])) span.raw,
    };
    merged[i] = [
      if (merged[i].isNotEmpty) merged[i],
      for (final span in PromptEditDocument.parse(text))
        if (seen.add(span.raw)) span.raw,
    ].join(', ');
  }
  return merged;
}

/// 原有固定词仍写回原词条，普通预设只写入共享预设架。
Future<StudioPreset?> saveStudioPreset(
  WidgetRef ref,
  StudioPreset preset,
) async {
  final store = ref.read(studioShelfProvider.notifier);
  final fixed = ref.read(fixedTagsNotifierProvider.notifier);
  var saved = preset;
  final ok = await saveCreation(ref.context, () async {
    if (preset.fixed case final entry?) {
      final updated = entry.copyWith(
        name: preset.name,
        content: preset.fields.firstWhere((s) => s.isNotEmpty),
        updatedAt: DateTime.now(),
      );
      await fixed.updateEntry(updated);
      saved = StudioPreset.legacy(updated).copy(
        cover: preset.cover,
        categories: preset.categories,
        global: preset.global,
        models: preset.models,
        favorite: preset.favorite,
      );
    }
    await store.change((s) => s.put(saved));
  });
  return ok ? saved : null;
}

class _Choose extends StatefulWidget {
  const _Choose(this.data, this.scroll, this.side);
  final PresetContext data;
  final ScrollController? scroll;
  final int? side;
  @override
  State<_Choose> createState() => _ChooseState();
}

class _ChooseState extends State<_Choose> {
  final selected = <String>{};
  late int side = widget.side ?? 0;
  final _search = TextEditingController();
  String query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final doc = widget.data.doc;
    return Column(
      children: [
        _Header(
          l.studio_selectTerms,
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l.common_cancel),
          ),
          TextButton(
            onPressed: selected.isEmpty
                ? null
                : () => Navigator.pop(
                    context,
                    doc.project((w) => selected.contains(w.id)),
                  ),
            child: Text(l.editor_done),
          ),
        ),
        Expanded(
          child: ListView(
            controller: widget.scroll,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            children: [
              CollectionSearchField(
                controller: _search,
                hintText: l.studioPicker_hint,
                clearTooltip: l.common_clear,
                onChanged: (s) =>
                    setState(() => query = PromptAudit.normalize(s)),
              ),
              StudioPromptTabs(
                labels: [
                  if (widget.side != 1) l.studio_positive,
                  if (widget.side != 0) l.studio_negative,
                ],
                active: widget.side == null ? side : 0,
                choose: (i) => setState(() => side = widget.side ?? i),
              ),
              for (var i = side; i < doc.fields.length; i += 2) ...[
                Text(widget.data.scope(i)),
                for (final w in doc.words.where(
                  (w) =>
                      w.field == i &&
                      w.normalized.contains(query) &&
                      !widget.data.hidden.contains(w.normalized),
                ))
                  CheckboxListTile(
                    value: selected.contains(w.id),
                    title: Text(w.display),
                    onChanged: (v) => setState(() {
                      if (v == true) {
                        selected.add(w.id);
                      } else {
                        selected.remove(w.id);
                      }
                    }),
                  ),
              ],
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              Expanded(
                child: Text('${l.studioPicker_selected} ${selected.length}'),
              ),
              TextButton(
                onPressed: () => setState(selected.clear),
                child: Text(l.common_clear),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

Future<Set<String>?> chooseCategories(
  BuildContext context,
  WidgetRef ref,
  DrawIcon draw,
  Set<String> initial,
) async {
  if (ref.read(studioShelfProvider).categories.isEmpty) {
    final created = await editCategory(context, draw);
    return created == null ? null : {created.id};
  }
  final selected = {...initial};
  return showStudioForm<Set<String>>(
    context: context,
    builder: (ctx, scroll) => Consumer(
      builder: (ctx, ref, _) {
        final list = ref.watch(studioShelfProvider).categories;
        final l = ctx.l10n;
        return StatefulBuilder(
          builder: (ctx, refresh) => ListView(
            shrinkWrap: true,
            controller: scroll,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
                child: PresetFormHeader(
                  title: l.studio_categories,
                  action: l.editor_done,
                  onCancel: () => Navigator.pop(ctx),
                  onAction: () => Navigator.pop(ctx, {
                    for (final c in list)
                      if (selected.contains(c.id)) c.id,
                  }),
                ),
              ),
              for (final (i, c) in list.indexed)
                ListTile(
                  leading: Icon(
                    selected.contains(c.id)
                        ? Icons.check_box
                        : Icons.check_box_outline_blank,
                  ),
                  title: Row(
                    spacing: 8,
                    children: [
                      categoryIcon(ctx, c.icon, size: 18),
                      Expanded(child: Text(c.name)),
                    ],
                  ),
                  selected: selected.contains(c.id),
                  selectedTileColor: Theme.of(ctx).colorScheme.primaryContainer,
                  selectedColor: Theme.of(ctx).colorScheme.onPrimaryContainer,
                  onTap: () => refresh(() {
                    if (!selected.add(c.id)) selected.remove(c.id);
                  }),
                  trailing: PresetCategoryMenu(
                    category: c,
                    draw: draw,
                    canMoveUp: i > 0,
                    canMoveDown: i + 1 < list.length,
                  ),
                ),
              ListTile(
                leading: const Icon(Icons.add),
                title: Text(l.tagLibrary_newCategory),
                onTap: () async {
                  final next = await editCategory(ctx, draw);
                  if (next != null && ctx.mounted) {
                    refresh(() => selected.add(next.id));
                  }
                },
              ),
            ],
          ),
        );
      },
    ),
  );
}
