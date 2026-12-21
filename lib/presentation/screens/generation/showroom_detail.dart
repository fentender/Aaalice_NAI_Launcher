part of 'model_showroom.dart';

extension _ModelPages on _ShowroomState {
  Future<void> openWorks(String name, List<GeneratedImage> images) async {
    final l = context.l10n;
    final id = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (context) => Scaffold(
          backgroundColor: _black,
          appBar: AppBar(title: Text(l.showroom_mine)),
          body: SafeArea(
            child: CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.all(18),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          style: const TextStyle(
                            fontSize: 20,
                            color: _gold,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          l.showroom_scope,
                          style: const TextStyle(color: _muted),
                        ),
                      ],
                    ),
                  ),
                ),
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  sliver: SliverGrid.builder(
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 210,
                          crossAxisSpacing: 8,
                          mainAxisSpacing: 8,
                        ),
                    itemCount: images.length,
                    itemBuilder: (context, i) => InkWell(
                      onTap: () => Navigator.pop(context, images[i].id),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(14),
                        child: Image.memory(
                          images[i].bytes,
                          cacheWidth: 420,
                          fit: BoxFit.cover,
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
    );
    if (id == null || !mounted) return;
    ref.read(generationPreviewSelectionProvider.notifier).select(id);
    Navigator.pop(context);
  }

  Future<void> openDetails(
    String id,
    String name,
    LocalGenerationController pc,
  ) async {
    final l = context.l10n;
    final info = profile(id);
    final base = family(info);
    final models = workflows(id);
    final examples = samples(id);
    final hasLoader = models.any(
      (m) => m.inputs.any(
        (field) =>
            field['display'] != 'hidden' &&
            RegExp(
              r'(^|_)lora(_|$)',
              caseSensitive: false,
            ).hasMatch(field['id'] as String),
      ),
    );
    final request = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (context) => Scaffold(
          backgroundColor: _black,
          appBar: AppBar(
            backgroundColor: _black,
            title: Text(l.showroom_details),
          ),
          body: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    name,
                    style: const TextStyle(
                      fontSize: 23,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  if (id.isEmpty) ...[
                    const SizedBox(height: 12),
                    Text(l.showroom_cloudInfo),
                  ] else ...[
                    const SizedBox(height: 6),
                    if (base.isNotEmpty)
                      Text(
                        '${l.showroom_family}  $base',
                        style: const TextStyle(
                          color: _gold,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    if (info.isNotEmpty)
                      Text(
                        "${info['style']} · ${info['usage']}",
                        style: const TextStyle(color: _muted),
                      ),
                    if (examples.isNotEmpty) ...[
                      const SizedBox(height: 18),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final s in examples.take(3))
                            Expanded(
                              child: Column(
                                children: [
                                  AspectRatio(
                                    aspectRatio: 0.88,
                                    child: preview(s),
                                  ),
                                  const SizedBox(height: 5),
                                  Text(
                                    label(s['theme'] as String),
                                    style: const TextStyle(color: _gold),
                                  ),
                                  Text(
                                    duration(s['elapsed_ms'] as num?),
                                    style: const TextStyle(
                                      color: _muted,
                                      fontSize: 13,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                      for (final s in examples.skip(3))
                        ListTile(
                          leading: SizedBox.square(
                            dimension: 56,
                            child: preview(s),
                          ),
                          title: Text(evidence(s)),
                        ),
                      const SizedBox(height: 12),
                      Text(
                        l.studio_duration,
                        style: const TextStyle(color: _muted, fontSize: 12),
                      ),
                      if (examples.every((s) => s['load_ms'] == null))
                        Text(
                          '${l.studio_load} · ${l.showroom_noSplit}',
                          style: const TextStyle(color: _muted, fontSize: 12),
                        )
                      else
                        for (final s in examples) Text(evidence(s)),
                    ] else if (!id.startsWith('#'))
                      Padding(
                        padding: const EdgeInsets.only(top: 14),
                        child: Text(l.showroom_noSamples),
                      ),
                    for (final model in models) ...[
                      section(
                        model.canvas == null
                            ? model.name
                            : label(model.canvas!.operation),
                      ),
                      if (model.description.isNotEmpty)
                        Text(
                          info.isEmpty
                              ? model.description
                              : model.description
                                    .split('\n')
                                    .skip(1)
                                    .join('\n'),
                          style: const TextStyle(color: _muted, height: 1.45),
                        ),
                      if (model.canvas?.operation == 'txt2img') defaults(model),
                    ],
                    if (!id.startsWith('#')) ...[
                      section(l.showroom_lora),
                      if (base.isNotEmpty)
                        Text(base, style: const TextStyle(color: _gold)),
                      Text(l.showroom_loraHint),
                      if (!hasLoader)
                        Text(
                          l.showroom_noLoader,
                          style: const TextStyle(color: _muted),
                        ),
                      if (info['evidence'] case final String source)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            '${l.showroom_source} · $source',
                            style: const TextStyle(color: _muted, fontSize: 12),
                          ),
                        ),
                    ],
                  ],
                  const SizedBox(height: 22),
                  StudioButton(
                    finish: StudioFinish.orbit,
                    onPressed: () => Navigator.pop(context, true),
                    child: Text('✦  ${l.studio_ask}'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (request == true && mounted) ask({id: name}, pc);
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
                  color: _panel,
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
