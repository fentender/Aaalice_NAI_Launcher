import 'package:flutter/material.dart';
import '../../../../design_system/page_top_bar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../design_system/components/image_viewport_surface.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../../library/presentation/generation_save_service.dart';
import '../../../prompt/schemes/prompt_scheme_sheet.dart';
import '../../../../infrastructure/platform/platform_capabilities.dart';
import '../../artwork_repository.dart';
import '../../creation_store.dart';
import 'artwork_viewport.dart';
import '../../../../app/composition/creation_feedback.dart';
import 'result_comparison.dart';

class VersionBrowser extends ConsumerStatefulWidget {
  const VersionBrowser({super.key, required this.work, required this.project});
  final StudioWork work;
  final Creation? project;

  @override
  ConsumerState<VersionBrowser> createState() => _VersionBrowserState();
}

class _VersionBrowserState extends ConsumerState<VersionBrowser> {
  late var parents = widget.project?.parents ?? {widget.work.image.id: null};
  List<String> get ids => parents.keys.toList();
  late String selected = widget.work.image.id;
  bool branch = false;
  bool deleting = false;
  final cache = <String, Future<GeneratedImage?>>{};

  Future<GeneratedImage?> load(String id) => cache.putIfAbsent(id, () async {
    if (id == widget.work.image.id) return widget.work.image;
    try {
      return await ref.read(artworkRepositoryProvider).store.image(id);
    } on FormatException {
      return null;
    }
  });

  Iterable<String> get visible sync* {
    if (!branch) {
      yield* ids.reversed;
      return;
    }
    String? id = widget.work.image.id;
    final visited = <String>{};
    while (id != null && visited.add(id)) {
      yield id;
      id = parents[id];
    }
  }

  Future<void> removeVersion(GeneratedImage image) async {
    final project = widget.project!;
    final id = image.id;
    setState(() => deleting = true);
    try {
      if (!await confirmCreationAction(
            context,
            '${context.l10n.common_confirmDelete} · ${title(image)}',
          ) ||
          !mounted) {
        return;
      }
      final store = ref.read(artworkRepositoryProvider).store;
      Creation? updated;
      final saved = await saveCreation(context, () async {
        updated = await store.removeVersion(id, project.token);
      });
      if (!mounted || !saved || updated == null) return;
      final remaining = updated!;
      if (id == widget.work.image.id) {
        Navigator.pop(context, remaining.current);
        return;
      }
      setState(() {
        parents = remaining.parents;
        if (selected == id) selected = widget.work.image.id;
        cache.remove(id);
      });
    } finally {
      if (mounted) setState(() => deleting = false);
    }
  }

  String title(GeneratedImage image) {
    final l = context.l10n;
    if (image.id == ids.first) return l.editor_original;
    final receipt = image.computerReceipt;
    final canvas = receipt?.canvas;
    final instruction = receipt?.inputs[canvas?.bindings['prompt']];
    return switch (canvas?.operation) {
      'upscale' => l.workspace_upscale,
      'inpaint' =>
        instruction is String && instruction.isNotEmpty
            ? '${l.editor_toolGroupInpaint} · $instruction'
            : l.img2img_inpaint,
      _ =>
        instruction is String && instruction.isNotEmpty
            ? instruction
            : 'V${ids.indexOf(image.id) + 1}',
    };
  }

