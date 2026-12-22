import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../shared/themes/creation_theme.dart';
import '../../../shared/utils/localization_extension.dart';
import '../../artwork/screens/generation/creation_actions.dart';
import '../../artwork/studio_draft.dart';
import 'prompt_scheme_detail.dart';
import 'prompt_scheme_editor.dart';
import 'prompt_scheme_sheet.dart';
import 'prompt_scheme_store.dart';

void openPromptScheme(BuildContext context, PromptScheme scheme) {
  final theme = CreationTheme.of(context);
  Navigator.of(context, rootNavigator: true).push(
    MaterialPageRoute<void>(
      builder: (_) => Theme(
        data: theme,
        child: PromptSchemeDetail(
          scheme.id,
          initialPage: scheme.images
              .indexWhere((image) => image.id == scheme.cover?.id)
              .clamp(0, scheme.images.length),
        ),
      ),
    ),
  );
}

Future<void> newPromptScheme(BuildContext context) async {
  final theme = CreationTheme.of(context);
  await Navigator.of(context, rootNavigator: true).push(
    MaterialPageRoute<String>(
      builder: (_) => Theme(data: theme, child: const PromptSchemeEditor()),
    ),
  );
}

class PromptSchemeList extends ConsumerStatefulWidget {
  const PromptSchemeList({super.key});

  @override
  ConsumerState<PromptSchemeList> createState() => _PromptSchemeListState();
}

class _PromptSchemeListState extends ConsumerState<PromptSchemeList> {
  static const _minGridCardWidth = 216.0;
  static const _rowHeight = 76.0;

  final filters = <String>{};
  String query = '';
  bool compact = false;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final shelf = ref.watch(promptSchemeShelfProvider);
    final active = filters.where(shelf.categories.containsKey).toSet();
    final matches = shelf.schemes
        .where(
          (scheme) =>
              (active.isEmpty || scheme.categories.any(active.contains)) &&
              [
                scheme.name,
                ...scheme.draft.fields,
              ].any((part) => PromptAudit.normalize(part).contains(query)),
        )
        .toList();
    final inset = MediaQuery.sizeOf(context).width <= 350 ? 12.0 : 16.0;
    return Column(
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: inset),
          child: Row(
            spacing: 9,
            children: [
              Expanded(
                child: TextField(
                  onChanged: (value) =>
                      setState(() => query = PromptAudit.normalize(value)),
                  decoration: InputDecoration(
                    hintText: l.scheme_search,
                    prefixIcon: const Icon(Icons.search, size: 21),
                    prefixIconConstraints: const BoxConstraints.tightFor(
                      width: 42,
                      height: 40,
                    ),
                    isDense: true,
                    filled: true,
                    fillColor: colors.surfaceContainer,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(11),
                      borderSide: BorderSide.none,
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(11),
                      borderSide: BorderSide.none,
                    ),
                    contentPadding: const EdgeInsets.symmetric(vertical: 10),
                  ),
                ),
              ),
              IconButton(
                tooltip: compact ? l.common_grid : l.common_list,
                onPressed: () => setState(() => compact = !compact),
                icon: Icon(
                  compact ? Icons.grid_view : Icons.format_list_bulleted,
                ),
                color: colors.onSurface,
              ),
            ],
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(inset, 7, inset, 11),
          child: Row(
            children: [
              Flexible(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    spacing: 8,
                    children: [
                      _filter(
                        l.scheme_all,
                        active.isEmpty,
                        () => setState(filters.clear),
                      ),
                      for (final item in shelf.categories.entries)
                        _filter(
                          item.value,
                          active.contains(item.key),
                          () => setState(() {
                            if (!filters.remove(item.key)) {
                              filters.add(item.key);
                            }
                          }),
                        ),
                    ],
                  ),
                ),
              ),
              IconButton(
                tooltip: l.scheme_categories,
                icon: const Icon(Icons.tune, size: 20),
                onPressed: () => showSchemeSheet<void>(
                  context,
                  (_) => const _ManageCategories(),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: compact
              ? ListView.separated(
                  padding: EdgeInsets.symmetric(horizontal: inset),
                  itemCount: matches.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, index) => PromptSchemeRow(matches[index]),
                )
              : LayoutBuilder(
                  builder: (context, bounds) {
                    final spacing = inset <= 12 ? 9.0 : 12.0;
                    final width = bounds.maxWidth - inset * 2;
                    final columns = math.max(
                      2,
                      (width + spacing) ~/ (_minGridCardWidth + spacing),
                    );
                    final aspectRatio = inset <= 12 ? .71 : .75;
                    final cardWidth =
                        (width - (columns - 1) * spacing) / columns;
                    final shortLandscape =
                        MediaQuery.orientationOf(context) ==
                            Orientation.landscape &&
                        bounds.maxHeight < cardWidth / aspectRatio;

                    return GridView.builder(
                      padding: EdgeInsets.fromLTRB(inset, 0, inset, 16),
                      itemCount: matches.length,
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: columns,
                        crossAxisSpacing: spacing,
                        mainAxisSpacing: 12,
                        childAspectRatio: aspectRatio,
                        mainAxisExtent: shortLandscape ? _rowHeight : null,
                      ),
                      itemBuilder: (_, index) => shortLandscape
                          ? PromptSchemeRow(matches[index])
                          : _SchemeCard(matches[index]),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _filter(String label, bool selected, VoidCallback onTap) {
    final colors = Theme.of(context).colorScheme;
    return FilterChip(
      label: Text(label),
      labelStyle: TextStyle(
        color: selected ? colors.primary : colors.onSurfaceVariant,
        fontSize: 13,
      ),
      showCheckmark: false,
      selected: selected,
      onSelected: (_) => onTap(),
      shape: const StadiumBorder(),
      backgroundColor: colors.surfaceContainer,
      selectedColor: colors.primary.withValues(alpha: .10),
      side: selected
          ? BorderSide(color: colors.primary.withValues(alpha: .45))
          : BorderSide.none,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
  }
}

String _schemeSummary(PromptScheme scheme) =>
    scheme.draft.fields.where((part) => part.trim().isNotEmpty).firstOrNull ??
    scheme.notes;

class PromptSchemeRow extends StatelessWidget {
  const PromptSchemeRow(this.scheme, {super.key});
  final PromptScheme scheme;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: const EdgeInsets.symmetric(vertical: 6),
    leading: SizedBox.square(
      dimension: 54,
      child: _SchemeCover(scheme, compact: true),
    ),
    title: Text(scheme.name, maxLines: 1, overflow: TextOverflow.ellipsis),
    subtitle: Text(
      _schemeSummary(scheme),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ),
    trailing: _FavoriteButton(scheme),
    onTap: () => openPromptScheme(context, scheme),
  );
}

class _FavoriteButton extends ConsumerWidget {
  const _FavoriteButton(this.scheme);
  final PromptScheme scheme;

  @override
  Widget build(BuildContext context, WidgetRef ref) => SchemeFavorite(
    scheme,
    onPressed: () => saveCreation(
      context,
      () => ref
          .read(promptSchemeShelfProvider.notifier)
          .update(scheme.id, (item) => item.copyWith(favorite: !item.favorite)),
    ),
  );
}

class _SchemeCard extends StatelessWidget {
  const _SchemeCard(this.scheme);
  final PromptScheme scheme;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Expanded(
        child: InkWell(
          onTap: () => openPromptScheme(context, scheme),
          borderRadius: BorderRadius.circular(15),
          child: _SchemeCover(scheme),
        ),
      ),
      Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: () => openPromptScheme(context, scheme),
              child: Padding(
                padding: const EdgeInsets.only(left: 2),
                child: Text(
                  scheme.name,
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
          _FavoriteButton(scheme),
        ],
      ),
    ],
  );
}

class _SchemeCover extends StatelessWidget {
  const _SchemeCover(this.scheme, {this.compact = false});
  final PromptScheme scheme;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final cover = scheme.cover;
    return ClipRRect(
      borderRadius: BorderRadius.circular(compact ? 10 : 15),
      child: DecoratedBox(
        decoration: BoxDecoration(color: colors.surfaceContainerHigh),
        child: cover == null
            ? compact
                  ? const Icon(Icons.description_outlined)
                  : Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Icon(Icons.description_outlined, size: 20),
                          Flexible(
                            child: Text(
                              _schemeSummary(scheme),
                              maxLines: 4,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: colors.onSurfaceVariant),
                            ),
                          ),
                        ],
                      ),
                    )
            : Stack(
                fit: StackFit.expand,
                children: [
                  SchemeImageView(cover, cacheWidth: compact ? 128 : 480),
                  if (scheme.images.length > 1)
                    Positioned(
                      bottom: compact ? 3 : 8,
                      right: compact ? 3 : 8,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: .70),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: compact ? 3 : 7,
                            vertical: compact ? 2 : 4,
                          ),
                          child: Row(
                            spacing: 3,
                            children: [
                              Icon(
                                Icons.filter_none,
                                color: Colors.white,
                                size: compact ? 10 : 13,
                              ),
                              Text(
                                '${scheme.images.length}',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: compact ? 10 : 13,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
      ),
    );
  }
}

