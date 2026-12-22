part of 'studio_editor.dart';

/// 两种画布对同一个字段按词库分组替换，未命中词和受保护的词原样保留。
StudioDraft? _mergeDraw(
  StudioDraft doc,
  int field,
  StudioLibrary source,
  List<String> tags, {
  required bool Function(StudioWord word) fixed,
  Set<String> reserved = const {},
}) {
  if (tags.isEmpty) return doc;
  final groups = tags
      .map((t) => source.locate(StudioSelection.keys(t).first))
      .toSet();
  final current = doc.words.where((w) => w.field == field);
  final remove = current
      .where(
        (w) =>
            groups.contains(doc.group(w)) &&
            !doc.locked(w) &&
            !fixed(w) &&
            w.span.complete &&
            w.wrapper.isEmpty &&
            !w.span.disabled &&
            w.span.raw == w.label &&
            source.locate(w.normalized) != source.other,
      )
      .toSet();
  final keep = {
    ...reserved,
    for (final w in current)
      if (!remove.contains(w)) w.normalized,
  };
  final add = tags
      .where((raw) => !StudioSelection.keys(raw).any(keep.contains))
      .toList();
  if (add.isEmpty) return doc;
  return _editTags(doc, field, remove, (editor) {
    if (remove.isNotEmpty) editor.deleteSelected();
    editor.insert(add.join(', '));
  }, matchGroup: doc.group);
}

extension _StudioPanel on _StudioEditorState {
  void resetPanel() {
    libraryRequest++;
    loadingLibrary = libraryFailed = multi = false;
    selectedWords.clear();
    beforeRandom = afterRandom = null;
    editingWord = null;
  }

  void expandEditor(bool open) {
    if (!flush()) return;
    if (!open) {
      FocusScope.of(context).unfocus();
      select(0, field);
    }
    refresh(() => expanded = open);
    if (open && library == null && !loadingLibrary) {
      unawaited(loadLibrary(doc.libraryId));
    }
  }

  Future<void> loadLibrary(
    String? id, {
    bool selectLibrary = false,
    bool Function()? current,
  }) async {
    final request = ++libraryRequest;
    final target = (library: id, model: modelId);
    final provider = studioLibraryProvider(target);
    final container = ProviderScope.containerOf(context, listen: false);
    final subscription = container.listen(provider, (_, _) {});
    refresh(() {
      loadingLibrary = true;
      libraryFailed = false;
    });
    try {
      final result = await container.read(provider.future);
      if (!mounted || request != libraryRequest || modelId != target.model) {
        return;
      }
      if (current != null && !current()) return;
      if (selectLibrary) {
        if (flush()) update(doc.useLibrary(result));
      } else {
        refresh(() {
          original = original.useLibrary(result);
          doc = doc.useLibrary(result);
        });
      }
    } on LibraryUnavailable {
      // 已移除的词库或切换至不支持官方词库的模型时允许重新选择。
      if (mounted && request == libraryRequest) {
        refresh(() => libraryFailed = true);
      }
    } finally {
      final error = subscription.read().hasError;
      subscription.close();
      if (mounted && request == libraryRequest) {
        refresh(() {
          loadingLibrary = false;
          libraryFailed = error;
        });
      }
    }
  }

