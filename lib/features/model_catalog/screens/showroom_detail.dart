part of 'model_showroom.dart';

extension _ModelPages on _ShowroomState {
  String coverKey(ShowroomModel m) => 'studio.cover.${m.id}';

  String? personalCover(ShowroomModel m) => prefs?.getString(coverKey(m));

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
    List<GeneratedImage> recent,
  ) async {
    if (model.id.startsWith('#')) return const [];
    final database = await ref.read(databaseManagerProvider.future);
    final gallery = database.galleryDataSource!;
    final ids = await gallery.advancedSearch(
      hasGeneration: true,
      model: model.id,
      limit: -1,
    );
    final metadata = await gallery.getMetadataByImageIds(ids);
    final paths = {
      for (final item in recent)
        if (item.filePath case final path?) galleryFilePathKey(path),
    };
    bool matches(GalleryMetadataRecord? record) =>
        record?.software == 'ComfyUI' && record?.model == model.id;

    final records = await gallery.getImagesByIds([
      for (final id in ids)
        if (matches(metadata[id])) id,
    ]);
    final archived = <GalleryImageRecord>[];
    for (final record in records) {
      if (paths.contains(galleryFilePathKey(record.filePath))) continue;
      if (await _hasModelReceipt(record.filePath, model.id)) {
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
    final currentCover = personalCover(model);
    if (currentCover != null &&
        (currentCover == image?.id ||
            (path != null && currentCover == path))) {
      await changeCover(coverKey, null);
    }
    onRemoved();
  }

  Future<bool?> openWorks(
    ShowroomModel m,
    List<GeneratedImage> works,
  ) async {
    final archive = _archivedWorks(m, works);
    final key = coverKey(m);
    String? openedCanvasId;
    final saved = await openShowroomWorkspace(
      context,
      model: m,
      works: works,
      archivedFuture: archive,
      loadArchived: _readArchivedWork,
      getPersonalCover: () => personalCover(m),
      onSetPersonalCover: (value) async {
        if (value == null) {
          await changeCover(key, null);
          return;
        }
        final work = works
            .where((w) => w.id == value || w.filePath == value)
            .firstOrNull;
        final savedPath = await _savedWorkPath(
          context,
          work,
          work != null ? work.filePath : value,
        );
        if (!mounted || savedPath == null) return;
        await changeCover(key, savedPath);
      },
      onAddToAlbum: _addWorkToAlbum,
      onDeleteWork: (
        page, {
        required image,
        required entry,
        required path,
        required onRemoved,
      }) => _deleteWork(
        page,
        model: m,
        coverKey: key,
        image: image,
        entry: entry,
        path: path,
        onRemoved: onRemoved,
      ),
      onOpenInCanvas: (id) {
        openedCanvasId = id;
        Navigator.pop(context, false);
      },
    );
    if (openedCanvasId != null && mounted) {
      ref
          .read(generationPreviewSelectionProvider.notifier)
          .select(openedCanvasId!);
      // 创作版从根导航进入，选中作品时一并退出已保存的编辑页和创作首页。
      Navigator.of(context).popUntil((route) => route.isFirst);
      return saved;
    }
    return saved;
  }

  List<Widget> featuredImages(ShowroomModel m) {
    final display = m.display;
    final gallery = display.whereType<Map>().toList();
    final titles = [
      for (final (i, slot) in display.indexed)
        if (slot != null)
          i < 3 && slot['theme'] != null
              ? context.l10n.showroomLabel(slot['theme'] as String)
              : _positionName(context.l10n, i),
    ];
    var next = 0;
    return [
      for (final slot in display)
        if (slot != null)
          pictureGallery(gallery, titles, next++, model: m),
    ];
  }

  Widget preview(ShowroomModel m, Map sample) => pictureGallery(m.samples, [
    for (final s in m.samples) context.l10n.showroomLabel(s['theme'] as String),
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
                          ...modelInfo(m),
                          if (m.operations.isNotEmpty)
                            section(
                              m.operations.map(context.l10n.showroomLabel).join(' · '),
                            ),
                          if (m.editable)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(
                                Icons.dashboard_customize_outlined,
                              ),
                              title: Text(l.showroom_manageDisplay),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: () async {
                                final saved = await openWorks(m, works);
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
        await openWorks(m, works);
      case 'chat':
        Navigator.pop(context, true);
      case 'use':
        await choose(m);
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
                      context.l10n.showroomLabel(s['theme'] as String),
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
              context.l10n.showroomLabel(s['theme'] as String),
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
          if (model.composition case final capability?) ...[
            if (capability.roles.isNotEmpty)
              Text(
                '${l.studio_ref} (${capability.referenceLimit}) · '
                '${capability.roles.values.map((role) => role.name).join(' · ')}',
              ),
            if (capability.loras.isNotEmpty)
              Text(
                'LoRA (${capability.loraLimit}) · '
                '${capability.loras.values.map((lora) => lora.name).join(' · ')}',
              ),
            if (postUpscalers(model, ref.read(localGenerationProvider).models)
                case final options when options.isNotEmpty)
              Text(
                '${l.composition_postUpscale} · '
                '${options.map((option) => option.canvas!.name).join(' · ')}',
              ),
          ],
        ],
        if (!m.id.startsWith('#')) ...[
          if (m.family.isNotEmpty)
            Text(m.family, style: TextStyle(color: colors.onSurfaceVariant)),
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
