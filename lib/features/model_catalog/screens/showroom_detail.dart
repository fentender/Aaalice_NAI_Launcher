part of 'model_showroom.dart';

extension _ModelPages on _ShowroomState {
  String coverKey(ShowroomModel m, String? cloud) =>
      'studio.cover.${m.id.isEmpty ? 'novel.${cloud ?? widget.cloudModel}' : m.id}';

  GeneratedImage? personalCover(
    ShowroomModel m,
    List<GeneratedImage> works, {
    String? cloud,
  }) {
    final id = prefs?.getString(coverKey(m, cloud));
    return id == null ? null : works.where((w) => w.id == id).firstOrNull;
  }

  Widget personalImage(
    ShowroomModel m,
    List<GeneratedImage> works,
    GeneratedImage image,
  ) => InkWell(
    onTap: () => openWorks(m, works),
    child: Stack(
      fit: StackFit.expand,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: ImageViewportSurface(
            child: Image.memory(
              image.bytes,
              fit: BoxFit.cover,
              cacheWidth: 720,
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

  Future<void> openWorks(
    ShowroomModel m,
    List<GeneratedImage> works, {
    String? cloud,
  }) async {
    final l = context.l10n;
    final id = await Navigator.push<String>(
      context,
      _showroomRoute(
        builder: (page) => Scaffold(
          appBar: AppBar(title: Text(l.showroom_mine)),
          body: SafeArea(
            child: StatefulBuilder(
              builder: (page, refresh) {
                final cover = personalCover(m, works, cloud: cloud);
                return CustomScrollView(
                  slivers: [
                    SliverToBoxAdapter(
                      child: ListTile(
                        title: Text(m.name),
                        subtitle: Text(l.showroom_scope),
                      ),
                    ),
                    SliverPadding(
                      padding: const EdgeInsets.all(12),
                      sliver: SliverGrid.builder(
                        gridDelegate:
                            const SliverGridDelegateWithMaxCrossAxisExtent(
                              maxCrossAxisExtent: 210,
                              crossAxisSpacing: 8,
                              mainAxisSpacing: 8,
                            ),
                        itemCount: works.length,
                        itemBuilder: (_, i) {
                          final image = works[i];
                          final selected = cover == image;
                          return Stack(
                            fit: StackFit.expand,
                            children: [
                              InkWell(
                                onTap: () => Navigator.pop(page, image.id),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(14),
                                  child: ImageViewportSurface(
                                    child: Image.memory(
                                      image.bytes,
                                      cacheWidth: 420,
                                      fit: BoxFit.cover,
                                    ),
                                  ),
                                ),
                              ),
                              Positioned(
                                top: 4,
                                right: 4,
                                child: IconButton.filled(
                                  tooltip: selected
                                      ? l.showroom_restore
                                      : l.showroom_cover,
                                  style: IconButton.styleFrom(
                                    backgroundColor: Colors.black54,
                                    foregroundColor:
                                        ImageViewportSurface.foreground,
                                  ),
                                  icon: Icon(
                                    selected
                                        ? Icons.restore_rounded
                                        : Icons.wallpaper_rounded,
                                  ),
                                  onPressed: () async {
                                    await changeCover(
                                      coverKey(m, cloud),
                                      selected ? null : image.id,
                                    );
                                    if (page.mounted) refresh(() {});
                                  },
                                ),
                              ),
                            ],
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
    );
    if (id == null || !mounted) return;
    ref.read(generationPreviewSelectionProvider.notifier).select(id);
    // 创作版从根导航进入，选中作品时一并退出已保存的编辑页和创作首页。
    Navigator.of(context).popUntil((route) => route.isFirst);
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
                          if (matching.isNotEmpty)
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
