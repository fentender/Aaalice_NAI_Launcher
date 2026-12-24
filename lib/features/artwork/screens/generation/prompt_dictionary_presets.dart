import 'package:flutter/material.dart';
import '../../../../design_system/collection_controls.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../infrastructure/storage/secure_storage_service.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../design_system/feedback/app_toast.dart';
import '../../../agent/agent_chat/providers/agent_chat_notifier.dart';
import '../../../creation/agent_chat/services/canvas_command.dart';
import '../../../agent/agent_chat/services/defined_agent_tool.dart';
import '../../../agent/agent_chat/services/toolbox_json.dart';
import '../../../agent/agent_chat/widgets/creation_status.dart';
import '../../../agent/agent_chat/widgets/workspace_assistant.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../../prompt/providers/fixed_tags_provider.dart';
import '../../artwork_repository.dart';
import '../../../prompt/domain/studio_draft.dart';
import '../../../prompt/domain/studio_presets.dart';
import '../../../prompt/domain/studio_selection.dart';
import '../../../../app/composition/creation_feedback.dart';
import 'prompt_dictionary_terms.dart';
import 'studio_icons.dart';
import 'studio_presets.dart';

PresetContext dictionaryPresetContext(
  WidgetRef ref, {
  StudioWork? work,
  Set<String> hidden = const {},
  String? model,
}) {
  final l = ref.context.l10n;
  return PresetContext(
    work?.draft ?? StudioDraft(const ['', '']),
    work?.image.bytes,
    (index) =>
        index < 2 ? l.studio_whole : '${l.studio_character} ${index ~/ 2}',
    (description, last) => _drawIcon(ref, description, last),
    hidden,
    pickTerms: (ctx, field) => _pickTerms(ctx, ref, field, work, hidden),
    model:
        model ??
        work?.metadata?.importableModel ??
        ref.read(generationParamsNotifierProvider).model,
  );
}

Future<StudioPreset?> editDictionaryPreset(
  WidgetRef ref, {
  StudioPreset? preset,
  List<String> seed = const [],
}) async {
  final ctx = ref.context;
  final resources = StudioResources(ref.read(secureStorageServiceProvider), 0);
  final target = ref.read(agentChatNotifierProvider.notifier).activeTarget;
  final images = ref.read(imageGenerationNotifierProvider).mergedPanelImages;
  final image = target?.startsWith('artwork:') == true
      ? images
            .where((image) => image.id == target!.substring('artwork:'.length))
            .firstOrNull
      : null;
  final repository = image == null ? null : ref.read(artworkRepositoryProvider);
  if (!await saveCreation(ctx, resources.load) || !ctx.mounted) return null;
  StudioWork? work;
  if (image != null) {
    await saveCreation(ctx, () async {
      work = await repository!.load(image);
    });
  }
  if (!ctx.mounted) return null;
  final data = dictionaryPresetContext(
    ref,
    work: work,
    hidden: resources.hidden,
  );
  return data.edit(
    ctx,
    preset ?? StudioPreset.create('', [seed.join(', '), '']),
  );
}

enum _TermSource { library, favorite, work }

Future<List<String>?> _pickTerms(
  BuildContext context,
  WidgetRef ref,
  int field,
  StudioWork? work,
  Set<String> hidden,
) async {
  final l = context.l10n;
  final source = await showStudioForm<_TermSource>(
    context: context,
    builder: (ctx, scroll) => ListView(
      controller: scroll,
      shrinkWrap: true,
      padding: const EdgeInsets.all(14),
      children: [
        Text(l.studio_selectTerms, style: Theme.of(ctx).textTheme.titleMedium),
        for (final (source, icon, label) in [
          (
            _TermSource.library,
            Icons.menu_book_outlined,
            l.studio_pickFromLibrary,
          ),
          (
            _TermSource.favorite,
            Icons.favorite_border,
            l.dictionary_fromFavorites,
          ),
          (_TermSource.work, Icons.image_outlined, l.dictionary_fromWork),
        ])
          ListTile(
            leading: Icon(icon),
            title: Text(label),
            trailing: const Icon(Icons.chevron_right),
            enabled: source != _TermSource.work || work != null,
            onTap: () => Navigator.pop(ctx, source),
          ),
      ],
    ),
  );
  if (!context.mounted || source == null) return null;
  if (source == _TermSource.work) {
    return dictionaryPresetContext(
      ref,
      work: work,
      hidden: hidden,
    ).chooseWorkTerms(context, null);
  }
  final terms = await Navigator.of(context, rootNavigator: true).push(
    MaterialPageRoute<List<String>>(
      builder: (_) => DictionaryTerms(favorites: source == _TermSource.favorite),
    ),
  );
  if (terms == null || terms.isEmpty) return null;
  final raw = terms.join(', ');
  return List.filled(field ~/ 2 * 2 + 2, '')..[field] = raw;
}

