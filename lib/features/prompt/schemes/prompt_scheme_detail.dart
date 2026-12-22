import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../core/platform/image_file_picker.dart';
import '../../../shared/utils/localization_extension.dart';
import '../../../shared/widgets/common/app_toast.dart';
import '../../artwork/screens/generation/creation_actions.dart';
import '../../artwork/screens/generation/studio_translations.dart';
import '../../artwork/studio_catalog.dart';
import '../../artwork/studio_draft.dart';
import 'prompt_scheme_canvas.dart';
import 'prompt_scheme_editor.dart';
import 'prompt_scheme_sheet.dart';
import 'prompt_scheme_store.dart';

enum _DetailSection { prompt, parameters, notes }

class PromptSchemeDetail extends ConsumerStatefulWidget {
  const PromptSchemeDetail(this.id, {super.key, required this.initialPage});
  final String id;
  final int initialPage;

  @override
  ConsumerState<PromptSchemeDetail> createState() => _PromptSchemeDetailState();
}

class _PromptSchemeDetailState extends ConsumerState<PromptSchemeDetail> {
  late final pages = PageController(initialPage: widget.initialPage);
  late int selected = widget.initialPage;
  bool showEmptyImages = false;
  var section = _DetailSection.prompt;

  PromptSchemeStore get store => ref.read(promptSchemeShelfProvider.notifier);

  @override
  void dispose() {
    pages.dispose();
    super.dispose();
  }

  Future<void> edit(PromptScheme scheme) => Navigator.of(context).push(
    MaterialPageRoute<String>(
      builder: (_) => PromptSchemeEditor(scheme: scheme),
    ),
  );

  Future<void> addPictures(PromptScheme scheme) async {
    final picked = await pickImageFiles(allowMultiple: true);
    if (!mounted || picked == null) return;
    await saveCreation(
      context,
      () => store.saveImages(scheme, [
        for (final image in picked.files)
          (filePath: null, readBytes: () => File(image.path!).readAsBytes()),
      ], appendTo: scheme.id),
    );
  }

