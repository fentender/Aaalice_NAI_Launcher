part of 'model_showroom.dart';

typedef ApplyShowroomLora =
    Future<bool> Function(BuildContext context, String modelId, String loraId);

mixin _LoraShowroom on ConsumerState<_Showroom> {
  final loraSearch = TextEditingController();
  bool showingLoras = false;
  String? loraBase, loraCategory;
  _Group loraGroup = _Group.all;

  SharedPreferences? get prefs;
  ShowroomPosition get _loras;
  Future<void> openLoraModel(String id);

  @override
  void dispose() {
    loraSearch.dispose();
    super.dispose();
  }

  String? _loraPreferenceKey(LocalGenerationController computer, _Group group) {
    final peer = computer.pairingTarget;
    return peer == null ? null : 'showroom.lora.$peer.${group.name}';
  }

  List<String> _loraPreferences(
    LocalGenerationController computer,
    _Group group,
  ) {
    final key = _loraPreferenceKey(computer, group);
    return key == null ? const [] : prefs?.getStringList(key) ?? const [];
  }

  Future<void> _toggleLoraFavorite(
    LocalGenerationController computer,
    String id,
  ) async {
    final key = _loraPreferenceKey(computer, _Group.favorites);
    final store = prefs;
    if (key == null || store == null) return;
    final favorites = [...store.getStringList(key) ?? const <String>[]];
    if (!favorites.remove(id)) favorites.insert(0, id);
    await store.setStringList(key, favorites);
    if (mounted) setState(() {});
  }

  List<Widget> loraSlivers(LocalGenerationController computer) {
    final l = context.l10n;
    final catalog = LoraCatalog(computer.registry);
    final favorites = _loraPreferences(computer, _Group.favorites);
    final resources = catalog.search(
      query: loraSearch.text,
      model: loraBase,
      category: loraCategory,
      only: loraGroup == _Group.all
          ? null
          : _loraPreferences(computer, loraGroup),
    );
    _loras.bind([for (final resource in resources) resource.id]);
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            spacing: 8,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              CollectionSearchField(
                controller: loraSearch,
                hintText: l.loraSearch_hint,
                clearTooltip: l.common_clear,
                onChanged: (_) => setState(() {}),
              ),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  _loraFilter(
                    label: loraBase == null
                        ? l.loraFilter_baseModel
                        : computer.canvasChoices[loraBase] ?? loraBase!,
                    allLabel: l.showroom_all,
                    options: {
                      for (final id in catalog.modelIds)
                        id: computer.canvasChoices[id] ?? id,
                    },
                    choose: (value) => setState(() => loraBase = value),
                  ),
                  _loraFilter(
                    label: loraCategory ?? l.loraFilter_category,
                    allLabel: l.showroom_all,
                    options: {
                      for (final label in catalog.categories) label: label,
                    },
                    choose: (value) => setState(() => loraCategory = value),
                  ),
                  for (final (group, name) in [
                    (_Group.favorites, l.showroom_favorites),
                    (_Group.recent, l.studioPicker_recent),
                  ])
                    CollectionFilterChip.choice(
                      label: Text(name),
                      selected: loraGroup == group,
                      onSelected: (selected) => setState(
                        () => loraGroup = selected ? group : _Group.all,
                      ),
                    ),
                ],
              ),
              if (!computer.connected) Text(l.showroom_cachedOffline),
            ],
          ),
        ),
      ),
      if (resources.isEmpty)
        SliverToBoxAdapter(child: AppStateView.empty(title: l.showroom_empty))
      else
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
          sliver: SliverLayoutBuilder(
            builder: (context, constraints) {
              final text = MediaQuery.textScalerOf(context).scale(14);
              return SliverGrid.builder(
                key: _loras.listKey,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  crossAxisSpacing: 10,
                  mainAxisSpacing: 10,
                  mainAxisExtent:
                      (constraints.crossAxisExtent - 10) / 2 + text * 4 + 16,
                ),
                itemCount: resources.length,
                itemBuilder: (context, index) {
                  final resource = resources[index];
                  return _LoraCard(
                    key: ValueKey(resource.id),
                    resource: resource,
                    models: computer.canvasChoices,
                    favorite: favorites.contains(resource.id),
                    onOpen: () => openLora(resource),
                    onFavorite: prefs == null || computer.pairingTarget == null
                        ? null
                        : () => _toggleLoraFavorite(computer, resource.id),
                  );
                },
              );
            },
          ),
        ),
    ];
  }

  Widget _loraFilter({
    required String label,
    required String allLabel,
    required Map<String, String> options,
    required ValueChanged<String?> choose,
  }) => LocalMenuAnchor(
    menuChildren: [
      MenuItemButton(onPressed: () => choose(null), child: Text(allLabel)),
      for (final entry in options.entries)
        MenuItemButton(
          onPressed: () => choose(entry.key),
          child: Text(entry.value),
        ),
    ],
    builder: (_, menu, _) => CompactIconButton(
      icon: Icons.filter_list_rounded,
      label: label,
      trailingIcon: Icons.expand_more,
      onPressed: () => menu.isOpen ? menu.close() : menu.open(),
    ),
  );

  Future<void> openLora(LocalModelResource resource) async {
    final computer = ref.read(localGenerationProvider);
    final pairing = computer.pairingTarget;
    final showroom = ModalRoute.of(context);
    final used = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => _LoraDetails(
          resource: resource,
          pairing: pairing,
          apply: widget.applyLora,
          openModel: openLoraModel,
        ),
      ),
    );
    if (!mounted || used != true || pairing != computer.pairingTarget) return;
    final key = _loraPreferenceKey(computer, _Group.recent);
    final store = prefs;
    if (key != null && store != null) {
      final recent = [...store.getStringList(key) ?? const <String>[]]
        ..remove(resource.id)
        ..insert(0, resource.id);
      await store.setStringList(key, recent);
    }
    if (mounted && showroom?.isActive == true) {
      final navigator = Navigator.of(context);
      navigator.popUntil((route) => route == showroom);
      if (showroom!.isCurrent) navigator.pop();
    }
  }
}

