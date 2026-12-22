import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../shared/themes/creation_theme.dart';
import '../../../shared/utils/localization_extension.dart';
import '../../../shared/widgets/common/app_toast.dart';
import '../../artwork/screens/generation/creation_actions.dart';
import '../../generation/providers/generation/generation_models.dart';
import 'prompt_scheme_source.dart';
import 'prompt_scheme_store.dart';

Future<T?> showSchemeSheet<T>(
  BuildContext context,
  WidgetBuilder builder, {
  bool enableDrag = true,
}) {
  final theme = CreationTheme.of(context);
  return showModalBottomSheet<T>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    enableDrag: enableDrag,
    backgroundColor: schemePanelColor(theme.colorScheme),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    builder: (context) => Theme(
      data: theme,
      child: Builder(builder: builder),
    ),
  );
}

class SchemeSheetBody extends StatelessWidget {
  const SchemeSheetBody({
    super.key,
    required this.title,
    required this.children,
    this.onClose,
  });
  final String title;
  final List<Widget> children;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        18,
        0,
        18,
        16 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        spacing: 12,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 9),
            child: Column(
              children: [
                Container(
                  width: 35,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Theme.of(
                      context,
                    ).colorScheme.onSurfaceVariant.withValues(alpha: .50),
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: MaterialLocalizations.of(
                        context,
                      ).closeButtonTooltip,
                      onPressed: onClose ?? () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ],
            ),
          ),
          ...children,
        ],
      ),
    ),
  );
}

Color schemePanelColor(ColorScheme colors) =>
    Color.alphaBlend(colors.onSurface.withValues(alpha: .045), colors.surface);

Widget schemePrimaryButton(
  BuildContext context,
  String label,
  VoidCallback? action,
) => FilledButton(
  onPressed: action,
  style: FilledButton.styleFrom(
    minimumSize: const Size(0, 45),
    textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
  ),
  child: Text(label),
);

class SchemeCategories extends StatelessWidget {
  const SchemeCategories({
    super.key,
    required this.categories,
    required this.selected,
    required this.onChanged,
  });
  final Map<String, String> categories;
  final Set<String> selected;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Wrap(
      spacing: 8,
      children: [
        for (final item in categories.entries)
          FilterChip(
            label: Text(item.value),
            selected: selected.contains(item.key),
            showCheckmark: false,
            shape: const StadiumBorder(),
            side: selected.contains(item.key)
                ? BorderSide(color: colors.primary.withValues(alpha: .50))
                : BorderSide.none,
            backgroundColor: colors.surfaceContainer,
            selectedColor: colors.primary.withValues(alpha: .12),
            labelStyle: TextStyle(
              color: selected.contains(item.key)
                  ? colors.primary
                  : colors.onSurfaceVariant,
            ),
            onSelected: (_) => onChanged(item.key),
          ),
      ],
    );
  }
}

class SchemeImageView extends StatelessWidget {
  const SchemeImageView(
    this.image, {
    super.key,
    this.fit = BoxFit.cover,
    this.cacheWidth,
  });
  final SchemeImage image;
  final BoxFit fit;
  final int? cacheWidth;

  @override
  Widget build(BuildContext context) => Image.file(
    File(image.path),
    fit: fit,
    cacheWidth: cacheWidth,
    width: double.infinity,
    height: double.infinity,
    errorBuilder: (_, _, _) =>
        const Center(child: Icon(Icons.broken_image_outlined)),
  );
}

Future<void> saveResultAsScheme(
  BuildContext context,
  GeneratedImage image, {
  List<GeneratedImage> batch = const [],
  String name = '',
}) async {
  final source = await PromptSchemeSource.fromResult(
    image,
    batch: batch,
    name: name,
  );
  if (!context.mounted) return;
  if (source == null) {
    AppToast.info(context, context.l10n.scheme_noPrompt);
    return;
  }
  await saveAsScheme(context, source);
}

Future<void> saveAsScheme(
  BuildContext context,
  PromptSchemeSource source,
) async {
  final saved = await showSchemeSheet<bool>(
    context,
    (_) => _SaveScheme(source),
    enableDrag: false,
  );
  if (saved == true && context.mounted) {
    AppToast.success(context, context.l10n.scheme_saved);
  }
}

class _SaveScheme extends ConsumerStatefulWidget {
  const _SaveScheme(this.source);
  final PromptSchemeSource source;

  @override
  ConsumerState<_SaveScheme> createState() => _SaveSchemeState();
}

