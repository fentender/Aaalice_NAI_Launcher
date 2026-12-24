part of 'studio_editor.dart';

extension _StudioAgent on _StudioEditorState {
  List<AgentTool> creationTools(
    bool Function() current,
    Future<bool> Function() commit,
  ) {
    const string = {'type': 'string'};
    const integer = {'type': 'integer'};
    const strings = {'type': 'array', 'items': string};
    AgentToolResult rejected() => agentToolError(
      'invalid_change',
      'Unknown, protected or outdated target. Refresh the tag list.',
    );
    Map<String, dynamic> snapshot() => {
      'field': field,
      'fields': doc.fields.length,
      'library': doc.libraryId,
      'groups': [
        if (library != null)
          for (final i in library!.keys.keys)
            {
              'group': i,
              'name': groupName(i),
              'locked': doc.groupLocked(field, i),
            },
      ],
      'words': [
        for (final w in doc.words)
          {
            'id': w.id,
            'field': w.field,
            'group': doc.group(w),
            'raw': w.span.raw,
            'active': doc.active(w),
            'locked': isProtected(w),
            'sources': [
              for (final s in doc.sources(w))
                {'preset': s.id, 'original': s.original, 'changed': s.changed},
            ],
          },
      ],
    };
    Future<AgentToolResult> finish() async {
      if (!await commit() || !current()) return rejected();
      return agentToolJsonResult(snapshot());
    }

    Future<Set<String>> hiddenTerms() async {
      final data = resourcesFor(0);
      await data.load();
      return data.hidden;
    }

    return [
      DefinedAgentTool(
        name: 'get_creation_tags',
        label: 'Inspect prompts and presets',
        description:
            'Fields 0/1 are whole image positive/negative, 2/3 first role, etc. Use query for preset/category names and group for dictionary candidates. Set libraries to list available dictionaries.',
        parameters: toolboxObject(
          properties: {
            'query': string,
            'group': integer,
            'libraries': {'type': 'boolean'},
          },
        ),
        executeFn: (_, args) async {
          if (!current()) return rejected();
          final hidden = await hiddenTerms();
          if (!mounted || !current()) return rejected();
          final StudioLibrary dictionary;
          if (library case final loaded?) {
            dictionary = loaded;
          } else {
            final provider = studioLibraryProvider((
              library: doc.libraryId,
              model: modelId,
            ));
            final container = ProviderScope.containerOf(context, listen: false);
            final subscription = container.listen(provider, (_, _) {});
            try {
              dictionary = await container.read(provider.future);
            } on LibraryUnavailable {
              return agentToolError(
                'library_unavailable',
                'The prompt dictionary is unavailable.',
              );
            } finally {
              subscription.close();
            }
          }
          final query = PromptAudit.normalize(args['query'] as String? ?? '');
          final group = args['group'];
          final list = args['libraries'] == true;
          if (list) {
            await ref.read(randomPresetNotifierProvider.notifier).whenLoaded;
          }
          if (!current()) return rejected();
          if (!mounted) return rejected();
          final shelf = ref.read(studioShelfProvider);
          final items = allPresets;
          return agentToolJsonResult({
            ...snapshot(),
            if (library == null)
              'groups': [
                for (final i in dictionary.keys.keys)
                  {
                    'group': i,
                    'name': switch (dictionary.groups[i].category) {
                      final category? => context.l10n.randomCategoryName(
                        category,
                      ),
                      null => dictionary.groups[i].name,
                    },
                    'locked': doc.groupLocked(field, i),
                  },
              ],
            if (list)
              'libraries': [
                for (final p in [
                  StudioLibrary.template,
                  ...ref.read(randomPresetNotifierProvider).presets,
                ])
                  {
                    'id': p.id,
                    'name': p == StudioLibrary.template
                        ? context.l10n.studio_defaultLibrary
                        : context.l10n.presetDisplayName(p),
                  },
              ],
            'categories': [for (final c in shelf.categories) c.encode()],
            'presets': [
              for (final p in items)
                if (!p.fields
                        .expand(StudioSelection.keys)
                        .any(hidden.contains) &&
                    PromptAudit.normalize(
                      [
                        p.name,
                        ...p.fields,
                        for (final c in shelf.categories)
                          if (p.categories.contains(c.id)) c.name,
                      ].join(' '),
                    ).contains(query))
                  {
                    'id': p.id,
                    'name': p.name,
                    'prompts': p.prompts,
                    'categories': p.categories.toList(),
                    'mode': p.mode(modelKey).name,
                    'enabled': doc.links[p.id]?.enabled,
                  },
            ],
            if (group is int && group >= 0 && group < dictionary.other)
              'candidates': dictionary.groups[group].sections
                  .expand((s) => s.terms)
                  .where(
                    (s) =>
                        PromptAudit.normalize(s).contains(query) &&
                        !StudioSelection.keys(s).any(hidden.contains),
                  )
                  .take(80)
                  .toList(),
          });
        },
      ),
      DefinedAgentTool(
        name: 'edit_creation_tags',
        label: 'Edit artwork prompts',
        description:
            'Change this draft only. id is a word ID or preset ID. Use field for add, transfer, apply. Move between groups with group. step is ±0.1 weight or ±1 position. Random without group draws all. check takes optional lines pair|id|id|reason|left/right/both or edit|id|replacement and opens user review. Pin requires explicit mode none/model/global.',
        parameters: toolboxObject(
          properties: {
            'action': {
              'type': 'string',
              'enum': [
                'add',
                'replace',
                'delete',
                'shift',
                'weight',
                'enable',
                'disable',
                'lock',
                'unlock',
                'move',
                'transfer',
                'lock_group',
                'unlock_group',
                'library',
                'random',
                'undo_random',
                'apply',
                'remove',
                'switch',
                'pin',
                'restore',
                'check',
              ],
            },
            'id': string,
            'text': string,
            'field': integer,
            'step': {'type': 'number'},
            'group': integer,
            'mode': string,
            'enabled': {'type': 'boolean'},
            'lines': strings,
          },
          required: ['action'],
        ),
        executeFn: (_, args) async {
          if (!current()) return rejected();
          final hidden = await hiddenTerms();
          if (!current()) return rejected();
          final action = args['action'];
          final id = args['id'];
          final value = (args['text'] as String? ?? '').trim();
          if (value.isNotEmpty &&
              StudioSelection.keys(value).any(hidden.contains)) {
            return rejected();
          }
          final index = args['field'] as int? ?? field;
          if (index < 0 || index >= doc.fields.length) return rejected();
          final group = args['group'] as int?;
          if (group != null && library == null && !loadingLibrary) {
            await loadLibrary(doc.libraryId, current: current);
            if (!mounted ||
                library?.keys.containsKey(group) != true ||
                !await commit() ||
                !current()) {
              return rejected();
            }
          }
          if (group != null && library?.keys.containsKey(group) != true) {
            return rejected();
          }
          final preset = allPresets.where((p) => p.id == id).firstOrNull;
          final word = doc.words.where((w) => w.id == id).firstOrNull;
          StudioDraft? next;
          switch (action) {
            case 'library':
              if (id is! String) return rejected();
              await loadLibrary(id, selectLibrary: true, current: current);
              if (!mounted || doc.libraryId != id || libraryFailed) {
                return rejected();
              }
              return finish();
            case 'random':
              if (!await randomize(
                group: group,
                targetField: index,
                currentTarget: current,
              )) {
                return rejected();
              }
              return finish();
            case 'undo_random':
              if (afterRandom != doc) return rejected();
              next = beforeRandom;
            case 'check':
              final review = StudioReview();
              final key = modelKey ?? work.model;
              final request = review.request(work.image.id, key, doc, '');
              final token = RegExp(
                r'([a-f0-9-]+)\|pair',
              ).firstMatch(request)!.group(1);
              final lines = toolboxStrings(args['lines']).where(
                (s) =>
                    !s.contains('\n') &&
                    !hidden.contains(PromptAudit.normalize(s.split('|').last)),
              );
              final advice = review.read(
                work.image.id,
                key,
                doc,
                lines.map((s) => '$token|$s'),
              );
              if (!await presentReview(doc, work, supplied: advice)) {
                return rejected();
              }
              return finish();
            case 'lock_group':
            case 'unlock_group':
              if (group == null) return rejected();
              next = doc.groupLocked(index, group) == (action == 'lock_group')
                  ? doc
                  : doc.toggleGroup(index, group);
            case 'apply':
              if (preset == null ||
                  preset.fields
                      .expand(StudioSelection.keys)
                      .any(hidden.contains)) {
                return rejected();
              }
              next = doc.applyPreset(preset, target: index);
            case 'remove':
            case 'switch':
            case 'restore':
            case 'pin':
              if (preset == null || !doc.links.containsKey(id)) {
                return rejected();
              }
              if (action == 'pin') {
                final mode = PinMode.values
                    .where((m) => m.name == args['mode'])
                    .firstOrNull;
                if (mode == null || mode == PinMode.model && modelKey == null) {
                  return rejected();
                }
                await pinPreset(preset, mode);
                if (!mounted ||
                    !allPresets.any(
                      (p) => p.id == id && p.mode(modelKey) == mode,
                    )) {
                  return rejected();
                }
                return finish();
              }
              next = switch (action) {
                'remove' => doc.detach(preset.id, remove: true),
                'restore' => doc.restorePreset(preset),
                'switch' when args['enabled'] is bool => doc.participation(
                  preset.id,
                  args['enabled'] as bool,
                ),
                _ => null,
              };
            case 'add':
              if (value.isEmpty ||
                  PromptEditDocument.parse(value).any((s) => !s.complete)) {
                return rejected();
              }
              next = _editTags(
                doc,
                index,
                [],
                (editor) => editor.insert(value),
                group: group,
              );
            default:
              if (word == null ||
                  work.fixed(word) ||
                  doc.groupLocked(word.field, doc.group(word)) ||
                  !word.span.complete) {
                return rejected();
              }
              if (action == 'lock' || action == 'unlock') {
                next = doc.locked(word) == (action == 'lock')
                    ? doc
                    : doc.toggle(word);
              } else {
                if (isProtected(word)) return rejected();
                next = agentEditWord(
                  word,
                  action,
                  value,
                  group,
                  args['step'] as num?,
                  index,
                );
              }
          }
          if (next == null || !current() || !update(next)) return rejected();
          if (action == 'apply') {
            await ref
                .read(studioShelfProvider.notifier)
                .change((s) => s.used(preset!.id));
          }
          return finish();
        },
      ),
      DefinedAgentTool(
        name: 'save_creation_preset',
        label: 'Save tag selection',
        description:
            'Create a reusable preset from word IDs. Provide id only for an explicit update. For a linked modified preset omit words to accept the current modifications. categories are preset category IDs.',
        parameters: toolboxObject(
          properties: {
            'name': string,
            'id': string,
            'words': strings,
            'categories': strings,
          },
        ),
        executeFn: (_, args) async {
          if (!current()) return rejected();
          final id = args['id'];
          final p = allPresets.where((p) => p.id == id).firstOrNull;
          if (id != null && (p == null || p.fixed != null)) return rejected();
          final name = (args['name'] as String? ?? p?.name ?? '').trim();
          final ids = toolboxStrings(args['words']).toSet();
          final words = doc.words.where((w) => ids.contains(w.id));
          if (name.isEmpty || words.length != ids.length) return rejected();
          final linked = ids.isEmpty && p != null && doc.links.containsKey(id);
          final values = linked ? doc.linkedTerms(p.id) : doc.selection(words);
          final categories = args['categories'] == null
              ? p?.categories ?? <String>{}
              : toolboxStrings(args['categories']).toSet();
          final hidden = await hiddenTerms();
          if (!current() ||
              values.every((s) => s.isEmpty) ||
              values.expand(StudioSelection.keys).any(hidden.contains)) {
            return rejected();
          }
          final shelf = ref.read(studioShelfProvider);
          if (!shelf.categories
              .map((c) => c.id)
              .toSet()
              .containsAll(categories)) {
            return rejected();
          }
          final item = (p ?? StudioPreset.create(name, values)).copy(
            name: name,
            fields: values,
            categories: categories,
          );
          await ref
              .read(studioShelfProvider.notifier)
              .change((s) => s.put(item));
          if (!current()) return rejected();
          if (linked) {
            update(doc.acceptPresetUpdate(item.id));
            return finish();
          }
          return agentToolJsonResult({'id': item.id});
        },
      ),
      DefinedAgentTool(
        name: 'save_creation_category',
        label: 'Save preset category',
        description:
            'Explicitly save a preset category. Supply a new transparent 24x24 SVG stroke path with absolute M L Q C Z only, or omit path when renaming an existing id.',
        parameters: toolboxObject(
          properties: {'id': string, 'name': string, 'path': string},
          required: ['name'],
        ),
        executeFn: (_, args) async {
          if (!current()) return rejected();
          final name = (args['name'] as String? ?? '').trim();
          final id = args['id'];
          final existing = ref
              .read(studioShelfProvider)
              .categories
              .where((c) => c.id == id)
              .firstOrNull;
          final path = args['path'] as String?;
          if (name.isEmpty ||
              id != null && existing == null ||
              path == null && existing == null ||
              path != null && studioPath(path) == null) {
            return rejected();
          }
          final item = existing == null
              ? PresetCategory.create(name, path!)
              : PresetCategory(existing.id, name, path ?? existing.icon);
          await ref
              .read(studioShelfProvider.notifier)
              .change(
                (s) => s
                    .putCategory(item)
                    .copy(
                      icons: path == null
                          ? s.icons
                          : {path, ...s.icons}.toList(),
                    ),
              );
          return agentToolJsonResult({'id': item.id});
        },
      ),
      DefinedAgentTool(
        name: 'create_creation_library',
        label: 'Create a prompt dictionary',
        description:
            'Save a user-requested new random dictionary with named categories and tags. Does not switch the active dictionary.',
        parameters: toolboxObject(
          properties: {
            'name': string,
            'groups': {
              'type': 'array',
              'items': toolboxObject(
                properties: {'name': string, 'tags': strings},
                required: ['name', 'tags'],
              ),
            },
          },
          required: ['name', 'groups'],
        ),
        executeFn: (_, args) async {
          if (!current()) return rejected();
          final hidden = await hiddenTerms();
          final name = (args['name'] as String? ?? '').trim();
          final groups = args['groups'];
          if (!current() || name.isEmpty || groups is! List || groups.isEmpty) {
            return rejected();
          }
          final categories = <RandomCategory>[];
          for (final group in groups) {
            if (group is! Map ||
                group['name'] is! String ||
                group['tags'] is! List) {
              return rejected();
            }
            final title = (group['name'] as String).trim();
            final tags = toolboxStrings(
              group['tags'],
            ).map((s) => s.trim()).toSet();
            if (title.isEmpty ||
                tags.isEmpty ||
                tags.contains('') ||
                tags.expand(StudioSelection.keys).any(hidden.contains)) {
              return rejected();
            }
            categories.add(
              RandomCategory.create(
                name: title,
                key: 'custom_${categories.length}',
                groups: [
                  RandomTagGroup.custom(
                    name: title,
                    tags: [for (final tag in tags) WeightedTag.simple(tag, 1)],
                  ),
                ],
              ),
            );
          }
          final item = RandomPreset.create(name: name, categories: categories);
          await ref
              .read(randomPresetNotifierProvider.notifier)
              .saveFromArtwork(item);
          return agentToolJsonResult({'id': item.id});
        },
      ),
    ];
  }

  StudioDraft? agentEditWord(
    StudioWord word,
    Object? action,
    String value,
    int? group,
    num? step,
    int target,
  ) {
    StudioDraft? apply(void Function(TagEditorSession) change) =>
        _editTags(doc, word.field, [word], change, group: doc.group(word));
    switch (action) {
      case 'replace':
        if (value.isEmpty ||
            PromptEditDocument.parse(value).singleOrNull?.label != value) {
          return null;
        }
        return apply((e) => e.replaceLabel(e.selected.single, value));
      case 'delete':
        return apply((e) => e.deleteSelected());
      case 'shift':
        return step == 1 || step == -1 ? doc.shift(word, step!.toInt()) : null;
      case 'move':
        if (group == null || doc.groupLocked(word.field, group)) return null;
        return doc.classify({word.key: group});
      case 'transfer':
        return doc.moveToField(word, target);
      case 'weight':
        if (step == null || step.abs() != .1) return null;
        return apply(
          (e) => TagEditorCommands(e).adjustWeight(step: step.toDouble()),
        );
      case 'enable':
      case 'disable':
        return word.span.disabled == (action == 'disable')
            ? doc
            : apply((e) => e.toggleEnabled(e.selected.toList()));
      default:
        return null;
    }
  }
}
