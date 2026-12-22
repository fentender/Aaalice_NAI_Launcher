import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_ce/hive_ce.dart' show HiveError;

import '../../../../core/platform/image_file_picker.dart';
import '../../../../shared/adaptive/adaptive_pinned_header_sliver.dart';
import '../../../../shared/adaptive/adaptive_presenter.dart';
import '../../../../shared/themes/core/layered_surface_style.dart';
import '../../../../shared/themes/creation_theme.dart';
import '../../../../shared/themes/theme_extension.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../shared/utils/single_line_text_width.dart';
import '../../../../shared/widgets/common/app_toast.dart';
import '../../../../shared/widgets/common/horizontal_segmented_control.dart';
import '../../../../shared/widgets/common/image_viewport_surface.dart';
import '../../../gallery/cache/local_file_image.dart';
import '../../../gallery/data/models/gallery/gallery_album.dart';
import '../../../gallery/data/models/gallery/local_image_record.dart';
import '../../../gallery/data/services/gallery/gallery_filter_service.dart';
import '../../../gallery/exceptions/gallery_exceptions.dart';
import '../../../gallery/providers/gallery_album_provider.dart';
import '../../../gallery/providers/local_gallery_provider.dart';
import '../../../gallery/widgets/gallery_filter_panel.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../artwork_repository.dart';
import '../../creation_material.dart';
import 'creation_actions.dart';

enum MaterialSource { recent, favorites, library, photos }

Future<bool> rememberSelection(WidgetRef ref, List<CreationMaterial> images) {
  final store = ref.read(artworkRepositoryProvider).store;
  if (!store.enabled || images.isEmpty) return Future.value(true);
  return saveCreation(ref.context, () => store.rememberMaterials(images));
}

Future<List<CreationMaterial>?> pickCreationMaterials(
  BuildContext context, {
  int limit = 1,
  List<CreationMaterial> initial = const [],
  MaterialSource source = MaterialSource.recent,
}) => AdaptivePresenter.showForm<List<CreationMaterial>>(
  context: context,
  showHeader: false,
  expandCompact: true,
  dialogWidth: 480,
  builder: (context, scroll) => Theme(
    data: CreationTheme.of(context),
    child: _MaterialPicker(
      limit: limit,
      initial: initial,
      source: source,
      scroll: scroll,
    ),
  ),
);

class _MaterialPicker extends ConsumerStatefulWidget {
  const _MaterialPicker({
    required this.limit,
    required this.initial,
    required this.source,
    required this.scroll,
  }) : assert(limit > 0 && initial.length <= limit);
  final int limit;
  bool get multiple => limit > 1;
  final List<CreationMaterial> initial;
  final MaterialSource source;
  final ScrollController scroll;

  @override
  ConsumerState<_MaterialPicker> createState() => _MaterialPickerState();
}