class _SaveSchemeState extends ConsumerState<_SaveScheme> {
  final name = TextEditingController();
  final categories = <String>{};
  late int cover = widget.source.cover;
  late final selected = <int>{if (widget.source.images.isNotEmpty) cover};
  bool includeParameters = true;
  bool saving = false;
  bool named = false;
  PromptScheme? pending;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (named) return;
    name.text = widget.source.suggestedTitle(context.l10n.scheme_new);
    named = true;
  }

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    final source = widget.source;
    final scheme = source.create(
      id: const Uuid().v4(),
      name: name.text.trim(),
      categories: categories,
      includeParameters: includeParameters && source.hasParameters,
    );
    if (ref.read(promptSchemeShelfProvider).schemes.any(scheme.hasSamePrompt)) {
      FocusScope.of(context).unfocus();
      setState(() => pending = scheme);
      return;
    }
    await _persist(scheme);
  }

  Future<void> _persist(PromptScheme scheme, {String? appendTo}) async {
    final indices = selected.toList()..sort();
    final store = ref.read(promptSchemeShelfProvider.notifier);
    setState(() => saving = true);
    try {
      final success = await saveCreation(
        context,
        () => store.saveImages(
          scheme,
          [for (final index in indices) widget.source.images[index]],
          cover: selected.contains(cover) ? indices.indexOf(cover) : null,
          appendTo: appendTo,
        ),
      );
      if (success && mounted) Navigator.pop(context, true);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  void selectImage(int index) => setState(() {
    if (!selected.remove(index)) {
      if (selected.isEmpty) cover = index;
      selected.add(index);
    } else if (cover == index && selected.isNotEmpty) {
      cover = selected.first;
    }
  });

  Widget _duplicates(PromptScheme scheme, Iterable<PromptScheme> matches) {
    final l = context.l10n;
    return SchemeSheetBody(
      title: l.scheme_duplicate,
      onClose: () => setState(() => pending = null),
      children: [
        for (final match in matches) ...[
          ListTile(
            tileColor: Theme.of(context).colorScheme.surfaceContainerHigh,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
            leading: match.cover == null
                ? null
                : SizedBox.square(
                    dimension: 42,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: SchemeImageView(match.cover!, cacheWidth: 96),
                    ),
                  ),
            title: Text(match.name),
            subtitle: Text(
              match.draft.fields.first,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (selected.isNotEmpty)
            ListTile(
              leading: const Icon(Icons.collections_outlined),
              title: Text(l.scheme_append),
              subtitle: Text(l.scheme_keep),
              onTap: saving ? null : () => _persist(scheme, appendTo: match.id),
            ),
        ],
        ListTile(
          leading: const Icon(Icons.add),
          title: Text(l.scheme_saveNew),
          onTap: saving ? null : () => _persist(scheme),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final shelf = ref.watch(promptSchemeShelfProvider);
    final scheme = pending;
    return PopScope(
      canPop: !saving && pending == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !saving && pending != null) {
          setState(() => pending = null);
        }
      },
      child: scheme != null
          ? _duplicates(scheme, shelf.schemes.where(scheme.hasSamePrompt))
          : SchemeSheetBody(
              title: l.scheme_save,
              children: [
                TextField(
                  controller: name,
                  decoration: InputDecoration(
                    hintText: l.tagLibrary_name,
                    filled: true,
                    fillColor: colors.surface,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(
                        color: colors.onSurface.withValues(alpha: .12),
                      ),
                    ),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                if (shelf.categories.isNotEmpty)
                  SchemeCategories(
                    categories: shelf.categories,
                    selected: categories,
                    onChanged: (id) => setState(() {
                      if (!categories.remove(id)) categories.add(id);
                    }),
                  ),
                if (widget.source.images.isNotEmpty) ...[
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(l.scheme_examples),
                      Text(l.scheme_selectedCount(selected.length)),
                    ],
                  ),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      spacing: 7,
                      children: [
                        for (final (index, image)
                            in widget.source.images.indexed)
                          Tooltip(
                            message: l.scheme_setCover,
                            child: GestureDetector(
                              key: ValueKey('scheme-save-image-$index'),
                              onTap: () => selectImage(index),
                              onLongPress: () => setState(() {
                                selected.add(index);
                                cover = index;
                              }),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(11),
                                child: SizedBox.square(
                                  dimension:
                                      ((MediaQuery.sizeOf(context).width - 58) /
                                              4)
                                          .clamp(58, 92),
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      SchemeSourceImage(image),
                                      if (selected.contains(index))
                                        DecoratedBox(
                                          decoration: BoxDecoration(
                                            borderRadius: BorderRadius.circular(
                                              11,
                                            ),
                                            border: Border.all(
                                              color: colors.primary,
                                              width: 2,
                                            ),
                                          ),
                                        ),
                                      Positioned(
                                        top: 4,
                                        right: 4,
                                        child: Icon(
                                          selected.contains(index)
                                              ? Icons.check_circle
                                              : Icons.circle_outlined,
                                          size: 20,
                                          color: selected.contains(index)
                                              ? colors.primary
                                              : Colors.white,
                                        ),
                                      ),
                                      if (cover == index &&
                                          selected.contains(index))
                                        Positioned(
                                          left: 5,
                                          bottom: 5,
                                          child: DecoratedBox(
                                            decoration: BoxDecoration(
                                              color: Colors.black54,
                                              borderRadius:
                                                  BorderRadius.circular(4),
                                            ),
                                            child: Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 4,
                                                  ),
                                              child: Text(
                                                l.scheme_cover,
                                                style: const TextStyle(
                                                  color: Colors.white,
                                                  fontSize: 11,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
                if (widget.source.hasParameters)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(l.scheme_saveParams),
                    value: includeParameters,
                    onChanged: saving
                        ? null
                        : (value) => setState(() => includeParameters = value),
                  ),
                schemePrimaryButton(
                  context,
                  l.common_save,
                  saving || name.text.trim().isEmpty ? null : submit,
                ),
              ],
            ),
    );
  }
}