  Future<void> chooseLibrary() async {
    if (!flush()) return;
    final l = context.l10n;
    final value = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (ctx) => Consumer(
        builder: (ctx, ref, _) {
          final state = ref.watch(randomPresetNotifierProvider);
          return ListView(
            shrinkWrap: true,
            children: [
              for (final p in [StudioLibrary.template, ...state.presets])
                ListTile(
                  selected:
                      p.id == (doc.libraryId ?? StudioLibrary.template.id),
                  enabled: !p.isDefault || supportsOfficialDictionary(modelId),
                  title: Text(dictionaryName(ctx, p)),
                  onTap: () => Navigator.pop(ctx, p.id),
                ),
              if (state.isLoading) const LinearProgressIndicator(),
              if (state.error != null) Text(l.studioPicker_failed),
            ],
          );
        },
      ),
    );
    if (!mounted || value == null) return;
    await loadLibrary(value, selectLibrary: true);
  }

  Future<bool> randomize([int? group, bool Function()? currentTarget]) async {
    if (!flush() || library == null || loadingLibrary || libraryFailed) {
      return false;
    }
    final snapshot = doc;
    final index = field;
    final terms = resourcesFor(group ?? library!.other);
    final source = library!;
    await terms.load();
    if (!mounted || doc != snapshot || field != index) return false;
    final tags = await source.draw(
      snapshot,
      index,
      group: group,
      hidden: terms.hidden,
    );
    if (!mounted ||
        doc != snapshot ||
        field != index ||
        !flush() ||
        doc != snapshot) {
      return false;
    }
    if (currentTarget != null && !currentTarget()) return false;
    final next = _mergeDraw(
      snapshot,
      index,
      source,
      tags,
      fixed: fixed,
      reserved: isCanvas ? canvasTerms(index) : const {},
    );
    if (identical(next, snapshot)) return true;
    if (!update(next)) return false;
    refresh(() {
      beforeRandom = snapshot;
      afterRandom = doc;
    });
    return true;
  }

  Future<PresetContext?> presetContext() async {
    if (!flush()) return null;
    final source = doc;
    final resources = resourcesFor(0);
    await resources.load();
    if (!mounted || doc != source) return null;
    return PresetContext(
      doc,
      _work?.image.bytes,
      scope,
      drawIcon,
      resources.hidden,
      model: modelId,
    );
  }

  Future<void> openPresets() async {
    if (!expanded) expandEditor(true);
    final data = await presetContext();
    if (!mounted || data == null) return;
    final preset = await data.browse(panelContext);
    if (!mounted || preset == null) return;
    if (update(doc.applyPreset(preset, target: field))) {
      await saveCreation(
        context,
        () => ref
            .read(studioShelfProvider.notifier)
            .change((s) => s.used(preset.id)),
      );
    }
  }

  Future<void> saveWords(Iterable<StudioWord> selected) async {
    final item = StudioPreset.create('', doc.selection(selected));
    final data = await presetContext();
    if (!mounted || data == null) return;
    final saved = await data.edit(panelContext, item);
    if (mounted && saved != null) {
      refresh(() {
        multi = false;
        selectedWords.clear();
      });
    }
  }

  Future<void> presetAction(StudioPreset p, String action) async {
    final data = await presetContext();
    if (!mounted || data == null) return;
    switch (action) {
      case 'edit':
        await data.edit(panelContext, p);
      case 'delete':
        await data.delete(ref, p);
      case 'remove':
        update(doc.detach(p.id, remove: true));
      case 'restore':
        update(doc.restorePreset(p));
      case 'update':
        final values = doc.linkedTerms(p.id);
        final updated = p.copy(fields: values);
        if (values.every((s) => s.isEmpty)) return;
        final saved = await saveCreation(
          context,
          () => ref
              .read(studioShelfProvider.notifier)
              .change((s) => s.put(updated)),
        );
        if (!mounted || !saved) return;
        update(doc.acceptPresetUpdate(p.id));
      case 'copy':
        await data.edit(
          panelContext,
          StudioPreset.create(
            p.name,
            doc.linkedTerms(p.id),
          ).copy(cover: p.cover, categories: p.categories),
        );
    }
  }

  Future<void> presetMenu(StudioPreset p, bool modified) async {
    final l = context.l10n;
    final entries = modified
        ? {
            'restore': l.studio_restorePreset,
            'update': l.studio_updatePreset,
            'copy': l.studio_saveAs,
          }
        : {'remove': l.studio_removeHere, 'delete': l.config_deletePreset};
    final value = await showModalBottomSheet<String>(
      context: panelContext,
      useRootNavigator: true,
      useSafeArea: true,
      builder: (ctx) => ListView(
        shrinkWrap: true,
        children: [
          for (final e in entries.entries)
            ListTile(
              title: Text(e.value),
              onTap: () => Navigator.pop(ctx, e.key),
            ),
        ],
      ),
    );
    if (mounted && value != null) await presetAction(p, value);
  }

  Future<void> pinPreset(StudioPreset p, PinMode mode) async {
    if (!flush()) return;
    final source = doc;
    final target = modelKey;
    final next = p.pin(mode, target);
    final saved = await saveCreation(
      context,
      () => ref.read(studioShelfProvider.notifier).change((s) => s.put(next)),
    );
    if (!saved || !mounted || doc != source || target != modelKey) return;
    update(doc.setAutomatic(p.id, mode != PinMode.none));
  }

  List<StudioPreset> attachedPresets(WidgetRef ref) {
    final items = {
      for (final item
          in ref
              .watch(studioShelfProvider)
              .available(ref.watch(fixedTagsNotifierProvider).entries))
        item.id: item,
    };
    return [
      for (final id in doc.links.keys)
        if (items[id] case final p?) p,
    ];
  }

  Future<void> managePresets() async {
    if (!flush()) return;
    await showStudioForm<void>(
      context: panelContext,
      builder: (_, scroll) => StatefulBuilder(
        builder: (ctx, refreshSheet) => Consumer(
          builder: (ctx, ref, _) {
            final attached = attachedPresets(ref);
            final l = ctx.l10n;
            return ListView.builder(
              key: const ValueKey('studio-attached-presets'),
              controller: scroll,
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 12),
              itemCount: attached.length + 1,
              itemBuilder: (_, i) {
                if (i != 0) {
                  return presetRow(attached[i - 1], () {
                    if (ctx.mounted) refreshSheet(() {});
                  });
                }
                return Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${l.studio_attachedPresets} ${attached.length}',
                          style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        key: const ValueKey('studio-manage-add-preset'),
                        onPressed: () async {
                          await openPresets();
                          if (ctx.mounted) refreshSheet(() {});
                        },
                        icon: const Icon(Icons.add, size: 18),
                        label: Text(l.common_add),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }

  // 两个入口使用同一个预设对象和编辑流程，不重新套用草稿中的预设。
  Future<void> editAttachedPreset(StudioPreset preset) =>
      presetAction(preset, 'edit');

  static const _presetButtonSize = 44.0;
  static const _presetSwitchWidth = 52.0;

  Widget _pinMenu(StudioPreset preset, VoidCallback refreshed) {
    final model = modelKey;
    final mode = preset.mode(model);
    const icons = [
      Icons.push_pin_outlined,
      Icons.layers_outlined,
      Icons.public,
    ];
    final titles = context.l10n.studio_sticky.split(',');
    return ParameterMenu(
      width: 252 * MediaQuery.textScalerOf(context).scale(14) / 14,
      button: (toggle) => Semantics(
        selected: mode != PinMode.none,
        child: _rowButton(titles[mode.index], icons[mode.index], toggle),
      ),
      content: (close) => Builder(
        builder: (ctx) {
          final colors = Theme.of(ctx).colorScheme;
          return Padding(
            padding: const EdgeInsets.all(5),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final choice in PinMode.values)
                  ListTile(
                    enabled: choice != PinMode.model || model != null,
                    selected: choice == mode,
                    selectedColor: colors.onSurface,
                    selectedTileColor: colors.surfaceContainerHighest,
                    minTileHeight: 46,
                    minLeadingWidth: 22,
                    horizontalTitleGap: 8,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(11),
                    ),
                    leading: Icon(icons[choice.index], size: 20),
                    title: Text(titles[choice.index]),
                    // 勾选列始终占位，切换时各项文字宽度和换行位置保持一致。
                    trailing: SizedBox.square(
                      dimension: 19,
                      child: choice == mode
                          ? Icon(Icons.check, size: 19, color: colors.primary)
                          : null,
                    ),
                    onTap: () async {
                      close();
                      if (choice == mode) return;
                      await pinPreset(preset, choice);
                      refreshed();
                    },
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget presetRow(StudioPreset p, VoidCallback refreshed) {
    final l = context.l10n;
    final link = doc.links[p.id]!;
    const coverSize = 29.0;
    const gap = 8.0;
    const actionsWidth = _presetButtonSize * 2 + _presetSwitchWidth;
    return InkWell(
      key: ValueKey(p.id),
      onLongPress: () async {
        await presetMenu(p, false);
        refreshed();
      },
      onTap: () => editAttachedPreset(p),
      child: LayoutBuilder(
        builder: (ctx, box) {
          final colors = Theme.of(ctx).colorScheme;
          final nameStyle = TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w500,
            color: link.enabled ? colors.onSurface : colors.onSurfaceVariant,
          );
          final actions = [
            _rowButton(
              l.common_edit,
              Icons.edit_outlined,
              () => editAttachedPreset(p),
            ),
            _pinMenu(p, refreshed),
            Semantics(
              label: p.name,
              child: SizedBox(
                width: _presetSwitchWidth,
                height: _presetButtonSize,
                child: Switch(
                  value: link.enabled,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  activeThumbColor: colors.primary,
                  activeTrackColor: colors.primary.withValues(alpha: .25),
                  onChanged: (enabled) {
                    update(doc.participation(p.id, enabled));
                    refreshed();
                  },
                ),
              ),
            ),
          ];
          final titleWidth =
              coverSize +
              gap +
              singleLineTextWidth(ctx, p.name, nameStyle) +
              (link.modified ? _presetButtonSize : 0);
          final title = Row(
            children: [
              presetCover(p, size: coverSize),
              const SizedBox(width: gap),
              Flexible(
                child: Tooltip(
                  message: p.name,
                  triggerMode: TooltipTriggerMode.manual,
                  child: Text(
                    p.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: nameStyle,
                  ),
                ),
              ),
              if (link.modified)
                SizedBox.square(
                  dimension: _presetButtonSize,
                  child: IconButton(
                    tooltip: l.studio_modified,
                    padding: EdgeInsets.zero,
                    onPressed: () async {
                      await presetMenu(p, true);
                      refreshed();
                    },
                    icon: Icon(Icons.circle, size: 8, color: colors.primary),
                  ),
                ),
            ],
          );
          if (titleWidth + actionsWidth <= box.maxWidth) {
            return Row(
              children: [
                Expanded(child: title),
                ...actions,
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: _presetButtonSize),
                child: title,
              ),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: actions,
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _rowButton(String hint, IconData icon, VoidCallback action) =>
      SizedBox.square(
        dimension: _presetButtonSize,
        child: IconButton(
          tooltip: hint,
          onPressed: action,
          padding: EdgeInsets.zero,
          icon: Icon(icon, size: 18),
        ),
      );

  Future<String?> drawIcon(String goal, String? previous) async {
    if (!flush() || !await persist() || !mounted) return null;
    String? result;
    final current = doc;
    final turn = commandId + 1;
    final tool = DefinedAgentTool(
      name: 'draw_category_icon',
      label: 'Draw vector icon',
      description:
          'One new transparent 24x24 SVG path. Explicit absolute M L Q C Z commands only, each coordinate 0..24, stroke only. No XML.',
      parameters: toolboxObject(
        properties: {
          'path': {'type': 'string'},
        },
      ),
      executeFn: (_, args) async {
        final path = args['path'];
        if (!mounted ||
            doc != current ||
            commandId != turn ||
            path is! String ||
            studioPath(path) == null) {
          return agentToolError(
            'invalid_path',
            'Invalid path or outdated target.',
          );
        }
        result = path;
        return agentToolJsonResult({'ok': true});
      },
    );
    await sendInstruction(
      'Use draw_category_icon once. Previous path: ${previous ?? ""}\n$goal',
      only: [tool],
    );
    return mounted && doc == current && commandId == turn ? result : null;
  }

  Widget overview(bool keyboard, ColorScheme colors) {
    final l = context.l10n;
    final attached = expanded && !isPreset
        ? attachedPresets(ref)
        : const <StudioPreset>[];
    final showHeader = !keyboard || !focus.hasFocus;
    final horizontal = expanded
        ? (isCanvas ? 11.0 : 15.0)
        : (keyboard ? 8.0 : 6.0);
    final header = <Widget>[
      if (!expanded && !keyboard && !widget.promptOnly)
        GestureDetector(
          key: const ValueKey('studio-handle'),
          behavior: HitTestBehavior.opaque,
          onVerticalDragEnd: (d) => expandEditor((d.primaryVelocity ?? 0) < 0),
          onTap: () => expandEditor(!expanded),
          child: Semantics(
            button: true,
            label: expanded ? l.common_collapse : l.common_expand,
            child: Center(
              child: Container(
                width: 38,
                height: 4,
                margin: const EdgeInsets.symmetric(vertical: 10),
                decoration: BoxDecoration(
                  color: colors.onSurface.withValues(alpha: .38),
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ),
          ),
        ),
      if (!expanded && !keyboard) parameterControls(),
      if (candidates?.current() == true) candidates!,
      if (expanded) ...[
        if (showHeader) ...[
          if (attached.isNotEmpty) ...[
            const SizedBox(height: 8),
            presetStrip(colors, attached),
          ],
          const SizedBox(height: 14),
          StudioPromptModes(
            key: const ValueKey('studio-prompt-modes'),
            labels: [l.common_category, l.studio_raw],
            active: tab == 2 ? 1 : 0,
            onChanged: (index) => select(index == 1 ? 2 : 0, field),
          ),
          const SizedBox(height: 12),
          functions(),
          if (PlatformCapabilities.current.isMobile &&
              (!widget.promptOnly || widget.canvas != null))
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                onPressed: savePromptScheme,
                icon: const Icon(Icons.bookmark_border, size: 18),
                label: Text(l.scheme_save),
              ),
            ),
          const SizedBox(height: 8),
          if (loadingLibrary) const LinearProgressIndicator(),
          if (libraryFailed)
            TextButton(
              onPressed: () => loadLibrary(doc.libraryId),
              child: Text(l.studioPicker_failed),
            ),
        ],
        directions(colors, showLanguage: !keyboard || !focus.hasFocus),
        if (tab == 2) ...[
          rawEditor(),
          if (!isPreset) rawUsage(),
        ],
      ],
    ];
    final body = ListView(
      controller: scroll,
      shrinkWrap: !expanded,
      padding: EdgeInsets.symmetric(horizontal: horizontal),
      children: [
        ...header,
        if (expanded && tab == 0 && library != null) ...categories(colors),
      ],
    );
    if (isPreset || !expanded) return body;
    return Column(
      children: [
        if (showHeader)
          Padding(
            padding: EdgeInsets.symmetric(horizontal: horizontal),
            child: promptTitle(colors, attached),
          ),
        // 键盘收放时保留滚动列表和原文输入的编辑状态。
        Expanded(key: const ValueKey('studio-overview-scroll'), child: body),
      ],
    );
  }

  Widget addButton() => TextButton.icon(
    onPressed: library == null
        ? null
        : () async {
            final group = await chooseGroup(field);
            if (group != null && mounted) {
              await pickTags(field, category: group);
            }
          },
    icon: const Icon(Icons.add),
    label: Text(context.l10n.tag_addTag),
  );

  Future<int?> chooseGroup(int index) => showModalBottomSheet<int>(
    context: panelContext,
    useSafeArea: true,
    builder: (ctx) => ListView(
      shrinkWrap: true,
      children: [
        for (final id in library!.keys.keys)
          ListTile(
            enabled: !doc.groupLocked(index, id),
            title: Text(groupName(id)),
            onTap: () => Navigator.pop(ctx, id),
          ),
      ],
    ),
  );

  Widget promptTitle(ColorScheme colors, List<StudioPreset> attached) {
    final l = context.l10n;
    final modified = attached.any((p) => doc.links[p.id]!.modified);
    final canvas = widget.canvas;
    final title = Text(
      l.promptToken_prompt,
      style: TextStyle(
        fontSize: 22,
        fontWeight: FontWeight.w700,
        color: colors.onSurface,
      ),
    );
    return LayoutBuilder(
      builder: (_, box) => _promptBar(
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          spacing: 12,
          children: [
            if (!widget.promptOnly || isCanvas)
              Row(
                children: [
                  if (canvas != null)
                    BackButton(
                      key: const ValueKey('generation-prompt-editor-close'),
                      onPressed: () {
                        if (editingWord != null) {
                          cancelWordEdit();
                        } else if (flush()) {
                          canvas.close();
                        }
                      },
                    ),
                  if (canvas != null)
                    canvas.wrapTitle(title)
                  else
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onVerticalDragEnd: (event) {
                        if ((event.primaryVelocity ?? 0) > 0) {
                          expandEditor(false);
                        }
                      },
                      child: title,
                    ),
                ],
              )
            else
              const SizedBox.shrink(),
            if (attached.isEmpty)
              TextButton.icon(
                key: const ValueKey('studio-add-preset'),
                onPressed: openPresets,
                icon: Icon(Icons.add, size: 21, color: colors.primary),
                label: Text(l.studio_preset),
              )
            else
              Row(
                children: [
                  TextButton(
                    key: const ValueKey('studio-manage-presets'),
                    onPressed: managePresets,
                    style: TextButton.styleFrom(
                      foregroundColor: colors.onSurfaceVariant,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 7,
                      children: [
                        const Icon(Icons.layers_outlined, size: 20),
                        Text('${l.studio_preset} ${attached.length}'),
                        if (modified) _presetDot(colors),
                      ],
                    ),
                  ),
                  _splitLine(colors),
                  IconButton(
                    key: const ValueKey('studio-add-preset'),
                    tooltip: l.common_add,
                    onPressed: openPresets,
                    color: colors.primary,
                    icon: const Icon(Icons.add, size: 23),
                  ),
                ],
              ),
          ],
        ),
        box.maxWidth,
      ),
    );
  }

  Widget _presetDot(ColorScheme colors) => Icon(
    Icons.circle,
    size: 7,
    color: colors.primary,
    semanticLabel: context.l10n.studio_modified,
  );

  Widget _splitLine(ColorScheme colors) => Container(
    width: 1,
    height: 20,
    color: colors.onSurface.withValues(alpha: .2),
  );

  Widget presetStrip(ColorScheme colors, List<StudioPreset> attached) {
    final outlined =
        isCanvas ||
        (!widget.promptOnly && PlatformCapabilities.current.isMobile);
    return SingleChildScrollView(
      key: const ValueKey('studio-preset-strip'),
      scrollDirection: Axis.horizontal,
      child: Row(
        spacing: outlined ? 8 : 16,
        children: [
          for (final p in attached)
            _presetStripItem(colors, p, outlined: outlined),
        ],
      ),
    );
  }

  Widget _presetStripItem(
    ColorScheme colors,
    StudioPreset preset, {
    required bool outlined,
  }) {
    final link = doc.links[preset.id]!;
    final cover = preset.cover;
    final hasCover = cover != null && cover.isNotEmpty;
    final corners = BorderRadius.circular(outlined ? 11 : 8);
    final edge = link.modified
        ? colors.primary.withValues(alpha: link.enabled ? .75 : .34)
        : colors.onSurfaceVariant.withValues(alpha: link.enabled ? .45 : .23);
    final fill = link.modified
        ? colors.primary.withValues(alpha: link.enabled ? .045 : .025)
        : Colors.transparent;
    final thumbnailSize = outlined ? 34.0 : 44.0;
    final dot = !link.modified
        ? null
        : outlined
        ? Icon(
            Icons.circle,
            size: 7,
            color: colors.primary.withValues(alpha: link.enabled ? 1 : .75),
            semanticLabel: context.l10n.studio_modified,
          )
        : _presetDot(colors);
    // 修改点单独占右上角，无封面的名称仍居中，长名称按可用宽度截断。
    final end = link.modified
        ? 17.0
        : hasCover
        ? 10.0
        : 12.0;
    final content = Padding(
      padding: outlined
          ? EdgeInsetsDirectional.fromSTEB(hasCover ? 5 : end, 5, end, 5)
          : const EdgeInsets.all(2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: 8,
        children: [
          if (hasCover)
            Opacity(
              opacity: link.enabled ? 1 : .5,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(outlined ? 7 : 8),
                child: Image.memory(
                  cover,
                  width: thumbnailSize,
                  height: thumbnailSize,
                  fit: BoxFit.cover,
                ),
              ),
            ),
          Flexible(
            child: Text(
              preset.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: outlined ? 15 : 14,
                fontWeight: FontWeight.w500,
                color: link.enabled
                    ? colors.onSurface
                    : colors.onSurfaceVariant.withValues(
                        alpha: outlined ? .67 : 1,
                      ),
              ),
            ),
          ),
          if (!outlined && dot != null) dot,
        ],
      ),
    );
    return Material(
      type: outlined ? MaterialType.button : MaterialType.transparency,
      color: outlined ? fill : null,
      shape: outlined
          ? RoundedRectangleBorder(
              borderRadius: corners,
              side: BorderSide(color: edge),
            )
          : null,
      child: Tooltip(
        message: preset.name,
        child: InkWell(
          key: ValueKey('studio-preset-chip-${preset.id}'),
          borderRadius: corners,
          onTap: () => editAttachedPreset(preset),
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minWidth: 44,
              minHeight: 44,
              maxWidth: 220,
            ),
            child: outlined && dot != null
                ? Stack(
                    alignment: AlignmentDirectional.center,
                    children: [
                      content,
                      PositionedDirectional(top: 7, end: 7, child: dot),
                    ],
                  )
                : content,
          ),
        ),
      ),
    );
  }

  Widget _languageSwitch(ColorScheme colors) {
    final label = context.l10n.studio_chinese;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
        ),
        Semantics(
          label: label,
          child: Switch(
            key: const ValueKey('studio-chinese'),
            value: ref.watch(studioChineseProvider),
            activeThumbColor: colors.primary,
            activeTrackColor: colors.primary.withValues(alpha: .25),
            onChanged: ref.read(studioChineseProvider.notifier).setEnabled,
          ),
        ),
      ],
    );
  }

  Widget functions() {
    final l = context.l10n;
    final name = dictionaryName(
      context,
      library?.preset ?? StudioLibrary.template,
    );
    final canUndo =
        afterRandom == doc &&
        (session == null || session!.controller.text == doc.fields[field]);
    return LayoutBuilder(
      builder: (ctx, box) {
        final colors = Theme.of(ctx).colorScheme;
        const gap = 6.0;
        final padding = EdgeInsets.symmetric(
          horizontal: box.maxWidth < 340 ? 3 : 9,
        );
        const label = TextStyle(fontSize: 13);
        const checkLabel = TextStyle(fontSize: 13, fontWeight: FontWeight.w600);
        final libraryWidth =
            singleLineTextWidth(ctx, name, label) + 16 + padding.horizontal + 2;
        final shuffleWidth =
            singleLineTextWidth(ctx, l.studio_shuffle, label) +
            21 +
            padding.horizontal +
            47;
        final checkWidth = isPreset
            ? 0.0
            : singleLineTextWidth(ctx, l.studio_check, checkLabel) +
                  20 +
                  padding.horizontal +
                  2;
        final extra = max(
          0.0,
          (box.maxWidth -
                  libraryWidth -
                  shuffleWidth -
                  checkWidth -
                  (isPreset ? gap : gap * 2)) /
              (isPreset ? 2 : 3),
        );
        final height = max(
          44.0,
          singleLineTextSize(ctx, l.studio_check, checkLabel).height + 12,
        );
        final shape = RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
        );
        final buttonStyle = TextButton.styleFrom(
          minimumSize: const Size(44, 44),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          padding: padding,
          shape: shape,
        );
        final filled = buttonStyle.copyWith(
          backgroundColor: WidgetStatePropertyAll(controlSurfaceColor(colors)),
        );
        return _promptBar(
          Row(
            spacing: gap,
            children: [
              SizedBox(
                width: libraryWidth + extra,
                height: height,
                child: TextButton(
                  onPressed: chooseLibrary,
                  style: filled,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(name, style: label),
                      const Icon(Icons.expand_more, size: 16),
                    ],
                  ),
                ),
              ),
              SizedBox(
                width: shuffleWidth + extra,
                height: height,
                child: Material(
                  color: controlSurfaceColor(colors),
                  shape: shape,
                  child: Row(
                    children: [
                      Expanded(
                        child: TextButton(
                          onPressed:
                              library == null || loadingLibrary || libraryFailed
                              ? null
                              : () => randomize(),
                          style: buttonStyle,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            spacing: 4,
                            children: [
                              const Icon(Icons.casino_outlined, size: 17),
                              Text(l.studio_shuffle, style: label),
                            ],
                          ),
                        ),
                      ),
                      _splitLine(colors),
                      IconButton(
                        key: const ValueKey('studio-undo-random'),
                        tooltip: l.common_undo,
                        style: IconButton.styleFrom(
                          minimumSize: const Size(44, 44),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: canUndo ? () => update(beforeRandom) : null,
                        icon: const Icon(Icons.undo, size: 19),
                      ),
                    ],
                  ),
                ),
              ),
              if (!isPreset)
                SizedBox(
                  width: checkWidth + extra,
                  height: height,
                  child: TextButton(
                    onPressed: openCheck,
                    style: filled,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      spacing: 4,
                      children: [
                        const Icon(Icons.auto_awesome, size: 16),
                        Text(l.studio_check, style: checkLabel),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          box.maxWidth,
        );
      },
    );
  }

  // 空间不足时同行操作横滚，保留完整文案与触控范围。
  Widget _promptBar(Widget row, double width) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    child: ConstrainedBox(
      constraints: BoxConstraints(minWidth: width),
      child: row,
    ),
  );

  Widget _directionTab(ColorScheme colors, int index) {
    final selected = index == field;
    final border = BorderRadius.circular(20);
    return Semantics(
      selected: selected,
      child: TextButton(
        onPressed: () => select(tab, index),
        style: TextButton.styleFrom(
          minimumSize: const Size(52, 44),
          padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 4),
          foregroundColor: selected ? colors.primary : colors.onSurfaceVariant,
          shape: RoundedRectangleBorder(borderRadius: border),
        ),
        child: Ink(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          decoration: BoxDecoration(
            borderRadius: border,
            color: selected ? colors.primary.withValues(alpha: .10) : null,
          ),
          child: Text(
            side(index),
            style: TextStyle(
              fontSize: 14,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }

  Widget directions(ColorScheme colors, {required bool showLanguage}) {
    final l = context.l10n;
    final first = isPreset ? field ~/ 2 * 2 : 0;
    final allowed = widget.allowedSide;
    final preset = widget.presetSource;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        if (isPreset && doc.fields.length > 2)
          DropdownButton<int>(
            value: first,
            isExpanded: true,
            onChanged: (value) {
              if (value != null) select(tab, value + field % 2);
            },
            items: [
              for (var i = 0; i < doc.fields.length; i += 2)
                DropdownMenuItem(value: i, child: Text(scope(i))),
            ],
          ),
        LayoutBuilder(
          builder: (_, box) => _promptBar(
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              spacing: 8,
              children: [
                Row(
                  children: [
                    if (allowed != 1) _directionTab(colors, first),
                    if (allowed != 0) _directionTab(colors, first + 1),
                  ],
                ),
                if (showLanguage) _languageSwitch(colors),
              ],
            ),
            box.maxWidth,
          ),
        ),
        Divider(height: 10, color: colors.onSurface.withValues(alpha: .19)),
        if (tab == 0)
          Wrap(
            alignment: WrapAlignment.end,
            children: [
              addButton(),
              if (preset != null &&
                  (preset.pickTerms != null || preset.doc.words.isNotEmpty))
                TextButton.icon(
                  onPressed: appendPresetTerms,
                  icon: const Icon(Icons.playlist_add, size: 18),
                  label: Text(
                    preset.pickTerms == null
                        ? l.dictionary_fromWork
                        : l.studio_selectTerms,
                  ),
                ),
              if (!isPreset && doc.words.any((word) => word.field == field))
                TextButton.icon(
                  onPressed: () => refresh(() {
                    editingWord = null;
                    multi = !multi;
                    selectedWords.clear();
                  }),
                  icon: Icon(multi ? Icons.close : Icons.checklist, size: 18),
                  label: Text(multi ? l.common_cancel : l.common_multiSelect),
                ),
              if (!isPreset && multi && selectedWords.isNotEmpty)
                TextButton(
                  onPressed: () => saveWords(
                    doc.words.where((w) => selectedWords.contains(w.id)),
                  ),
                  child: Text(
                    l.studioPicker_preset,
                    textAlign: TextAlign.center,
                  ),
                ),
            ],
          ),
        if (tab == 2)
          TextButton(
            onPressed: () => Clipboard.setData(
              ClipboardData(text: session!.controller.text),
            ),
            child: Text(l.common_copy),
          ),
      ],
    );
  }

  Widget rawUsage() {
    final pc = ref.watch(localGenerationProvider);
    final negative = field.isOdd;
    if (isCanvas && !pc.usesComputer) {
      final target = negative
          ? PromptTokenCountTarget.negative
          : PromptTokenCountTarget.positive;
      return PromptTokenCountAsyncBar(
        usage: ref.watch(promptTokenUsageProvider(target)),
      );
    }
    // 电脑工作流及无绑定的原图没有分词器信息，沿用画布当前模型的估算口径。
    final current = ref.watch(generationParamsNotifierProvider);
    final ImageParams params;
    final bool computer;
    if (isCanvas) {
      final prompt = pc.canvasPrompts(current);
      params = ImageParams(
        model: current.model,
        prompt: prompt.positive,
        negativePrompt: prompt.negative,
      );
      computer = true;
    } else {
      final draft = doc.replaceField(field, session!.controller.text) ?? doc;
      final version = work.version(draft, pc, candidate: binding);
      final base = version.base;
      computer = base == null;
      params =
          base ??
          ImageParams(
            model: current.model,
            prompt: version.effective.fields[0],
            negativePrompt: version.effective.fields[1],
          );
    }
    return PromptTokenCountAsyncBar(
      usage: ref.watch(
        preparedPromptUsageProvider((
          params: params,
          negative: negative,
          computer: computer,
        )),
      ),
    );
  }

  Widget rawEditor() => AutocompleteWrapper(
    key: ObjectKey(session),
    overlayHandle: completions,
    enabled: !failed,
    controller: session!.controller,
    focusNode: focus,
    child: TextField(
      controller: session!.controller,
      focusNode: focus,
      minLines: widget.canvas?.keyboardVisible == true ? 1 : 4,
      maxLines: null,
      decoration: InputDecoration(
        hintText: side(field),
        filled: true,
        fillColor: inputSurfaceFillColor(CreationTheme.of(context).colorScheme),
      ),
    ),
  );

  Iterable<Widget> categories(ColorScheme colors) sync* {
    final groups = <int, List<StudioWord>>{
      for (final id in library!.keys.keys) id: [],
    };
    for (final word in doc.words) {
      if (word.field == field) groups[doc.group(word)]!.add(word);
    }
    for (final group in groups.entries) {
      if (group.value.isNotEmpty) {
        yield groupRow(group.key, group.value, colors);
      }
    }
  }

  Widget groupRow(int index, List<StudioWord> words, ColorScheme colors) {
    final l = context.l10n;
    final locked = doc.groupLocked(field, index);
    final canDraw = library!.canDrawGroup(doc, field, index);
    final actionStyle = IconButton.styleFrom(
      minimumSize: const Size(44, 44),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    return Column(
      key: ValueKey('studio-category-$index'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: InkWell(
                onTap: () => openGroup(index),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 44),
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          groupName(index),
                          style: TextStyle(
                            fontSize: 16,
                            color: colors.onSurface,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        words.length.toString(),
                        style: TextStyle(
                          fontSize: 12,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            IconButton(
              style: actionStyle,
              tooltip: locked ? l.creation_unlock : l.studio_locked,
              onPressed: () => update(doc.toggleGroup(field, index)),
              icon: Icon(
                locked ? Icons.lock_outline : Icons.lock_open,
                size: 20,
                color: locked ? colors.primary : colors.onSurfaceVariant,
              ),
            ),
            IconButton(
              style: actionStyle,
              tooltip: l.onlineGallery_random,
              onPressed: canDraw && !loadingLibrary && !libraryFailed
                  ? () => randomize(index)
                  : null,
              icon: const Icon(Icons.casino_outlined, size: 20),
            ),
            IconButton(
              key: ValueKey('studio-category-add-$index'),
              tooltip: l.common_add,
              style: actionStyle,
              onPressed: locked ? null : () => pickTags(field, category: index),
              icon: const Icon(Icons.add, size: 22),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Wrap(
            spacing: 6,
            children: [for (final word in words) categoryWord(word, colors)],
          ),
        ),
        Divider(color: colors.onSurface.withValues(alpha: .1), height: 1),
      ],
    );
  }

  Widget categoryWord(StudioWord word, ColorScheme colors) {
    final locked = isProtected(word);
    final editing = word == editingWord;
    final sources = wordOrigins(word);
    final changed = sources.any((s) => s.changed);
    final active = doc.active(word);
    final selected = selectedWords.contains(word.id);
    final corners = BorderRadius.circular(9);
    final accent = colors.primary;
    void detail() => editWord(word.field, word);
    return keepEditingWordVisible(
      word,
      InkWell(
        key: ValueKey('studio-category-word-${word.id}'),
        borderRadius: corners,
        onTap: multi
            ? () => selectWord(word)
            : locked
            ? detail
            : () => startWordEdit(word),
        onLongPress: multi ? null : detail,
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 5),
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 10),
          constraints: const BoxConstraints(minWidth: 44, minHeight: 34),
          decoration: BoxDecoration(
            borderRadius: corners,
            color: editing || selected
                ? accent.withValues(alpha: .16)
                : changed && active
                ? accent.withValues(alpha: .08)
                : controlSurfaceColor(colors),
          ),
          foregroundDecoration: BoxDecoration(
            borderRadius: corners,
            border: editing || changed || locked
                ? Border.all(
                    color: editing ? accent : accent.withValues(alpha: .4),
                  )
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (sources.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Icon(
                    changed ? Icons.swap_horiz : Icons.diamond_outlined,
                    semanticLabel: originText(word, sources),
                    size: 16,
                    color: changed && active ? accent : colors.onSurfaceVariant,
                  ),
                ),
              if (locked) ...[
                Icon(Icons.lock_outline, size: 15, color: accent),
                const SizedBox(width: 4),
              ],
              Flexible(
                child: StudioTagLabel(
                  word.display,
                  label: word.label,
                  preferTranslation: true,
                  style: TextStyle(
                    fontSize: 14,
                    color: active ? colors.onSurface : colors.onSurfaceVariant,
                    decoration: word.span.disabled
                        ? TextDecoration.lineThrough
                        : null,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
