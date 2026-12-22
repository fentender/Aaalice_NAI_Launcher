import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image/image.dart' as img;

import '../../../../shared/adaptive/adaptive_presenter.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../shared/widgets/common/themed_input_dialog.dart';
import '../../studio_draft.dart';
import '../../studio_presets.dart';
import '../../studio_selection.dart';
import '../../../prompt/providers/fixed_tags_provider.dart';
import '../../../prompt/utils/prompt_edit_document.dart';
import 'creation_actions.dart';
import 'material_picker.dart';
import 'studio_button.dart';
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
    this.group,
    this.draw,
    this.hidden, {
    this.pickTerms,
  });
  final PresetTermPicker? pickTerms;
  final StudioDraft doc;
  final Uint8List? image;
  final PresetLabel scope, group;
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
  String query = '';
  int tab = 0;
  final filter = <String>{};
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
    final entries = all.where((p) {
      if (tab == 1 && !shelf.recent.contains(p.id) || tab == 2 && !p.favorite) {
        return false;
      }
      if (filter.isNotEmpty && !p.categories.any(filter.contains)) return false;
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
              TextField(
                onChanged: (s) =>
                    setState(() => query = PromptAudit.normalize(s)),
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search),
                  hintText: l.studio_findPreset,
                ),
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
                  TextButton(
                    onPressed: () async {
                      final next = await chooseCategories(
                        context,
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
                    l.common_copy,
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
  );
  late var categories = {...widget.preset.categories};
  late Uint8List? cover = widget.preset.cover;
  int side = 0;
  bool busy = false;
  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  Future<void> chooseCover() async {
    final l = context.l10n;
    final fromWork = await showDialog<bool>(
      context: context,
      builder: (ctx) => SimpleDialog(
        children: [
          if (widget.data.image != null)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(l.studio_work),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l.common_select),
          ),
        ],
      ),
    );
    if (fromWork == null || !mounted) return;
    final bytes = fromWork
        ? widget.data.image
        : (await pickCreationMaterials(context))?.firstOrNull?.bytes;
    if (bytes == null || !mounted) return;
    final image = img.decodeImage(bytes);
    if (image == null) throw const FormatException('Invalid cover');
    setState(
      () => cover = img.encodeJpg(
        img.copyResizeCropSquare(image, size: 320),
        quality: 85,
      ),
    );
  }

  Future<void> select() async {
    final fixedSide = widget.preset.fixed == null
        ? null
        : widget.preset.fields.indexWhere((s) => s.isNotEmpty);
    final picker = widget.data.pickTerms;
    final result = picker == null
        ? await widget.data.chooseWorkTerms(context, fixedSide)
        : await picker(context, fixedSide ?? side);
    if (!mounted || result == null) return;
    final fixed = widget.preset.fixed;
    final fields = fixed == null
        ? result
        : [
            for (final (i, s) in widget.preset.fields.indexed)
              if (s.isEmpty)
                ''
              else
                [
                  for (final (j, value) in result.indexed)
                    if (j % 2 == i && value.isNotEmpty) value,
                ].join(', '),
          ];
    setState(
      () => terms = terms.copy(
        fields: mergeStudioPresetFields(terms.fields, fields),
      ),
    );
  }

  Future<void> _chooseCategories() async {
    final next = await chooseCategories(context, widget.data.draw, categories);
    if (mounted && next != null) setState(() => categories = next);
  }

  Future<void> editRaw(StudioWord word) async {
    final l = context.l10n;
    final value = await ThemedInputDialog.show(
      context: context,
      title: '${l.common_edit} · ${l.tagMode_weight}',
      initialValue: word.span.raw,
      validator: (value) {
        final parsed = PromptEditDocument.parse(value);
        return parsed.length == 1 && parsed.single.complete
            ? null
            : l.tagMode_invalidSyntax;
      },
    );
    if (!mounted || value == null || !terms.words.contains(word)) return;
    final next = terms.editField(
      word.field,
      terms.fields[word.field].replaceRange(
        word.span.start,
        word.span.end,
        value.trim(),
      ),
    );
    if (next != null) setState(() => terms = next);
  }

  Future<void> save() async {
    setState(() => busy = true);
    final preset = widget.preset.copy(
      name: name.text.trim(),
      fields: terms.fields,
      categories: categories,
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
    final mobileLibrary = widget.data.pickTerms != null;
    return ListView(
      controller: widget.scroll,
      padding: const EdgeInsets.all(12),
      children: [
        _Header(
          mobileLibrary &&
                  widget.preset.fixed == null &&
                  !shelf.presets.containsKey(widget.preset.id)
              ? l.config_newPreset
              : l.studio_editPreset,
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l.common_cancel),
          ),
          TextButton(
            style: mobileLibrary
                ? TextButton.styleFrom(
                    foregroundColor: Theme.of(context).colorScheme.primary,
                  )
                : null,
            onPressed: busy || name.text.trim().isEmpty || terms.words.isEmpty
                ? null
                : save,
            child: Text(l.common_save),
          ),
        ),
        if (mobileLibrary)
          TextField(
            key: const ValueKey('dictionary-preset-name'),
            controller: name,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(hintText: l.preset_presetName),
          )
        else
          SizedBox(
            height: 144,
            child: Stack(
              fit: StackFit.expand,
              children: [
                presetCover(widget.preset.copy(cover: cover)),
                Align(
                  alignment: Alignment.bottomCenter,
                  child: ColoredBox(
                    color: Colors.black54,
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: name,
                            onChanged: (_) => setState(() {}),
                            style: const TextStyle(color: Colors.white),
                            decoration: InputDecoration(
                              filled: false,
                              border: InputBorder.none,
                              suffixIcon: const Icon(
                                Icons.edit_outlined,
                                color: Colors.white,
                                size: 18,
                              ),
                              hintText: l.preset_presetName,
                            ),
                          ),
                        ),
                        IconButton(
                          onPressed: chooseCover,
                          tooltip: l.common_select,
                          icon: const Icon(
                            Icons.photo_outlined,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 16),
        if (!mobileLibrary) Text(l.studio_categories),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (mobileLibrary)
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 3),
                child: Text(
                  l.studio_categories,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
            for (final c in shelf.categories)
              if (categories.contains(c.id))
                if (mobileLibrary)
                  Chip(
                    avatar: categoryIcon(context, c.icon, size: 16),
                    label: Text(c.name),
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    side: BorderSide(
                      color: Theme.of(context).colorScheme.outlineVariant,
                    ),
                    backgroundColor: Theme.of(
                      context,
                    ).colorScheme.surfaceContainerHighest,
                  )
                else
                  InputChip(
                    avatar: categoryIcon(context, c.icon),
                    label: Text(c.name),
                    onDeleted: () => setState(() => categories.remove(c.id)),
                  ),
            if (mobileLibrary)
              IconButton.outlined(
                tooltip: l.common_category,
                onPressed: _chooseCategories,
                icon: const Icon(Icons.add),
              )
            else
              TextButton.icon(
                icon: const Icon(Icons.add),
                label: Text(l.common_category),
                onPressed: _chooseCategories,
              ),
          ],
        ),
        if (mobileLibrary)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(l.dictionary_cover),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 6,
              children: [
                if (cover != null)
                  presetCover(widget.preset.copy(cover: cover), size: 32),
                Text(l.tagLibrary_selectImage),
                const Icon(Icons.chevron_right),
              ],
            ),
            onTap: chooseCover,
          ),
        const Divider(),
        Row(
          children: [
            Expanded(child: Text(l.promptToken_prompt)),
            TextButton.icon(
              style: mobileLibrary
                  ? TextButton.styleFrom(
                      foregroundColor: Theme.of(context).colorScheme.primary,
                    )
                  : null,
              onPressed: select,
              icon: const Icon(Icons.add),
              label: Text(l.common_add),
            ),
          ],
        ),
        if (mobileLibrary)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: DictionaryPromptSides(
              side: side,
              changed: (i) => setState(() => side = i),
            ),
          )
        else
          StudioPromptTabs(
            labels: [l.studio_positive, l.studio_negative],
            active: side,
            choose: (i) => setState(() => side = i),
          ),
        if (mobileLibrary)
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final w in terms.words.where((w) => w.field % 2 == side))
                InputChip(
                  label: Text(w.display),
                  onPressed: () => editRaw(w),
                  onDeleted: () => setState(() {
                    terms = terms.copy(fields: terms.project((v) => v != w));
                  }),
                ),
            ],
          )
        else
          for (final w in terms.words.where((w) => w.field % 2 == side))
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(widget.data.group(terms.group(w))),
                      if (terms.fields.length > 2)
                        Text(
                          widget.data.scope(w.field),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(flex: 7, child: Text(w.display)),
                IconButton(
                  tooltip: l.vibe_remove,
                  onPressed: () => setState(
                    () => terms = StudioDraft(
                      terms.project((v) => v != w),
                      library: terms.library,
                    ),
                  ),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
        if (widget.preset.fixed != null ||
            shelf.presets.containsKey(widget.preset.id)) ...[
          const Divider(),
          TextButton(
            onPressed: () async {
              await widget.data.delete(ref, widget.preset);
              if (context.mounted &&
                  !ref
                      .read(studioShelfProvider)
                      .presets
                      .containsKey(widget.preset.id)) {
                Navigator.pop(context);
              }
            },
            child: Text(l.config_deletePreset),
          ),
        ],
      ],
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
  String query = '';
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
              TextField(
                decoration: InputDecoration(
                  hintText: l.studioPicker_hint,
                  prefixIcon: const Icon(Icons.search),
                ),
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
  DrawIcon draw,
  Set<String> initial,
) {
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
              _Header(
                l.studio_categories,
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(l.common_cancel),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx, selected),
                  child: Text(l.editor_done),
                ),
              ),
              for (final (i, c) in list.indexed)
                ListTile(
                  leading: categoryIcon(ctx, c.icon),
                  title: Text(c.name),
                  selected: selected.contains(c.id),
                  onTap: () => refresh(() {
                    if (!selected.add(c.id)) selected.remove(c.id);
                  }),
                  trailing: PopupMenuButton<String>(
                    onSelected: (action) async {
                      final store = ref.read(studioShelfProvider.notifier);
                      if (action == 'edit') {
                        await editCategory(ctx, draw, initial: c);
                        return;
                      }
                      if (action == 'delete' &&
                          await confirmCreationAction(
                            ctx,
                            l.common_confirmDelete,
                          )) {
                        await store.change((s) => s.withoutCategory(c.id));
                        selected.remove(c.id);
                      }
                      if (action == 'up' || action == 'down') {
                        final target = i + (action == 'up' ? -1 : 1);
                        await store.change(
                          (s) => s.copy(
                            categories: [...list]
                              ..removeAt(i)
                              ..insert(target, c),
                          ),
                        );
                      }
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(value: 'edit', child: Text(l.common_edit)),
                      if (i > 0)
                        PopupMenuItem(
                          value: 'up',
                          child: Text(l.tagMode_movePrevious),
                        ),
                      if (i + 1 < list.length)
                        PopupMenuItem(
                          value: 'down',
                          child: Text(l.tagMode_moveNext),
                        ),
                      PopupMenuItem(
                        value: 'delete',
                        child: Text(l.common_delete),
                      ),
                    ],
                  ),
                ),
              TextButton.icon(
                icon: const Icon(Icons.add),
                label: Text(l.common_category),
                onPressed: () async {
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