class _MaterialPickerState extends ConsumerState<_MaterialPicker> {
  late MaterialSource source = widget.source;
  late List<CreationMaterial> selected = List.of(widget.initial);
  final photos = <CreationMaterial>[];
  final search = TextEditingController();
  final activeTab = GlobalKey();
  (double, TextScaler, Locale)? tabLayout;
  Timer? debounce;
  String? album;
  FilterCriteria filters = const FilterCriteria();
  final records = <LocalImageRecord>[];
  List<MaterialCandidate> recent = const [];
  bool reading = false;
  bool loading = false;
  bool more = false;
  Object? failure;
  int page = 0;
  int request = 0;

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final layout = (
      MediaQuery.sizeOf(context).width,
      MediaQuery.textScalerOf(context),
      Localizations.localeOf(context),
    );
    if (layout != tabLayout) {
      tabLayout = layout;
      revealTab();
    }
  }

  // 首次进入、文字缩放和切栏后，只调整横向标签栏的位置。
  void revealTab() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final tab = activeTab.currentContext;
      if (tab == null) return;
      final scroll = Scrollable.of(tab, axis: Axis.horizontal);
      scroll.position.ensureVisible(tab.findRenderObject()!, alignment: 0.5);
    });
  }

  @override
  void dispose() {
    debounce?.cancel();
    search.dispose();
    super.dispose();
  }

  void refresh() {
    debounce?.cancel();
    if (widget.scroll.hasClients) widget.scroll.jumpTo(0);
    records.clear();
    page = 0;
    more = false;
    load();
  }

  Future<void> load() async {
    final ticket = ++request;
    final criteria = switch (source) {
      MaterialSource.library => filters.copyWith(
        albumId: album,
        searchQuery: search.text.trim(),
      ),
      MaterialSource.favorites => const FilterCriteria(showFavoritesOnly: true),
      _ => const FilterCriteria(),
    };
    setState(() {
      loading = true;
      failure = null;
    });
    try {
      if (source == MaterialSource.recent) {
        final store = ref.read(artworkRepositoryProvider).store;
        if (store.enabled) {
          final history = ref
              .read(imageGenerationNotifierProvider)
              .mergedPanelImages;
          final entries = await store.recentMaterials(history);
          if (!mounted || ticket != request) return;
          recent = entries;
        }
      }
      final service = await ref
          .read(localGalleryNotifierProvider.notifier)
          .getService();
      if (!mounted || ticket != request) return;
      final result = await service.queryPage(
        page: page,
        criteria: criteria,
        includeFilePathMatches: true,
      );
      if (!mounted || ticket != request) return;
      records.addAll(result.records);
      page++;
      more = source != MaterialSource.recent && result.hasMore;
    } on GalleryException catch (e) {
      if (ticket == request) failure = e;
    } on HiveError catch (e) {
      if (ticket == request) failure = e;
    } on FileSystemException catch (e) {
      if (ticket == request) failure = e;
    } finally {
      if (mounted && ticket == request) setState(() => loading = false);
    }
  }

  Future<void> choose(MaterialSource next) async {
    FocusScope.of(context).unfocus();
    if (next == MaterialSource.photos) {
      await read(() async {
        final result = await pickImageFiles(
          allowMultiple: widget.multiple,
          withData: true,
        );
        if (result == null || result.files.isEmpty || !mounted) return;
        final images = <CreationMaterial>[];
        for (final file in result.files) {
          final path = file.path;
          final bytes =
              file.bytes ??
              (path == null ? null : await File(path).readAsBytes());
          if (bytes == null) throw const FormatException('Missing image');
          images.add(await CreationMaterial.read(bytes, path, device: true));
        }
        if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
        if (images.length > 1 && !widget.multiple) {
          limitWarning();
          return;
        }
        if (!widget.multiple) {
          finish(images);
          return;
        }
        final updated = [...selected];
        for (final image in images) {
          if (!updated.any(image.matches)) updated.add(image);
        }
        if (updated.length > widget.limit) {
          limitWarning();
          return;
        }
        debounce?.cancel();
        request++;
        source = next;
        loading = more = false;
        failure = null;
        if (widget.scroll.hasClients) widget.scroll.jumpTo(0);
        for (final image in images) {
          if (!photos.any(image.matches)) photos.add(image);
        }
        selected = updated;
      });
    } else if (source != next) {
      source = next;
      refresh();
    }
    revealTab();
  }

  Future<void> read(Future<void> Function() action) async {
    setState(() => reading = true);
    try {
      await action();
    } on FormatException {
      if (mounted) {
        AppToast.error(context, context.l10n.imagePicker_fileDataUnavailable);
      }
    } on FileSystemException catch (e) {
      if (mounted) {
        AppToast.error(
          context,
          context.l10n.imagePicker_fileSelectionFailed(e.message),
        );
      }
    } on PlatformException catch (e) {
      if (mounted) {
        AppToast.error(
          context,
          context.l10n.imagePicker_fileSelectionFailed(e.message ?? e.code),
        );
      }
    } finally {
      if (mounted) setState(() => reading = false);
    }
  }

  void limitWarning() => AppToast.warning(
    context,
    context.l10n.promptAssistant_maxReferenceImages(widget.limit),
  );

  void finish(List<CreationMaterial> items) => Navigator.pop(context, items);

  void toggle(MaterialCandidate candidate, int index) {
    if (index >= 0) {
      setState(() => selected = [...selected]..removeAt(index));
      return;
    }
    read(() async {
      final image = await candidate.resolve();
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      if (!widget.multiple) {
        finish([image]);
        return;
      }
      final same = selected.indexWhere(image.matches);
      if (same < 0 && selected.length >= widget.limit) {
        limitWarning();
        return;
      }
      selected = same < 0
          ? [...selected, image]
          : ([...selected]..removeAt(same));
    });
  }

  Future<void> filter() async {
    final result = await AdaptivePresenter.showForm<FilterCriteria>(
      context: context,
      title: context.l10n.localGallery_advancedFilters,
      dialogWidth: 460,
      builder: (context, scroll) => Theme(
        data: CreationTheme.of(context),
        child: GalleryFilterPanel(scrollController: scroll, initial: filters),
      ),
    );
    if (mounted && result != null) {
      filters = result;
      refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    final panel = ref.watch(
      imageGenerationNotifierProvider.select((s) => s.panelImages),
    );
    final images = switch (source) {
      MaterialSource.recent => recentMaterials(
        {...panel.mergedPanelImages, ...panel.displayImages},
        records,
        recent,
      ),
      MaterialSource.photos => [
        for (final image in photos)
          MaterialCandidate.memory(image, DateTime.now()),
      ],
      _ => records.map(MaterialCandidate.local).toList(),
    };

    final background = Theme.of(context).scaffoldBackgroundColor;
    return Material(
      color: background,
      child: SafeArea(
        top: false,
        child: CustomScrollView(
          controller: widget.scroll,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            AdaptivePinnedHeaderSliver(
              backgroundColor: background,
              child: LayoutBuilder(
                builder: (context, box) => Column(
                  children: [
                    header(box.maxWidth),
                    tabs(box.maxWidth),
                    if (source == MaterialSource.library) libraryBar(),
                  ],
                ),
              ),
            ),
            grid(images),
            if (loading || failure != null || more || images.isEmpty)
              SliverList.builder(itemCount: 1, itemBuilder: (_, _) => footer()),
          ],
        ),
      ),
    );
  }

  Widget header(double width) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final titleStyle = theme.textTheme.titleMedium!.copyWith(
      color: colors.onSurface,
      fontWeight: FontWeight.w700,
    );
    final labelStyle = theme.textTheme.labelLarge!;
    final confirmStyle = labelStyle.copyWith(fontWeight: FontWeight.w600);
    final count = '${l.common_confirm} (${selected.length})';
    const inset = EdgeInsets.only(left: 14, right: 4);
    final title = Text(
      l.creation_pickMaterial,
      textAlign: TextAlign.center,
      style: titleStyle,
    );
    final cancel = TextButton(
      onPressed: () => Navigator.pop(context),
      style: TextButton.styleFrom(
        foregroundColor: colors.onSurfaceVariant,
        alignment: Alignment.centerLeft,
        padding: inset,
      ),
      child: Text(l.common_cancel),
    );
    final confirm = widget.multiple
        ? TextButton(
            style: TextButton.styleFrom(
              foregroundColor: colors.primary,
              alignment: Alignment.centerRight,
              padding: inset.flipped,
              textStyle: confirmStyle,
            ),
            onPressed: reading || selected.isEmpty && widget.initial.isEmpty
                ? null
                : () => finish(selected),
            child: Text(count, textAlign: TextAlign.end),
          )
        : null;
    final left =
        singleLineTextWidth(context, l.common_cancel, labelStyle) +
        inset.horizontal;
    final right = confirm == null
        ? 0.0
        : singleLineTextWidth(context, count, confirmStyle) + inset.horizontal;
    final side =
        (width -
            singleLineTextWidth(context, l.creation_pickMaterial, titleStyle)) /
        2;
    if (left <= side && right <= side) {
      return Row(
        children: [
          Expanded(
            child: Align(alignment: Alignment.centerLeft, child: cancel),
          ),
          title,
          Expanded(
            child: Align(alignment: Alignment.centerRight, child: confirm),
          ),
        ],
      );
    }
    // 标题独占一行后，两侧操作仍按原顺序排列，长译名各自使用整行。
    return Column(
      children: [
        title,
        if (left + right <= width)
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [cancel, ?confirm],
          )
        else ...[
          Align(alignment: Alignment.centerLeft, child: cancel),
          if (confirm != null)
            Align(alignment: Alignment.centerRight, child: confirm),
        ],
      ],
    );
  }

  Widget tabs(double width) {
    final l = context.l10n;
    final labels = [
      l.studio_recent,
      l.studio_favorite,
      l.creation_library,
      l.agentChat_photoLibrary,
    ];
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    Widget tab(MaterialSource item) {
      final current = item == source;
      return Semantics(
        key: current ? activeTab : null,
        button: true,
        selected: current,
        child: Material(
          color: current ? colors.primaryContainer : colors.surface,
          child: InkWell(
            key: ValueKey('materials-${item.name}'),
            onTap: reading ? null : () => choose(item),
            child: Container(
              alignment: Alignment.center,
              constraints: BoxConstraints(
                minWidth: width / MaterialSource.values.length,
                minHeight: 48,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: current ? colors.primary : colors.outline,
                    width: 2,
                  ),
                ),
              ),
              child: Text(
                labels[item.index],
                softWrap: false,
                style: theme.textTheme.labelLarge?.copyWith(
                  color: current
                      ? colors.onPrimaryContainer
                      : colors.onSurfaceVariant,
                  fontWeight: current ? FontWeight.bold : FontWeight.normal,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return HorizontalSegmentedControl(
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [for (final item in MaterialSource.values) tab(item)],
        ),
      ),
    );
  }

  Widget libraryBar() {
    final l = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final albums = ref.watch(
      galleryAlbumNotifierProvider.select((s) => s.albums),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 6, 0),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: search,
              style: TextStyle(color: colors.onSurface),
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: l.common_search,
                filled: true,
                fillColor: controlSurfaceColor(colors),
              ),
              textInputAction: TextInputAction.search,
              onChanged: (_) {
                debounce?.cancel();
                debounce = Timer(const Duration(milliseconds: 250), refresh);
              },
              onSubmitted: (_) => refresh(),
            ),
          ),
          PopupMenuButton<String>(
            tooltip: l.localGallery_albumSectionTitle,
            icon: Icon(
              Icons.photo_album_outlined,
              color: album == null ? colors.onSurfaceVariant : colors.primary,
            ),
            initialValue: album ?? '',
            itemBuilder: (_) => [
              CheckedPopupMenuItem(
                value: '',
                checked: album == null,
                child: Text(l.localGallery_allImages),
              ),
              for (final item in albums)
                CheckedPopupMenuItem(
                  value: item.id,
                  checked: album == item.id,
                  child: Text(albums.getPathString(item.id)),
                ),
            ],
            onSelected: (id) {
              album = id.isEmpty ? null : id;
              refresh();
            },
          ),
          IconButton(
            tooltip: l.common_filter,
            icon: Icon(
              Icons.tune,
              color: filters.hasMetadataFilters
                  ? colors.primary
                  : colors.onSurfaceVariant,
            ),
            onPressed: filter,
          ),
        ],
      ),
    );
  }

  Widget grid(List<MaterialCandidate> images) => SliverPadding(
    padding: const EdgeInsets.all(14),
    sliver: SliverGrid.builder(
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        crossAxisSpacing: 6,
        mainAxisSpacing: 6,
      ),
      itemCount: images.length,
      itemBuilder: (_, i) => _MaterialTile(
        key: ValueKey('material-${source.name}-$i'),
        candidate: images[i],
        selected: selected,
        onTap: reading ? null : (index) => toggle(images[i], index),
      ),
    ),
  );

  Widget footer() {
    final l = context.l10n;
    if (failure != null) {
      return TextButton.icon(
        onPressed: load,
        icon: const Icon(Icons.refresh),
        label: Text(
          '${l.imagePicker_fileSelectionFailed(failure.toString())} · ${l.common_retry}',
        ),
      );
    }
    if (!loading && !more) {
      return Center(
        child: Text(
          l.localGallery_noImagesFound,
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    if (!loading) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && more && !loading) load();
      });
    }
    return const Center(child: CircularProgressIndicator());
  }
}