class _ManageCategories extends ConsumerWidget {
  const _ManageCategories();

  Future<void> rename(
    BuildContext context,
    WidgetRef ref, {
    String? id,
    String? name,
  }) async {
    final result = await showDialog<String>(
      context: context,
      builder: (_) => _CategoryName(name),
    );
    if (!context.mounted || result == null) return;
    await saveCreation(
      context,
      () => ref
          .read(promptSchemeShelfProvider.notifier)
          .setCategory(id ?? const Uuid().v4(), result),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    final categories = ref.watch(promptSchemeShelfProvider).categories;
    return SchemeSheetBody(
      title: l.scheme_categories,
      children: [
        for (final item in categories.entries)
          ListTile(
            title: Text(item.value),
            onTap: () => rename(context, ref, id: item.key, name: item.value),
            trailing: IconButton(
              tooltip: l.common_delete,
              onPressed: () => saveCreation(
                context,
                () => ref
                    .read(promptSchemeShelfProvider.notifier)
                    .setCategory(item.key, null),
              ),
              icon: const Icon(Icons.delete_outline),
            ),
          ),
        TextButton.icon(
          onPressed: () => rename(context, ref),
          icon: const Icon(Icons.add),
          label: Text(l.tagLibrary_newCategory),
        ),
      ],
    );
  }
}

class _CategoryName extends StatefulWidget {
  const _CategoryName(this.initial);
  final String? initial;

  @override
  State<_CategoryName> createState() => _CategoryNameState();
}

class _CategoryNameState extends State<_CategoryName> {
  late String value = widget.initial ?? '';

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.l10n.tagLibrary_categoryNameHint),
    content: TextFormField(
      initialValue: value,
      autofocus: true,
      onChanged: (changed) => setState(() => value = changed),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.l10n.common_cancel),
      ),
      TextButton(
        onPressed: value.trim().isEmpty
            ? null
            : () => Navigator.pop(context, value.trim()),
        child: Text(context.l10n.common_save),
      ),
    ],
  );
}