  Future<void> delete(PromptScheme scheme) async {
    final l = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l.scheme_delete),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l.common_cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l.common_delete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final remove = store;
    final navigator = Navigator.of(context);
    final deleted = await saveCreation(context, () => remove.delete(scheme.id));
    if (mounted && deleted) {
      navigator.pop();
    }
  }

  Future<void> immerse(PromptScheme scheme, int index) async {
    final position = await Navigator.of(context).push<int>(
      MaterialPageRoute(
        builder: (_) => _ImmersiveSchemeImages(scheme.images, index),
      ),
    );
    if (position != null && mounted && pages.hasClients) {
      pages.jumpToPage(position);
    }
  }

  Widget pictures(
    PromptScheme scheme,
    ColorScheme colors,
    double inset,
    Size viewport,
  ) {
    final l = context.l10n;
    final images = scheme.images;
    if (images.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextButton.icon(
            onPressed: () => setState(() => showEmptyImages = !showEmptyImages),
            icon: Icon(showEmptyImages ? Icons.expand_less : Icons.expand_more),
            label: Text(l.scheme_examples),
          ),
          if (showEmptyImages)
            TextButton.icon(
              onPressed: () => addPictures(scheme),
              icon: const Icon(Icons.add_photo_alternate_outlined),
              label: Text(l.scheme_addImage),
            ),
        ],
      );
    }
    final index = selected.clamp(0, images.length - 1);
    final thumbSize = viewport.width <= 350 ? 46.0 : 52.0;
    final heroHeight = (viewport.height * (viewport.height <= 725 ? .28 : .34))
        .clamp(170.0, 380.0);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        inset,
        0,
        inset,
        viewport.width <= 350 ? 10 : 14,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: SizedBox(
              height: heroHeight,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  PageView.builder(
                    controller: pages,
                    itemCount: images.length,
                    onPageChanged: (index) => setState(() => selected = index),
                    itemBuilder: (_, i) => GestureDetector(
                      onTap: () => immerse(scheme, i),
                      child: SchemeImageView(images[i]),
                    ),
                  ),
                  Positioned(
                    bottom: 8,
                    right: 8,
                    child: InkWell(
                      onTap: () => immerse(scheme, index),
                      borderRadius: BorderRadius.circular(8),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: .70),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 4,
                          ),
                          child: Row(
                            spacing: 4,
                            children: [
                              const Icon(
                                Icons.fullscreen,
                                size: 16,
                                color: Colors.white,
                              ),
                              Text(
                                '${index + 1} / ${images.length}',
                                style: const TextStyle(
                                  fontSize: 13,
                                  color: Colors.white,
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
          ),
          SizedBox(height: viewport.height <= 725 ? 7 : 10),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              spacing: 8,
              children: [
                for (final (i, image) in images.indexed)
                  InkWell(
                    key: ValueKey('scheme-thumb-$i'),
                    onTap: () => pages.jumpToPage(i),
                    child: Container(
                      width: thumbSize,
                      height: thumbSize,
                      padding: i == index ? const EdgeInsets.all(2) : null,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(11),
                        border: i == index
                            ? Border.all(color: colors.primary, width: 2)
                            : null,
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(
                          i == index ? 8 : 11,
                        ),
                        child: SchemeImageView(image, cacheWidth: 136),
                      ),
                    ),
                  ),
                SizedBox.square(
                  dimension: thumbSize,
                  child: IconButton.outlined(
                    tooltip: l.scheme_addImage,
                    onPressed: () => addPictures(scheme),
                    style: IconButton.styleFrom(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(11),
                      ),
                      backgroundColor: colors.surfaceContainerHigh,
                      foregroundColor: colors.onSurfaceVariant,
                    ),
                    icon: const Icon(Icons.add),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget details(
    PromptScheme scheme,
    ColorScheme colors,
    double inset,
    bool compact,
  ) {
    final l = context.l10n;
    final chinese = ref.watch(studioChineseProvider);
    final setChinese = ref.read(studioChineseProvider.notifier).setEnabled;
    final labels = {
      _DetailSection.prompt: l.scheme_prompts,
      if (scheme.hasParameters) _DetailSection.parameters: l.scheme_params,
      _DetailSection.notes: l.scheme_notes,
    };
    Widget language(String label, bool value) => InkWell(
      onTap: () => setChinese(value),
      child: Center(
        child: Text(
          label,
          maxLines: 1,
          style: TextStyle(
            fontSize: compact ? 12 : 13,
            color: value == chinese
                ? colors.onSurface
                : colors.onSurfaceVariant,
            fontWeight: value == chinese ? FontWeight.w700 : FontWeight.w400,
          ),
        ),
      ),
    );
    return Container(
      padding: EdgeInsets.fromLTRB(inset, compact ? 10 : 13, inset, 14),
      decoration: BoxDecoration(
        color: schemePanelColor(colors),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(19)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                flex: 62,
                child: SchemeSegments(
                  labels: labels.values.toList(),
                  selected: labels.keys.toList().indexOf(section),
                  onChanged: (index) =>
                      setState(() => section = labels.keys.elementAt(index)),
                  surface: colors.surfaceContainerLowest,
                  compact: compact,
                ),
              ),
              Expanded(
                flex: 38,
                child: section != _DetailSection.prompt
                    ? const SizedBox(height: 44)
                    : SizedBox(
                        height: 44,
                        child: Row(
                          children: [
                            Expanded(child: language(l.scheme_en, false)),
                            Semantics(
                              toggled: chinese,
                              label: l.scheme_zh,
                              button: true,
                              child: InkWell(
                                onTap: () => setChinese(!chinese),
                                borderRadius: BorderRadius.circular(18),
                                child: SizedBox(
                                  height: 44,
                                  child: Center(
                                    child: AnimatedContainer(
                                      duration: const Duration(
                                        milliseconds: 140,
                                      ),
                                      width: 34,
                                      height: 20,
                                      padding: const EdgeInsets.all(3),
                                      decoration: BoxDecoration(
                                        color: chinese
                                            ? colors.primary.withValues(
                                                alpha: .32,
                                              )
                                            : colors.surfaceContainerHighest,
                                        borderRadius: BorderRadius.circular(18),
                                      ),
                                      alignment: chinese
                                          ? Alignment.centerRight
                                          : Alignment.centerLeft,
                                      child: CircleAvatar(
                                        radius: 7,
                                        backgroundColor: chinese
                                            ? colors.primary
                                            : colors.onSurface,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            Expanded(child: language(l.scheme_zh, true)),
                          ],
                        ),
                      ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          switch (section) {
            _DetailSection.prompt => StudioTranslations(
              editorLanguage: true,
              labels: scheme.draft.words.map((word) => word.label),
              child: _SchemeWords(
                scheme.draft,
                compact: compact,
                chinese: chinese,
              ),
            ),
            _DetailSection.parameters => Column(
              children: [
                for (final (i, (label, value)) in schemeParameterRows(
                  context,
                  scheme,
                ).indexed) ...[
                  if (i > 0) const Divider(height: 1),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 15),
                    child: Row(
                      spacing: 12,
                      children: [
                        Text(
                          label,
                          style: TextStyle(color: colors.onSurfaceVariant),
                        ),
                        Expanded(child: Text(value, textAlign: TextAlign.end)),
                      ],
                    ),
                  ),
                ],
              ],
            ),
            _DetailSection.notes => Padding(
              padding: const EdgeInsets.symmetric(vertical: 15),
              child: SelectableText(scheme.notes),
            ),
          },
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = ref
        .watch(promptSchemeShelfProvider)
        .schemes
        .where((item) => item.id == widget.id)
        .firstOrNull;
    if (scheme == null) return const Scaffold();
    final l = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final viewport = MediaQuery.sizeOf(context);
    final compact = viewport.width <= 350;
    final inset = compact ? 12.0 : 16.0;
    return Scaffold(
      appBar: AppBar(
        centerTitle: false,
        titleSpacing: 0,
        title: Text(
          scheme.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 18),
        ),
        actions: [
          SchemeFavorite(
            scheme,
            onPressed: () => saveCreation(
              context,
              () => store.update(
                scheme.id,
                (latest) => latest.copyWith(favorite: !latest.favorite),
              ),
            ),
          ),
          PopupMenuButton<VoidCallback>(
            tooltip: l.common_moreActions,
            icon: const Icon(Icons.more_horiz),
            onSelected: (action) => action(),
            itemBuilder: (_) => [
              if (scheme.images.isNotEmpty)
                PopupMenuItem(
                  value: () => saveCreation(
                    context,
                    () => store.update(
                      scheme.id,
                      (latest) => latest.copyWith(
                        coverId: scheme
                            .images[selected.clamp(0, scheme.images.length - 1)]
                            .id,
                      ),
                    ),
                  ),
                  child: Text(l.scheme_setCover),
                ),
              if (scheme.images.isNotEmpty)
                PopupMenuItem(
                  value: () => saveCreation(
                    context,
                    () => store.removeImage(
                      scheme.id,
                      scheme
                          .images[selected.clamp(0, scheme.images.length - 1)]
                          .id,
                    ),
                  ),
                  child: Text(l.scheme_removeImage),
                ),
              PopupMenuItem(
                value: () => saveCreation(
                  context,
                  () => store.save(
                    scheme.copyWith(id: const Uuid().v4(), favorite: false),
                  ),
                ),
                child: Text(l.scheme_copy),
              ),
              PopupMenuItem(
                value: () => delete(scheme),
                child: Text(l.common_delete),
              ),
            ],
          ),
        ],
      ),
      body: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(child: pictures(scheme, colors, inset, viewport)),
          SliverFillRemaining(
            hasScrollBody: false,
            child: details(
              scheme,
              colors,
              inset,
              compact || viewport.height <= 725,
            ),
          ),
        ],
      ),
      bottomNavigationBar: DecoratedBox(
        decoration: BoxDecoration(
          color: schemePanelColor(colors),
          border: Border(
            top: BorderSide(color: colors.onSurface.withValues(alpha: .14)),
          ),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(15, 9, 15, 10),
            child: Row(
              spacing: 10,
              children: [
                Expanded(
                  flex: 36,
                  child: FilledButton.tonalIcon(
                    onPressed: () => edit(scheme),
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: const Size(0, 45),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: Text(l.common_edit),
                  ),
                ),
                Expanded(
                  flex: 64,
                  child: schemePrimaryButton(
                    context,
                    l.scheme_create,
                    () => openSchemeCanvas(context, ref, scheme),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class SchemeSegments extends StatelessWidget {
  const SchemeSegments({
    super.key,
    required this.labels,
    required this.selected,
    required this.onChanged,
    this.surface,
    this.compact = false,
  });
  final List<String> labels;
  final int selected;
  final ValueChanged<int> onChanged;
  final Color? surface;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: surface ?? colors.surfaceContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Row(
          children: [
            for (final (index, label) in labels.indexed)
              Expanded(
                child: Semantics(
                  selected: index == selected,
                  button: true,
                  child: Material(
                    color: index == selected
                        ? colors.surfaceContainerHighest
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(9),
                    child: InkWell(
                      onTap: () => onChanged(index),
                      borderRadius: BorderRadius.circular(9),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 35),
                        child: Center(
                          child: Text(
                            label,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: compact ? 13 : 15,
                              fontWeight: index == selected
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              color: index == selected
                                  ? colors.onSurface
                                  : colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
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

class SchemeFavorite extends StatelessWidget {
  const SchemeFavorite(this.scheme, {super.key, required this.onPressed});
  final PromptScheme scheme;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: context.l10n.common_favorite,
    isSelected: scheme.favorite,
    onPressed: onPressed,
    selectedIcon: Icon(
      Icons.favorite,
      color: Theme.of(context).colorScheme.primary,
    ),
    icon: const Icon(Icons.favorite_border),
  );
}

class _SchemeWords extends StatelessWidget {
  const _SchemeWords(
    this.draft, {
    required this.compact,
    required this.chinese,
  });
  final StudioDraft draft;
  final bool compact;
  final bool chinese;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, raw) in draft.fields.indexed) ...[
          if (index > 0) const Divider(height: 1),
          if (index >= 2 && index.isEven)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text('${l.studio_character} ${index ~/ 2}'),
            ),
          Row(
            spacing: 8,
            children: [
              Text(
                index.isEven ? l.studio_positive : l.studio_negative,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 15,
                ),
              ),
              Text(
                '${draft.words.where((word) => word.field == index).length}',
                style: TextStyle(color: colors.onSurfaceVariant),
              ),
              const Spacer(),
              IconButton(
                key: ValueKey('scheme-copy-$index'),
                tooltip: l.common_copy,
                onPressed: raw.isEmpty
                    ? null
                    : () async {
                        await Clipboard.setData(ClipboardData(text: raw));
                        if (context.mounted) {
                          AppToast.success(context, l.common_copied);
                        }
                      },
                icon: const Icon(Icons.copy_outlined, size: 17),
                color: colors.onSurfaceVariant,
              ),
            ],
          ),
          if (raw.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(bottom: compact ? 10 : 15),
              child: Wrap(
                spacing: 7,
                runSpacing: 7,
                children: [
                  for (final word in draft.words.where(
                    (word) => word.field == index,
                  ))
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: colors.surfaceContainerHigh,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: compact ? 8 : 10,
                          vertical: compact ? 4 : 6,
                        ),
                        child: Text(
                          chinese
                              ? StudioTranslations.translated(
                                      context,
                                      word.label,
                                    ) ??
                                    studioGlossary[word.normalized] ??
                                    word.span.raw
                              : word.span.raw,
                          style: TextStyle(
                            fontSize: compact ? 13 : 14,
                            height: 1.35,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ],
    );
  }
}

class _ImmersiveSchemeImages extends StatefulWidget {
  const _ImmersiveSchemeImages(this.images, this.index);
  final List<SchemeImage> images;
  final int index;

  @override
  State<_ImmersiveSchemeImages> createState() => _ImmersiveSchemeImagesState();
}

class _ImmersiveSchemeImagesState extends State<_ImmersiveSchemeImages> {
  late int index = widget.index;
  late final controller = PageController(initialPage: index);

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    body: SafeArea(
      child: Stack(
        children: [
          PageView.builder(
            controller: controller,
            itemCount: widget.images.length,
            onPageChanged: (value) => index = value,
            itemBuilder: (_, i) => GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => Navigator.pop(context, index),
              child: InteractiveViewer(
                child: SchemeImageView(widget.images[i], fit: BoxFit.contain),
              ),
            ),
          ),
          Align(
            alignment: Alignment.topLeft,
            child: BackButton(
              color: Colors.white,
              onPressed: () => Navigator.pop(context, index),
            ),
          ),
        ],
      ),
    ),
  );
}