class _MaterialTile extends StatefulWidget {
  const _MaterialTile({
    super.key,
    required this.candidate,
    required this.selected,
    required this.onTap,
  });
  final MaterialCandidate candidate;
  final List<CreationMaterial> selected;
  final ValueChanged<int>? onTap;

  @override
  State<_MaterialTile> createState() => _MaterialTileState();
}

class _MaterialTileState extends State<_MaterialTile> {
  int index = -1;
  int request = 0;

  @override
  void initState() {
    super.initState();
    match();
  }

  @override
  void didUpdateWidget(_MaterialTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected ||
        oldWidget.candidate.path != widget.candidate.path ||
        oldWidget.candidate.image != widget.candidate.image) {
      match();
    }
  }

  Future<void> match() async {
    final ticket = ++request;
    final item = widget.candidate;
    index = item.indexIn(widget.selected);
    if (index < 0 &&
        item.image == null &&
        widget.selected.any((e) => e.bytes.length == item.size)) {
      final copy = await item.matchCopy(widget.selected);
      if (mounted && ticket == request) setState(() => index = copy);
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.candidate;
    final image = item.image;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final radius = BorderRadius.circular(theme.appTheme.cardRadius);
    final numberStyle = theme.textTheme.labelLarge!;
    final diameter =
        MediaQuery.textScalerOf(context).scale(numberStyle.fontSize!) + 12;
    return Semantics(
      selected: index >= 0,
      button: true,
      label: context.l10n.creation_imageNumber(index >= 0 ? index + 1 : ''),
      child: ClipRRect(
        borderRadius: radius,
        child: Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: ImageViewportSurface.background),
            Image(
              image: image == null
                  ? LocalFileImage.withCacheSize(item.path!, cacheWidth: 420)
                  : ResizeImage.resizeIfNeeded(
                      420,
                      null,
                      MemoryImage(image.bytes),
                    ),
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => const Icon(
                Icons.broken_image_outlined,
                color: ImageViewportSurface.mutedForeground,
              ),
            ),
            if (index >= 0) ...[
              DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: radius,
                  border: Border.all(color: colors.primary, width: 2),
                ),
              ),
              Positioned(
                top: 6,
                right: 6,
                child: Container(
                  width: diameter,
                  height: diameter,
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: colors.primary,
                    shape: BoxShape.circle,
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '${index + 1}',
                      style: numberStyle.copyWith(
                        color: colors.onPrimary,
                        fontWeight: FontWeight.bold,
                        height: 1,
                      ),
                    ),
                  ),
                ),
              ),
            ],
            Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: widget.onTap == null ? null : () => widget.onTap!(index),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