  Widget row(String id) {
    final parent = parents[id];
    return FutureBuilder<GeneratedImage?>(
      future: load(id),
      builder: (context, snapshot) {
        final image = snapshot.data;
        if (image == null) {
          return ListTile(
            title: Text(
              snapshot.connectionState == ConnectionState.done
                  ? context.l10n.creation_originalMissing
                  : '…',
            ),
          );
        }
        final colors = Theme.of(context).colorScheme;
        final time = TimeOfDay.fromDateTime(image.createdAt.toLocal());
        return ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
          horizontalTitleGap: 10,
          selectedColor: colors.onSurface,
          selectedTileColor: colors.surfaceContainerHigh,
          leading: SizedBox(
            width: 52,
            height: 52,
            child: Image.memory(
              image.bytes,
              cacheWidth: 144,
              fit: BoxFit.cover,
            ),
          ),
          selected: selected == id,
          title: Text(
            title(image),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Wrap(
            spacing: 8,
            children: [
              Text('${image.width}×${image.height}'),
              if (parent != null)
                Text(
                  '${context.l10n.studio_parent} V${ids.indexOf(parent) + 1}',
                ),
            ],
          ),
          trailing: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (selected == id)
                Icon(Icons.check, size: 19, color: colors.primary),
              Text(
                time.format(context),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
          onTap: () => setState(() => selected = id),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final versions = visible.toList();
    final name = widget.project?.name ?? '';
    final parent = parents[selected];
    final other =
        parent ??
        (selected == widget.work.image.id ? null : widget.work.image.id);
    return Scaffold(
      appBar: PageTopBar.withTitle(
        context: context,
        centerTitle: true,
        title: PageTitle(name.isEmpty ? l.creation_versions : name),
        actions: [
          PopupMenuButton<void>(
            icon: const Icon(Icons.more_horiz),
            itemBuilder: (_) => [
              PopupMenuItem(
                onTap: () => setState(() => selected = widget.work.image.id),
                child: Text(l.workspace_current),
              ),
            ],
          ),
        ],
      ),
      body: SafeArea(
        child: FutureBuilder<GeneratedImage?>(
          key: ValueKey(selected),
          future: load(selected),
          builder: (context, snapshot) {
            final image = snapshot.data;
            return Column(
              children: [
                Expanded(
                  flex: 4,
                  child: image == null
                      ? const ColoredBox(
                          color: ImageViewportSurface.background,
                          child: SizedBox.expand(),
                        )
                      : ArtworkViewport(image),
                ),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SegmentedButton<bool>(
                    showSelectedIcon: false,
                    segments: [
                      ButtonSegment(
                        value: false,
                        label: Text(l.workspace_allVersions),
                      ),
                      ButtonSegment(
                        value: true,
                        label: Text(l.workspace_branch),
                      ),
                    ],
                    selected: {branch},
                    onSelectionChanged: (choice) => setState(() {
                      branch = choice.single;
                      if (!visible.contains(selected)) {
                        selected = widget.work.image.id;
                      }
                    }),
                  ),
                ),
                Expanded(
                  flex: 6,
                  child: ListView.builder(
                    key: ValueKey(branch),
                    itemCount: versions.length,
                    itemBuilder: (_, i) => row(versions[i]),
                  ),
                ),
                Wrap(
                  alignment: WrapAlignment.spaceEvenly,
                  children: [
                    if (image != null &&
                        widget.project != null &&
                        image.id != widget.project!.id)
                      TextButton(
                        onPressed: deleting ? null : () => removeVersion(image),
                        child: Text(l.common_delete),
                      ),
                    if (PlatformCapabilities.current.isMobile &&
                        image != null &&
                        (image.metadata?.hasData == true ||
                            image.computerReceipt != null))
                      TextButton(
                        onPressed: () => saveResultAsScheme(
                          context,
                          image,
                          batch: ref
                              .read(imageGenerationNotifierProvider)
                              .batchFor(image),
                          name: name,
                        ),
                        child: Text(l.scheme_save),
                      ),
                    TextButton(
                      onPressed: other == null || image == null
                          ? null
                          : () async {
                              final original = await load(other);
                              if (!context.mounted) return;
                              if (original == null) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(l.creation_originalMissing),
                                  ),
                                );
                                return;
                              }
                              await compareResult(context, original, image);
                            },
                      child: Text(l.workspace_compare),
                    ),
                    TextButton(
                      onPressed: image == null
                          ? null
                          : () => GenerationSaveService.saveImages(
                              context,
                              ref,
                              [image],
                            ),
                      child: Text(l.creation_saveImage),
                    ),
                    FilledButton(
                      onPressed: image == null
                          ? null
                          : () => Navigator.pop(context, selected),
                      child: Text(l.common_edit),
                    ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