class DictionaryPresetActions extends ConsumerWidget {
  const DictionaryPresetActions({super.key, required this.terms});
  final List<String> terms;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = Theme.of(context).colorScheme;
    final l = context.l10n;
    return Row(
      spacing: 8,
      children: [
        Expanded(
          child: OutlinedButton(
            style: OutlinedButton.styleFrom(
              foregroundColor: colors.primary,
              side: BorderSide(color: colors.primary),
              minimumSize: const Size(0, 44),
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            onPressed: () => _append(ref, terms),
            child: Text(l.dictionary_addToPreset, textAlign: TextAlign.center),
          ),
        ),
        Expanded(
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 44),
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            onPressed: () => editDictionaryPreset(ref, seed: terms),
            icon: const Icon(Icons.add, size: 18),
            label: Text(l.config_newPreset, textAlign: TextAlign.center),
          ),
        ),
      ],
    );
  }
}

Future<void> showDictionaryPickedActions(WidgetRef ref, List<String> terms) =>
    showStudioForm<void>(
      context: ref.context,
      builder: (ctx, scroll) => ListView(
        controller: scroll,
        shrinkWrap: true,
        padding: const EdgeInsets.all(14),
        children: [
          Text(terms.join(', ')),
          DictionaryPresetActions(terms: terms),
        ],
      ),
    );

Future<void> _append(WidgetRef ref, List<String> terms) => showStudioForm<void>(
  context: ref.context,
  expandCompact: true,
  builder: (_, scroll) => _AddToPreset(terms, scroll),
);

class _AddToPreset extends ConsumerStatefulWidget {
  const _AddToPreset(this.words, this.scroll);
  final List<String> words;
  final ScrollController scroll;
  @override
  ConsumerState<_AddToPreset> createState() => _AddToPresetState();
}

class _AddToPresetState extends ConsumerState<_AddToPreset> {
  String query = '';
  String? selected;
  int side = 0;
  bool busy = false;

