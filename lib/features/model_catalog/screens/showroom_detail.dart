part of 'model_showroom.dart';

enum _WorkMenuAction { album, cover, display, delete }

extension _ModelPages on _ShowroomState {
  String coverKey(ShowroomModel m, String? cloud) =>
      'studio.cover.${m.id.isEmpty ? 'novel.${cloud ?? widget.cloudModel}' : m.id}';

  String? personalCover(ShowroomModel m, {String? cloud}) =>
      prefs?.getString(coverKey(m, cloud));

  Widget personalImage(
    ShowroomModel m,
    List<GeneratedImage> works,
    ImageProvider image,
  ) => InkWell(
    onTap: () => openWorks(m, works),
    child: Stack(
      fit: StackFit.expand,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: ImageViewportSurface(
            child: Image(
              image: ResizeImage(image, width: 720),
              fit: BoxFit.cover,
            ),
          ),
        ),
        Positioned(
          left: 6,
          bottom: 6,
          child: Tooltip(
            message: context.l10n.showroom_personal,
            child: const Icon(
              Icons.person_pin_outlined,
              color: ImageViewportSurface.foreground,
              shadows: [Shadow(blurRadius: 4)],
            ),
          ),
        ),
      ],
    ),
  );

  Future<List<GalleryImageRecord>> _archivedWorks(
    ShowroomModel model,
    String cloud,
    List<GeneratedImage> recent,
  ) async {
    if (model.id.startsWith('#')) return const [];
    final database = await ref.read(databaseManagerProvider.future);
    final gallery = database.galleryDataSource!;
    final isCloud = model.id.isEmpty;
    final ids = await gallery.advancedSearch(
      hasGeneration: true,
      model: isCloud ? null : model.id,
      limit: -1,
    );
    final metadata = await gallery.getMetadataByImageIds(ids);
    final paths = {
      for (final item in recent)
        if (item.filePath case final path?) galleryFilePathKey(path),
    };
    bool matches(GalleryMetadataRecord? record) {
      if (record == null) return false;
      if (!isCloud) {
        return record.software == 'ComfyUI' && record.model == model.id;
      }
      return record.software == 'NovelAI' &&
          NaiImageMetadata(
            model: record.model,
            source: record.source,
            software: record.software,
          ).importableModel == cloud;
    }

    final records = await gallery.getImagesByIds([
      for (final id in ids)
        if (matches(metadata[id])) id,
    ]);
    final archived = <GalleryImageRecord>[];
    for (final record in records) {
      if (paths.contains(galleryFilePathKey(record.filePath))) continue;
      if (isCloud || await _hasModelReceipt(record.filePath, model.id)) {
        archived.add(record);
      }
    }
    return archived;
  }

  Future<bool> _hasModelReceipt(String path, String modelId) async {
    try {
      final receipt = LocalGenerationMetadata.read(
        await File(path).readAsBytes(),
      );
      return receipt != null && _receiptModelId(receipt) == modelId;
    } on FileSystemException {
      // 文件可能在图库查询之后被移动或移除。
      return false;
    } on FormatException {
      // 损坏的回执无法确认作品所属的电脑模型。
      return false;
    }
  }

  Future<GeneratedImage?> _readArchivedWork(
    BuildContext page,
    GalleryImageRecord entry,
  ) async {
    try {
      final bytes = await File(entry.filePath).readAsBytes();
      final receipt = LocalGenerationMetadata.read(bytes);
      final metadata = await ImageMetadataService.instance.getMetadataFromBytes(
        bytes,
      );
      final size = await DecodedImageSize.tryRead(bytes);
      if (size == null) throw const FormatException('Invalid image');
      return GeneratedImage(
        id: 'gallery-${entry.id}',
        bytes: bytes,
        width: size.$1,
        height: size.$2,
        createdAt: entry.createdAt,
        filePath: entry.filePath,
        metadata: metadata,
        computerReceipt: receipt,
      );
    } on FileSystemException {
      if (page.mounted) {
        AppToast.error(page, page.l10n.imagePicker_fileDataUnavailable);
      }
    } on FormatException {
      if (page.mounted) {
        AppToast.error(page, page.l10n.imagePicker_fileDataUnavailable);
      }
    }
    return null;
  }

  Future<String?> _savedWorkPath(
    BuildContext page,
    GeneratedImage? image,
    String? path,
  ) async {
    if (path != null) return path;
    final l = page.l10n;
    try {
      final linked = await GeneratedImageFileLink.ensureSaved(ref, image!, l);
      return linked.path;
    } on FileSystemException catch (error) {
      if (page.mounted) AppToast.error(page, l.image_saveFailed('$error'));
    } on StateError catch (error) {
      if (page.mounted) AppToast.error(page, l.image_saveFailed('$error'));
    }
    return null;
  }

  Future<void> _addWorkToAlbum(
    BuildContext page,
    GeneratedImage? image,
    String? path,
  ) async {
    final album = await AlbumSelectDialog.show(page);
    if (album == null || !mounted || !page.mounted) return;
    final saved = await _savedWorkPath(page, image, path);
    if (saved == null || !mounted || !page.mounted) return;
    final count = await ref
        .read(galleryAlbumNotifierProvider.notifier)
        .addImagesByPaths(album.albumId, [saved]);
    if (!page.mounted) return;
    final l = page.l10n;
    if (count > 0) {
      AppToast.success(
        page,
        l.localGallery_addedToAlbumWithName(count, album.albumName),
      );
    } else {
      AppToast.info(page, l.localGallery_albumAddFailed);
    }
  }

  Future<void> _deleteWork(
    BuildContext page, {
    required ShowroomModel model,
    required String? cloud,
    required String coverKey,
    required GeneratedImage? image,
    required GalleryImageRecord? entry,
    required String? path,
    required VoidCallback onRemoved,
  }) async {
    final l = page.l10n;
    if (image != null) {
      await GenerationImageDeletion(
        context: page,
        ref: ref,
      ).confirmAndDelete([image]);
      if (!mounted || !page.mounted) return;
      final stillPresent =
          ref.read(imageGenerationNotifierProvider).findImageById(image.id) !=
          null;
      if (stillPresent) return;
    } else {
      final filePath = entry!.filePath;
      final confirmed = await ThemedConfirmDialog.show(
        context: page,
        title: l.common_confirmDelete,
        content: l.localGallery_confirmDeleteImageContent(p.basename(filePath)),
        confirmText: l.common_delete,
        cancelText: l.common_cancel,
        type: ThemedConfirmDialogType.danger,
        icon: Icons.delete_forever_outlined,
      );
      if (!confirmed || !mounted || !page.mounted) return;
      final protected = await AssetProtectionGuard.confirmDangerousAction(
        context: page,
        ref: ref,
        title: l.localGallery_protectedDeleteTitle,
        content: l.localGallery_protectedDeleteImageContent(
          p.basename(filePath),
        ),
        confirmText: l.localGallery_confirmDelete,
        icon: Icons.delete_outline,
      );
      if (!protected || !mounted || !page.mounted) return;
      final result = (await deleteConfirmedGalleryImages(ref, [
        filePath,
      ])).single;
      if (!result.fileIsGone) return;
    }
    final currentCover = personalCover(model, cloud: cloud);
    if (currentCover != null &&
        (currentCover == image?.id ||
            (path != null && currentCover == path))) {
      await changeCover(coverKey, null);
    }
    onRemoved();
  }

  Future<void> openWorks(
    ShowroomModel m,
    List<GeneratedImage> works, {
    String? cloud,
  }) async {
    final l = context.l10n;
    final archive = _archivedWorks(m, cloud ?? widget.cloudModel, works);
    final key = coverKey(m, cloud);
    final visibleWorks = List<GeneratedImage>.of(works);
    final removedSavedPaths = <String>{};
    final id = await Navigator.push<String>(
      context,
      _showroomRoute(
        builder: (page) => Scaffold(
          appBar: AppBar(title: Text(l.showroom_mine)),
          body: SafeArea(
            child: FutureBuilder(
              future: archive,
              builder: (page, snapshot) => StatefulBuilder(
                builder: (page, refresh) {
                  final cover = personalCover(m, cloud: cloud);
                  final saved = (snapshot.data ?? const <GalleryImageRecord>[])
                      .where((e) => !removedSavedPaths.contains(e.filePath))
                      .toList();
                  final isEmpty =
                      snapshot.connectionState == ConnectionState.done &&
                      !snapshot.hasError &&
                      visibleWorks.isEmpty &&
                      saved.isEmpty;
                  return CustomScrollView(
                    slivers: [
                      if (snapshot.hasError)
                        SliverToBoxAdapter(
                          child: ListTile(
                            title: Text(
                              l.localGallery_loadFailed('${snapshot.error}'),
                            ),
                          ),
                        )
                      else if (snapshot.connectionState != ConnectionState.done)
                        const SliverToBoxAdapter(
                          child: LinearProgressIndicator(),
                        )
                      else if (isEmpty)
                        SliverFillRemaining(
                          hasScrollBody: false,
                          child: Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                spacing: 10,
                                children: [
                                  Icon(
                                    Icons.photo_library_outlined,
                                    size: 36,
                                    color: colors.onSurfaceVariant.withValues(
                                      alpha: 0.65,
                                    ),
                                  ),
                                  Text(
                                    l.localGallery_emptyScopeTitle,
                                    style: TextStyle(
                                      color: colors.onSurfaceVariant,
                                    ),
                                    textAlign: TextAlign.center,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      if (visibleWorks.isNotEmpty || saved.isNotEmpty)
                        SliverPadding(
                          padding: const EdgeInsets.all(12),
                          sliver: SliverGrid.builder(
                            gridDelegate:
                                const SliverGridDelegateWithMaxCrossAxisExtent(
                                  maxCrossAxisExtent: 210,
                                  crossAxisSpacing: 8,
                                  mainAxisSpacing: 8,
                                ),
                            itemCount: visibleWorks.length + saved.length,
                            itemBuilder: (_, index) {
                              final image = visibleWorks.elementAtOrNull(index);
                              final entry = index < visibleWorks.length
                                  ? null
                                  : saved[index - visibleWorks.length];
                              return _workTile(
                                page,
                                m,
                                visibleWorks,
                                cloud: cloud,
                                image: image,
                                entry: entry,
                                cover: cover,
                                coverKey: key,
                                refresh: () => refresh(() {}),
                                onRemoved: () {
                                  if (image != null) {
                                    visibleWorks.removeWhere(
                                      (item) => item.id == image.id,
                                    );
                                  } else if (entry != null) {
                                    removedSavedPaths.add(entry.filePath);
                                  }
                                  if (page.mounted) refresh(() {});
                                },
                              );
                            },
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    if (id == null || !mounted) return;
    ref.read(generationPreviewSelectionProvider.notifier).select(id);
    // 创作版从根导航进入，选中作品时一并退出已保存的编辑页和创作首页。
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  Widget _workTile(
    BuildContext page,
    ShowroomModel m,
    List<GeneratedImage> works, {
    required String? cloud,
    required GeneratedImage? image,
    required GalleryImageRecord? entry,
    required String? cover,
    required String coverKey,
    required VoidCallback refresh,
    required VoidCallback onRemoved,
  }) {
    final l = page.l10n;
    final pageColors = Theme.of(page).colorScheme;
    final path = image == null
        ? entry!.filePath
        : ref
                  .read(imageGenerationNotifierProvider)
                  .findImageById(image.id)
                  ?.filePath ??
              image.filePath;
    final selected = cover != null && (cover == image?.id || cover == path);
    Future<GeneratedImage?> load() async =>
        image ?? await _readArchivedWork(page, entry!);
    final pc = ref.read(localGenerationProvider);
    final canManageDisplay =
        m.editable &&
        pc.connected &&
        (image == null || displayTarget(pc, image) != null);
    return Stack(
      fit: StackFit.expand,
      children: [
        InkWell(
          onTap: () async {
            if (image != null) {
              Navigator.pop(page, image.id);
              return;
            }
            final archived = await load();
            if (archived == null || !page.mounted) return;
            await ImageDetailViewer.showSingle(
              page,
              image: FileImageDetailData(
                filePath: entry!.filePath,
                cachedBytes: archived.bytes,
                initialMetadata: archived.metadata,
              ),
              callbacks: ImageDetailCallbacks(
                onSaveScheme: (panel, _) => saveResultAsScheme(panel, archived),
              ),
            );
          },
          child: ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: ImageViewportSurface(
              child: image != null
                  ? Image.memory(
                      image.bytes,
                      cacheWidth: 420,
                      fit: BoxFit.cover,
                    )
                  : Image.file(
                      File(path!),
                      cacheWidth: 420,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) =>
                          const Icon(Icons.broken_image_outlined),
                    ),
            ),
          ),
        ),
        PositionedDirectional(
          top: 6,
          end: 6,
          child: Theme(
            data: Theme.of(page).copyWith(
              dividerTheme: DividerThemeData(
                color: pageColors.onSurface.withValues(alpha: 0.08),
                thickness: 1,
                space: 8,
              ),
            ),
            child: PopupMenuButton<_WorkMenuAction>(
              tooltip: l.common_moreActions,
              padding: EdgeInsets.zero,
              color: schemePanelColor(pageColors),
              elevation: 4,
              shadowColor: Colors.black54,
              surfaceTintColor: Colors.transparent,
              position: PopupMenuPosition.under,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(
                  color: pageColors.onSurface.withValues(alpha: 0.08),
                ),
              ),
            onSelected: (action) async {
              switch (action) {
                case _WorkMenuAction.album:
                  await _addWorkToAlbum(page, image, path);
                case _WorkMenuAction.cover:
                  final saved = selected
                      ? null
                      : await _savedWorkPath(page, image, path);
                  if (!mounted ||
                      !page.mounted ||
                      (!selected && saved == null)) {
                    return;
                  }
                  await changeCover(coverKey, saved);
                  if (page.mounted) refresh();
                case _WorkMenuAction.display:
                  final work = await load();
                  if (work == null || !mounted || !page.mounted) return;
                  final model = displayTarget(
                    ref.read(localGenerationProvider),
                    work,
                  );
                  if (model == null) {
                    AppToast.warning(page, l.localImageUnsupportedOperation);
                    return;
                  }
                  await editModelDisplay(
                    page,
                    model,
                    image: work,
                    works: works,
                  );
                case _WorkMenuAction.delete:
                  await _deleteWork(
                    page,
                    model: m,
                    cloud: cloud,
                    coverKey: coverKey,
                    image: image,
                    entry: entry,
                    path: path,
                    onRemoved: onRemoved,
                  );
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                value: _WorkMenuAction.album,
                child: Row(
                  spacing: 12,
                  children: [
                    Icon(
                      Icons.photo_album_outlined,
                      size: 20,
                      color: pageColors.onSurfaceVariant,
                    ),
                    Text(l.localGallery_addToAlbum),
                  ],
                ),
              ),
              PopupMenuItem(
                value: _WorkMenuAction.cover,
                enabled: prefs != null,
                child: Row(
                  spacing: 12,
                  children: [
                    Icon(
                      selected
                          ? Icons.restore_rounded
                          : Icons.wallpaper_rounded,
                      size: 20,
                      color: pageColors.onSurfaceVariant,
                    ),
                    Text(selected ? l.showroom_restore : l.showroom_cover),
                  ],
                ),
              ),
              if (canManageDisplay)
                PopupMenuItem(
                  value: _WorkMenuAction.display,
                  child: Row(
                    spacing: 12,
                    children: [
                      Icon(
                        Icons.dashboard_customize_outlined,
                        size: 20,
                        color: pageColors.onSurfaceVariant,
                      ),
                      Text(l.showroom_setDisplay),
                    ],
                  ),
                ),
              const PopupMenuDivider(height: 8),
              PopupMenuItem(
                value: _WorkMenuAction.delete,
                child: Row(
                  spacing: 12,
                  children: [
                    Icon(
                      Icons.delete_outline,
                      size: 20,
                      color: pageColors.error,
                    ),
                    Text(
                      l.common_delete,
                      style: TextStyle(color: pageColors.error),
                    ),
                  ],
                ),
              ),
            ],
            child: Container(
              width: 34,
              height: 34,
              decoration: const BoxDecoration(
                color: Colors.black54,
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.more_horiz,
                size: 20,
                color: ImageViewportSurface.foreground,
              ),
            ),
          ),
          ),
        ),
      ],
    );
  }

  List<Widget> featuredImages(ShowroomModel m) {
    final display = m.display;
    final gallery = display.whereType<Map>().toList();
    final titles = [
      for (final (i, slot) in display.indexed)
        if (slot != null)
          slot['theme'] == null
              ? _positionName(context.l10n, i)
              : label(slot['theme'] as String),
    ];
    var next = 0;
    return [
      for (final slot in display)
        if (slot != null)
          pictureGallery(gallery, titles, next++, model: m)
        else
          Icon(Icons.image_outlined, color: colors.onSurfaceVariant),
    ];
  }

  Widget preview(ShowroomModel m, Map sample) => pictureGallery(m.samples, [
    for (final s in m.samples) label(s['theme'] as String),
  ], m.samples.indexOf(sample));

  Widget? recipeButton(BuildContext viewer, ShowroomModel model, Map sample) {
    final inputs = sample['inputs'] as Map?;
    if (inputs == null || inputs.isEmpty) return null;
    final workflow = model.workflows
        .where((w) => w.id == sample['workflow'])
        .firstOrNull;
    if (workflow == null) return null;
    final recipe = DisplayRecipe(workflow, Map<String, Object>.from(inputs));
    final l = context.l10n;
    return SafeArea(
      child: TextButton.icon(
        icon: const Icon(Icons.tune_rounded),
        label: Text(l.studio_record),
        onPressed: () async {
          final reuse = await AdaptivePresenter.showForm<bool>(
            context: viewer,
            title: l.studio_record,
            headerScrollsWithContent: true,
            builder: (page, scroll) => ContentSizedAdaptiveForm(
              scrollController: scroll,
              content: [
                Text(model.name, style: Theme.of(page).textTheme.titleMedium),
                for (final field in workflow.inputs)
                  if (inputs[field['id']] case final value?)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(field['name'] as String),
                      subtitle: SelectableText(value.toString()),
                    ),
                AdaptiveFormFooter(
                  primary: FilledButton(
                    onPressed: () => Navigator.pop(page, true),
                    child: Text(l.shortcut_action_reuse_params),
                  ),
                ),
              ],
            ),
          );
          if (reuse != true || !mounted || !viewer.mounted || choosing) return;
          final pc = ref.read(localGenerationProvider);
          if (!identical(pc.showcase(model.id), model.snapshot)) {
            await ModelChange.unavailable(viewer, l.showroom_displayChanged);
            return;
          }
          await choose(model, recipe: recipe);
        },
      ),
    );
  }

  Widget pictureGallery(
    List<Map> images,
    List<String> titles,
    int index, {
    ShowroomModel? model,
  }) {
    return Semantics(
      button: true,
      label: titles[index],
      child: InkWell(
        onTap: () => Navigator.push<void>(
          context,
          _showroomRoute(
            builder: (_) => SampleViewer(
              resources: [for (final s in images) s['image'] as String],
              titles: titles,
              initial: index,
              controls: model == null
                  ? null
                  : (viewer, i) => recipeButton(viewer, model, images[i]),
            ),
          ),
        ),
        child: ShowroomSample.thumbnail(images[index]),
      ),
    );
  }

  Future<void> openDetails(ShowroomModel m, List<GeneratedImage> works) async {
    final l = context.l10n;
    var cloud = widget.cloudModel;
    var matching = works;
    final action = await Navigator.push<String>(
      context,
      _showroomRoute(
        builder: (page) => ColoredBox(
          color: Theme.of(page).scaffoldBackgroundColor,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: _contentWidth),
              child: Scaffold(
                appBar: AppBar(
                  title: Text(l.showroom_details),
                  actions: [
                    if (widget.canChat)
                      IconButton(
                        tooltip: l.studio_ask,
                        icon: const Icon(Icons.chat_bubble_outline_rounded),
                        onPressed: () => Navigator.pop(page, 'chat'),
                      ),
                  ],
                ),
                body: SafeArea(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
                    child: StatefulBuilder(
                      builder: (_, rebuild) => Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            m.name,
                            style: const TextStyle(
                              fontSize: 23,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          if (m.id.isEmpty) ...[
                            const SizedBox(height: 12),
                            Text(l.showroom_cloudInfo),
                            const SizedBox(height: 12),
                            DropdownButtonFormField<String>(
                              initialValue: ImageModels.selectorModel(cloud),
                              isExpanded: true,
                              items: [
                                for (final id in ImageModels.visibleModels(
                                  current: cloud,
                                ))
                                  DropdownMenuItem(
                                    value: id,
                                    child: Text(
                                      ImageModels.modelDisplayNames[id] ?? id,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                              ],
                              onChanged: (v) {
                                if (v != null) {
                                  rebuild(() {
                                    cloud =
                                        v ==
                                            ImageModels.selectorModel(
                                              widget.cloudModel,
                                            )
                                        ? widget.cloudModel
                                        : v;
                                    matching = ref
                                        .read(imageGenerationNotifierProvider)
                                        .mergedPanelImages
                                        .where(
                                          (image) => showroomMatches(
                                            image,
                                            m.id,
                                            cloud,
                                          ),
                                        )
                                        .toList();
                                  });
                                }
                              },
                            ),
                          ] else ...[
                            ...modelInfo(m),
                            if (m.operations.isNotEmpty)
                              section(m.operations.map(label).join(' · ')),
                          ],
                          if (m.editable)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(
                                Icons.dashboard_customize_outlined,
                              ),
                              title: Text(l.showroom_manageDisplay),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: () async {
                                final saved = await editModelDisplay(
                                  page,
                                  m,
                                  works: matching,
                                );
                                if (saved != true ||
                                    !page.mounted ||
                                    !mounted) {
                                  return;
                                }
                                final pc = ref.read(localGenerationProvider);
                                rebuild(
                                  () => m = ShowroomModel(
                                    m.id,
                                    m.name,
                                    pc.showcase(m.id),
                                    pc.models,
                                  ),
                                );
                              },
                            ),
                          ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.photo_library_outlined),
                              title: Text(l.showroom_mine),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: () => Navigator.pop(page, 'works'),
                            ),
                          if (m.workflows.isNotEmpty) professional(m),
                        ],
                      ),
                    ),
                  ),
                ),
                bottomNavigationBar: SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Consumer(
                      builder: (_, ref, _) {
                        final pc = ref.watch(localGenerationProvider);
                        return useButton(
                          pc.busy || pc.hasJob
                              ? null
                              : () => Navigator.pop(page, 'use'),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (!mounted) return;
    switch (action) {
      case 'works':
        await openWorks(m, matching, cloud: cloud);
      case 'chat':
        Navigator.pop(context, true);
      case 'use':
        await choose(m, cloud: cloud);
    }
  }

  List<Widget> modelInfo(ShowroomModel m) {
    final l = context.l10n;
    return [
      if (m.family.isNotEmpty)
        Text(
          '${l.showroom_family}  ${m.family}',
          style: TextStyle(color: colors.onSurfaceVariant),
        ),
      for (final field in {
        'style': l.showroom_style,
        'usage': l.showroom_use,
      }.entries)
        if (m.profile[field.key] case final String value)
          Text(
            '${field.value}  $value',
            style: TextStyle(color: colors.onSurfaceVariant),
          ),
      if (m.hasFeatured) ...[
        section(l.showroom_featured),
        _DisplayLayout(featuredImages(m)),
        if (m.samples.isNotEmpty) section(l.showroom_standard),
      ],
      if (m.samples.isNotEmpty) ...[
        const SizedBox(height: 16),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 6,
          children: [
            for (final s in m.samples.take(3))
              Expanded(
                child: Column(
                  children: [
                    AspectRatio(aspectRatio: 0.88, child: preview(m, s)),
                    Text(
                      label(s['theme'] as String),
                      style: TextStyle(color: colors.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
          ],
        ),
        for (final s in m.samples.skip(3))
          ListTile(
            leading: SizedBox.square(dimension: 56, child: preview(m, s)),
            title: Text(
              label(s['theme'] as String),
              style: TextStyle(color: colors.onSurfaceVariant),
            ),
          ),
        const SizedBox(height: 12),
        time(m, details: true),
      ] else if (!m.id.startsWith('#'))
        Text(l.showroom_noSamples),
    ];
  }

  Widget professional(ShowroomModel m) {
    final l = context.l10n;
    final loader = m.workflows.any(
      (w) => w.inputs.any(
        (f) =>
            f['display'] != 'hidden' &&
            RegExp(
              r'(^|_)lora(_|$)',
              caseSensitive: false,
            ).hasMatch(f['id'] as String),
      ),
    );
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: Text(l.showroom_advanced),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (m.measuredCount > 0)
          Text(
            l.studio_duration,
            style: TextStyle(color: colors.onSurfaceVariant),
          ),
        for (final model in m.workflows) ...[
          section(model.name),
          if (model.description.isNotEmpty)
            Text(
              model.description.replaceFirst(RegExp(r'^底模 .*?\n'), ''),
              style: TextStyle(color: colors.onSurfaceVariant),
            ),
          defaults(model),
        ],
        if (!m.id.startsWith('#')) ...[
          section(l.showroom_lora),
          if (m.family.isNotEmpty)
            Text(m.family, style: TextStyle(color: colors.onSurfaceVariant)),
          Text(loader ? l.showroom_loraHint : l.showroom_noLoader),
          if (m.profile['evidence'] case final String source)
            Text('${l.showroom_source} · $source'),
        ],
      ],
    );
  }

  Widget section(String title) => Padding(
    padding: const EdgeInsets.only(top: 20, bottom: 8),
    child: Text(
      title,
      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
    ),
  );
  Widget defaults(LocalImageModel model) {
    const keys = {
      'width',
      'height',
      'steps',
      'cfg',
      'sampler',
      'scheduler',
      'guidance',
      'shift',
      'denoise',
    };
    final fields = model.inputs.where(
      (f) =>
          keys.contains(f['id']) &&
          f['display'] != 'hidden' &&
          f['default'] != null,
    );
    if (fields.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        section(context.l10n.showroom_defaults),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final f in fields)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: controlSurfaceColor(colors),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  "${f['name']}  ${f['default']}",
                  style: const TextStyle(fontSize: 13),
                ),
              ),
          ],
        ),
      ],
    );
  }
}