class _LoraCard extends StatelessWidget {
  const _LoraCard({
    super.key,
    required this.resource,
    required this.models,
    required this.favorite,
    required this.onOpen,
    required this.onFavorite,
  });

  final LocalModelResource resource;
  final Map<String, String> models;
  final bool favorite;
  final VoidCallback onOpen;
  final VoidCallback? onFavorite;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = context.l10n;
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onOpen,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: ImageCardFrame(
                radius: 0,
                actions: PositionedDirectional(
                  top: 4,
                  end: 4,
                  child: CompactIconButton(
                    icon: favorite ? Icons.favorite : Icons.favorite_border,
                    tooltip: favorite ? l.common_unfavorite : l.common_favorite,
                    isActive: favorite,
                    toggleable: true,
                    onPressed: onFavorite,
                  ),
                ),
                child: LoraShowroomThumbnail(resource: resource),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    resource.loraProfile?.displayName ?? resource.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                  Text(
                    resource.models.map((id) => models[id] ?? id).join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class LoraShowroomThumbnail extends StatelessWidget {
  const LoraShowroomThumbnail({super.key, required this.resource});

  final LocalModelResource resource;

  @override
  Widget build(BuildContext context) {
    final profile = resource.loraProfile;
    final samples = profile != null
        ? profile.samples
              .where(
                (sample) => sample.resourceVersion == profile.resourceVersion,
              )
              .toList()
        : const <LoraSample>[];
    final cover =
        samples.where((sample) => sample.id == profile?.coverId).firstOrNull ??
        samples.firstOrNull;
    if (cover == null) {
      return const Center(child: Icon(Icons.photo_outlined));
    }
    return _LoraSampleImage(profile!, cover);
  }
}

Future<bool> _applyCanvasShowroomLora(
  BuildContext context,
  CanvasModelOperations operations,
  String modelId,
  String loraId, {
  required bool Function() current,
}) async {
  final baseline = operations.beginEdit();
  final result = await operations.addLoraFromShowroom(
    baseline: baseline,
    modelId: modelId,
    loraId: loraId,
    current: current,
    confirm: (change) {
      if (change.conflicts.isNotEmpty) return change.confirm(context);
      final l = context.l10n;
      return ThemedConfirmDialog.show(
        context: context,
        title: l.showroom_choose,
        content:
            '${l.loraFilter_baseModel} · '
            '${baseline.computer.canvasChoices[modelId] ?? modelId}',
      );
    },
  );
  if (!result.applied && context.mounted) {
    AppToast.warning(
      context,
      result.localizedReason(context.l10n) ?? context.l10n.showroom_unsupported,
    );
  }
  return result.applied;
}

class _LoraDetails extends ConsumerStatefulWidget {
  const _LoraDetails({
    required this.resource,
    required this.pairing,
    required this.apply,
    required this.openModel,
  });

  final LocalModelResource resource;
  final String? pairing;
  final ApplyShowroomLora? apply;
  final Future<void> Function(String) openModel;

  @override
  ConsumerState<_LoraDetails> createState() => _LoraDetailsState();
}

class _LoraDetailsState extends ConsumerState<_LoraDetails> {
  bool _applying = false;

  Future<void> _apply(String model, String id) async {
    setState(() => _applying = true);
    try {
      final applied = await widget.apply!(context, model, id);
      if (applied && mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(true);
      }
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final computer = ref.watch(localGenerationProvider);
    final samePair = computer.pairingTarget == widget.pairing;
    final published = samePair
        ? computer.registry.where((r) => r.id == widget.resource.id).firstOrNull
        : null;
    final resource = published ?? widget.resource;
    final profile = resource.loraProfile;
    final samples = samePair && profile != null
        ? profile.samples
              .where(
                (sample) => sample.resourceVersion == profile.resourceVersion,
              )
              .toList()
        : const <LoraSample>[];
    final title = profile?.displayName ?? resource.name;
    return Scaffold(
      appBar: PageTopBar(
        context: context,
        title: title,
        actions: [
          if (profile != null && published != null && computer.connected)
            CompactIconButton(
              icon: Icons.collections_outlined,
              tooltip: l.loraSample_manage,
              onPressed: () => _openLoraSampleEditor(context, profile),
            ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (!samePair || !computer.connected)
              Text(l.showroom_cachedOffline),
            if (profile == null || samples.isEmpty)
              AppStateView.empty(title: l.showroom_noSamples)
            else
              for (final (index, sample) in samples.indexed) ...[
                AspectRatio(
                  aspectRatio: 16 / 10,
                  child: InkWell(
                    onTap: () => Navigator.of(context).push<void>(
                      MaterialPageRoute(
                        builder: (_) => SampleViewer(
                          resources: [for (final item in samples) item.image],
                          titles: List.filled(samples.length, title),
                          initial: index,
                          imageBuilder: (index) => _LoraSampleImage(
                            profile,
                            samples[index],
                            thumbnail: false,
                            pairing: widget.pairing,
                          ),
                        ),
                      ),
                    ),
                    child: _LoraSampleImage(profile, sample),
                  ),
                ),
                _SampleAttribution(sample.attribution),
                const SizedBox(height: 10),
              ],
            if (profile?.description case final description?)
              SelectableText(description),
            if (resource.recommendations case final tips?)
              LoraRecommendationPanel(id: resource.id, tips: tips),
            Text(
              l.loraFilter_baseModel,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            for (final modelId in resource.models)
              ListTile(
                title: Text(computer.canvasChoices[modelId] ?? modelId),
                onTap: samePair && computer.canvasChoices.containsKey(modelId)
                    ? () => widget.openModel(modelId)
                    : null,
                trailing: widget.apply == null
                    ? null
                    : FilledButton.tonal(
                        onPressed:
                            _applying ||
                                published == null ||
                                !computer.canPrepareForeground
                            ? null
                            : () => _apply(modelId, resource.id),
                        child: Text(l.showroom_choose),
                      ),
              ),
          ],
        ),
      ),
    );
  }
}

class _LoraSampleImage extends ConsumerWidget {
  const _LoraSampleImage(
    this.profile,
    this.sample, {
    this.thumbnail = true,
    this.alignment,
    this.pairing,
  });

  final LoraProfile profile;
  final LoraSample sample;
  final bool thumbnail;
  final Alignment? alignment;
  final String? pairing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final computer = ref.watch(localGenerationProvider);
    if (pairing != null && pairing != computer.pairingTarget) {
      return const Center(child: Icon(Icons.image_not_supported_outlined));
    }
    Widget image(Uint8List data) => Image.memory(
      data,
      fit: thumbnail ? BoxFit.cover : BoxFit.contain,
      alignment: alignment ?? Alignment(sample.x, sample.y),
      errorBuilder: (_, _, _) =>
          const Center(child: Icon(Icons.broken_image_outlined)),
    );
    final cached = computer.loraSampleSync(
      profile,
      sample,
      thumbnail: thumbnail,
    );
    if (cached != null) return image(cached);
    return FutureBuilder<Uint8List>(
      key: ValueKey((
        computer.pairingTarget,
        profile.resourceId,
        profile.resourceVersion,
        profile.version,
        sample.id,
        thumbnail,
      )),
      future: computer.loraSample(profile, sample, thumbnail: thumbnail),
      builder: (context, result) {
        if (result.data case final data?) return image(data);
        return Center(
          child: Icon(
            result.hasError
                ? Icons.broken_image_outlined
                : Icons.image_outlined,
          ),
        );
      },
    );
  }
}

class _SampleAttribution extends ConsumerWidget {
  const _SampleAttribution(this.attribution);

  final LoraSampleAttribution? attribution;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    final origin = attribution;
    if (origin == null) return Text(l.loraSample_manualSource);
    final pc = ref.watch(localGenerationProvider);
    final models = {
      for (final resource in pc.registry) resource.id: resource.name,
    };
    return Text(
      [
        l.loraSample_generatedSource,
        pc.canvasChoices[origin.modelId] ?? origin.modelId,
        if (origin.loras.length > 1) l.loraSample_combinations,
        for (final entry in origin.loras)
          '${models[entry.resourceId] ?? entry.id} · ${entry.model}${entry.clip == null ? '' : ' / ${entry.clip}'}',
      ].join(' · '),
    );
  }
}