  Future<void> save(StudioPreset target) async {
    setState(() => busy = true);
    final fixed = target.fixed;
    final fields = fixed == null
        ? target.fields
        : [for (final raw in target.fields) raw.isEmpty ? '' : fixed.content];
    final raw = widget.words.join(', ');
    final result = await saveStudioPreset(
      ref,
      target.copy(
        fields: mergeStudioPresetFields(fields, [
          side == 0 ? raw : '',
          side == 1 ? raw : '',
        ]),
      ),
    );
    if (!mounted) return;
    if (result != null) {
      Navigator.pop(context);
    } else {
      setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final shelf = ref.watch(studioShelfProvider);
    final list = shelf
        .available(ref.watch(fixedTagsNotifierProvider).entries)
        .where(
          (p) =>
              (p.fixed == null || p.fields[side].isNotEmpty) &&
              PromptAudit.normalize(
                '${p.name} ${p.fields.join(' ')}',
              ).contains(query),
        )
        .toList();
    final recent = {for (final (i, id) in shelf.recent.indexed) id: i};
    list.sort(
      (a, b) => (recent[a.id] ?? recent.length).compareTo(
        recent[b.id] ?? recent.length,
      ),
    );
    final target = list.where((p) => p.id == selected).firstOrNull;
    return ListView(
      controller: widget.scroll,
      padding: const EdgeInsets.all(12),
      children: [
        PresetFormHeader(
          title: l.dictionary_addToPreset,
          action: l.common_add,
          onCancel: busy ? null : () => Navigator.pop(context),
          onAction: target == null || busy ? null : () => save(target),
        ),
        ListTile(
          leading: const Icon(Icons.label_outline),
          title: Text(widget.words.join(', ')),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.only(bottom: 4),
          child: Text(
            l.dictionary_addDirection,
            style: Theme.of(context).textTheme.titleSmall,
          ),
        ),
        DictionaryPromptSides(
          side: side,
          changed: (value) => setState(() => side = value),
        ),
        const SizedBox(height: 10),
        CollectionSearchField(
          hintText: l.dictionary_searchPresets,
          onChanged: (value) =>
              setState(() => query = PromptAudit.normalize(value)),
        ),
        for (final p in list)
          ListTile(
            leading: p.cover?.isNotEmpty == true
                ? presetCover(p, size: 44)
                : null,
            title: Text(p.name),
            selected: p.id == selected,
            trailing: Icon(
              p.id == selected
                  ? Icons.check_circle
                  : Icons.radio_button_unchecked,
            ),
            onTap: () => setState(() => selected = p.id),
          ),
        TextButton.icon(
          onPressed: busy
              ? null
              : () async {
                  final saved = await editDictionaryPreset(
                    ref,
                    seed: widget.words,
                  );
                  if (context.mounted && saved != null) {
                    Navigator.pop(context);
                  }
                },
          icon: const Icon(Icons.add),
          label: Text(l.config_newPreset),
        ),
      ],
    );
  }
}

Future<void> manageDictionaryPresetCategories(WidgetRef ref) =>
    showStudioForm<void>(
      context: ref.context,
      expandCompact: true,
      builder: (_, scroll) => Consumer(
        builder: (ctx, panelRef, _) {
          final l = ctx.l10n;
          final categories = panelRef.watch(studioShelfProvider).categories;
          Future<String?> draw(String description, String? last) =>
              _drawIcon(panelRef, description, last);
          return ListView(
            controller: scroll,
            padding: const EdgeInsets.all(14),
            children: [
              Row(
                children: [
                  IconButton(
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.arrow_back),
                  ),
                  Expanded(
                    child: Text(
                      l.dictionary_presetCategories,
                      style: Theme.of(ctx).textTheme.titleMedium,
                    ),
                  ),
                  IconButton(
                    tooltip: l.tagLibrary_newCategory,
                    onPressed: () => editCategory(ctx, draw),
                    icon: const Icon(Icons.add),
                  ),
                ],
              ),
              for (final (i, category) in categories.indexed)
                ListTile(
                  leading: categoryIcon(ctx, category.icon),
                  title: Text(category.name),
                  onTap: () => editCategory(ctx, draw, initial: category),
                  trailing: PresetCategoryMenu(
                    category: category,
                    draw: draw,
                    canMoveUp: i > 0,
                    canMoveDown: i + 1 < categories.length,
                  ),
                ),
            ],
          );
        },
      ),
    );

Future<String?> _drawIcon(
  WidgetRef ref,
  String description,
  String? last,
) async {
  final ctx = ref.context;
  String? path;
  final tool = DefinedAgentTool(
    name: 'draw_category_icon',
    label: 'Draw vector icon',
    description:
        'One new transparent 24x24 SVG path. Absolute M L Q C Z commands only. Coordinates 0..24, stroke only, no XML.',
    parameters: toolboxObject(
      properties: {
        'path': {'type': 'string'},
      },
    ),
    executeFn: (_, args) async {
      final value = args['path'];
      if (!ctx.mounted || value is! String || studioPath(value) == null) {
        return agentToolError('invalid_path', 'Invalid path or closed editor.');
      }
      path = value;
      return agentToolJsonResult({'ok': true});
    },
  );
  if (!await activateChat(ref, newImageTarget) || !ctx.mounted) return null;
  final command = canvasCommand(
    ref,
    'Use draw_category_icon once. Previous path: ${last ?? ''}\n$description',
    mounted: () => ctx.mounted,
    updated: () {},
    onlyTools: [tool],
  );
  if (command == null) return null;
  final error = await dispatchCreation(ref, command);
  if (!ctx.mounted) return null;
  if (error != null) AppToast.warning(ctx, error);
  return error == null ? path : null;
}
