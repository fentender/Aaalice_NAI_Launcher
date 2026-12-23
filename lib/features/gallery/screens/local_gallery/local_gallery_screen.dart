import '../../../../shared/widgets/common/image_card_action.dart';
import '../../../../shared/widgets/common/image_card_batch_scope.dart';
import '../../../../shared/selection/card_selection_scope.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import '../../../../core/constants/storage_keys.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../cache/local_gallery_thumbnail_provider.dart';
import '../../../../core/platform/platform_capabilities.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../data/models/gallery/gallery_album.dart';
import '../../data/models/gallery/gallery_category.dart';
import '../../providers/bulk_operation_provider.dart';
import '../../providers/gallery_album_provider.dart';
import '../../providers/gallery_category_provider.dart';
import '../../providers/local_gallery_provider.dart';
import '../../../../shared/providers/selection_mode_provider.dart';
import '../../../../shared/widgets/app_branch_visibility.dart';
import '../../../../shared/widgets/common/app_toast.dart';
import '../../../../shared/widgets/common/pagination_bar.dart';
import '../../widgets/gallery/gallery_content_view.dart';
import '../../widgets/gallery/gallery_sidebar.dart';
import '../../widgets/gallery/gallery_state_views.dart';
import '../../widgets/gallery/local_gallery_toolbar.dart';
import '../../../../shared/widgets/grouped_grid_view.dart'
    show GroupedGridViewState;
import 'local_gallery_action_coordinator.dart';
import 'local_gallery_screen_controller.dart';
import 'local_gallery_shortcuts.dart';
import 'local_gallery_view_model.dart';

/// Stable shell for the local gallery route.
class LocalGalleryScreen extends ConsumerStatefulWidget {
  const LocalGalleryScreen({super.key});

  @override
  ConsumerState<LocalGalleryScreen> createState() => _LocalGalleryScreenState();
}

class _LocalGalleryScreenState extends ConsumerState<LocalGalleryScreen> {
  final GlobalKey<GroupedGridViewState> _groupedGridViewKey =
      GlobalKey<GroupedGridViewState>();
  late final LocalGalleryActionCoordinator _actions;
  late final LocalGalleryScreenController _controller;
  bool? _branchVisible;
  int? _columns;
  final _pointers = <int, Offset>{};
  double _pinchSpan = 0;

  void _trackGrid(PointerEvent event, int columns) {
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      _pointers.remove(event.pointer);
      _pinchSpan = 0;
      return;
    }
    _pointers[event.pointer] = event.position;
    if (_pointers.length != 2) return;
    final span = (_pointers.values.first - _pointers.values.last).distance;
    if (_pinchSpan == 0) {
      _pinchSpan = span;
    } else if ((span - _pinchSpan).abs() >= 44) {
      setState(
        () => _columns = (columns + (span < _pinchSpan ? 1 : -1)).clamp(1, 8),
      );
      _pinchSpan = span;
    }
  }

  @override
  void initState() {
    super.initState();
    _actions = LocalGalleryActionCoordinator(
      ref: ref,
      context: () => context,
      mounted: () => mounted,
    );
    _controller = LocalGalleryScreenController(
      ref: ref,
      context: () => context,
      mounted: () => mounted,
      groupedGridViewKey: _groupedGridViewKey,
      actions: _actions,
    )..start();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = AppBranchVisibility.of(context);
    if (_branchVisible == visible) return;
    _branchVisible = visible;
    LocalGalleryThumbnailProvider.setGalleryVisible(visible);
  }

  @override
  void dispose() {
    LocalGalleryThumbnailProvider.setGalleryVisible(false);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final galleryState = ref.watch(localGalleryNotifierProvider);
    ref.listen(localGalleryNotifierProvider.select((s) => s.filterCriteria), (
      _,
      _,
    ) {
      ref.read(localGallerySelectionNotifierProvider.notifier).exit();
    });
    final bulkOperation = ref.watch(bulkOperationNotifierProvider);
    final categoryState = ref.watch(galleryCategoryNotifierProvider);
    final isSelectionMode = ref.watch(
      localGallerySelectionNotifierProvider.select((value) => value.isActive),
    );
    ref.listen(galleryCategoryNotifierProvider.select((value) => value.error), (
      previous,
      error,
    ) {
      if (error == null) return;
      AppToast.error(context, error.localized(context.l10n));
      ref.read(galleryCategoryNotifierProvider.notifier).clearError();
    });

    final selection = ref.watch(localGallerySelectionNotifierProvider);
    final albumId = ref.watch(
      galleryAlbumNotifierProvider.select((s) => s.selectedAlbumId),
    );
    return ImageCardBatchScope(
      targetIds: selection.selectedIds,
      actions: _buildBatchActions(selection.selectedIds, albumId),
      child: CardSelectionScope(
        selection: ref.watch(localGallerySelectionNotifierProvider),
        commands: ref.read(localGallerySelectionNotifierProvider.notifier),
        orderedIds:
            (galleryState.isGroupedView
                    ? galleryState.groupedImages
                    : galleryState.currentImages)
                .map((e) => e.path)
                .toList(),
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) => PopScope<void>(
            canPop: !isSelectionMode,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop && isSelectionMode) {
                ref.read(localGallerySelectionNotifierProvider.notifier).exit();
              }
            },
            child: LocalGalleryShortcuts(
              shortcuts: _controller.shortcuts,
              canUndo: bulkOperation.canUndo,
              canRedo: bulkOperation.canRedo,
              onUndo: _actions.undo,
              onRedo: _actions.redo,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final viewModel = LocalGalleryViewModel.fromStates(
                    gallery: galleryState,
                    bulkOperation: bulkOperation,
                    categories: categoryState,
                    isSelectionMode: isSelectionMode,
                    categoryPanelRequested: _controller.showCategoryPanel,
                    isPackingImages: _controller.isPackingImages,
                    maxWidth: constraints.maxWidth,
                    requestedColumns: _columns,
                  );
                  void track(PointerEvent e) =>
                      _trackGrid(e, viewModel.columns);
                  return Listener(
                    onPointerDown: track,
                    onPointerMove: track,
                    onPointerUp: track,
                    onPointerCancel: track,
                    child: _LocalGalleryShell(
                      viewModel: viewModel,
                      controller: _controller,
                      actions: _actions,
                      groupedGridViewKey: _groupedGridViewKey,
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<ImageCardAction> _buildBatchActions(Set<String> ids, String? albumId) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return [
      ImageCardAction(
        id: ImageCardActionId.classify,
        supportsBatch: true,
        icon: Icons.drive_file_move_outline,
        label: l10n.localGallery_moveSelected,
        invoke: () => _actions.moveSelectedToCategory(ids),
        iconColor: theme.colorScheme.secondary,
      ),
      ImageCardAction(
        id: ImageCardActionId.export,
        isLoading: _controller.isPackingImages,
        supportsBatch: true,
        icon: Icons.archive_outlined,
        label: l10n.localGallery_packSelected,
        invoke: () =>
            _controller.runPacking(() => _actions.packSelectedImages(ids)),
        iconColor: theme.colorScheme.tertiary,
      ),
      ImageCardAction(
        id: ImageCardActionId.edit,
        supportsBatch: true,
        icon: Icons.edit_outlined,
        label: l10n.localGallery_editMetadata,
        invoke: () => _actions.editSelectedMetadata(ids),
        iconColor: theme.colorScheme.primary,
      ),
      ImageCardAction(
        id: ImageCardActionId.addToAlbum,
        supportsBatch: true,
        icon: Icons.playlist_add,
        label: l10n.localGallery_addToAlbum,
        invoke: () => _actions.addSelectedToAlbum(ids),
        iconColor: theme.colorScheme.secondary,
      ),
      if (albumId != null && albumId != 'favorites')
        ImageCardAction(
          id: ImageCardActionId.removeFromAlbum,
          supportsBatch: true,
          icon: Icons.playlist_remove,
          label: l10n.localGallery_removeFromAlbum,
          invoke: () => _actions.removeSelectedFromAlbum(ids, albumId),
          iconColor: theme.colorScheme.secondary,
        ),
      ImageCardAction(
        id: ImageCardActionId.delete,
        supportsBatch: true,
        icon: Icons.delete_outline,
        label: l10n.common_delete,
        invoke: () => _actions.deleteSelectedImages(ids),
        iconColor: theme.colorScheme.error,
        isDanger: true,
      ),
    ];
  }
}

class _LocalGalleryShell extends ConsumerWidget {
  const _LocalGalleryShell({
    required this.viewModel,
    required this.controller,
    required this.actions,
    required this.groupedGridViewKey,
  });

  final LocalGalleryViewModel viewModel;
  final LocalGalleryScreenController controller;
  final LocalGalleryActionCoordinator actions;
  final GlobalKey<GroupedGridViewState> groupedGridViewKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final gallery = viewModel.gallery;
    return Scaffold(
      body: GalleryCollectionWorkspace(
        sidebarWidthKey: StorageKeys.localGallerySidebarWidth,
        toolbar: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildToolbar(context, ref),
            if (!viewModel.isSelectionMode) _filters(context, ref),
          ],
        ),
        sidebar: viewModel.showPersistentCategories
            ? controller.buildCategoryPanel(
                galleryState: gallery,
                categoryState: viewModel.categories,
                albumState: ref.watch(galleryAlbumNotifierProvider),
              )
            : null,
        body: _buildBody(context, ref),
        footer:
            !gallery.isGroupedView &&
                !gallery.isIndexing &&
                gallery.currentImages.isNotEmpty &&
                gallery.totalPages > 0
            ? PaginationBar(
                currentPage: gallery.currentPage,
                totalPages: gallery.totalPages,
                totalItems: gallery.filteredCount,
                itemsPerPage: gallery.pageSize,
                onPageChanged: (page) => ref
                    .read(localGalleryNotifierProvider.notifier)
                    .loadPage(page),
                onItemsPerPageChanged: (size) => ref
                    .read(localGalleryNotifierProvider.notifier)
                    .setPageSize(size),
                showItemsPerPage: true,
                showTotalInfo: viewModel.contentWidth >= 600,
                compact: viewModel.contentWidth < 680,
                tonalCard: true,
              )
            : null,
      ),
    );
  }

  Widget _filters(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    final criteria = viewModel.gallery.filterCriteria;
    final allSelected =
        criteria.categoryId == null &&
        criteria.albumId == null &&
        !criteria.showFavoritesOnly;
    final scopeSelected =
        criteria.albumId != null || criteria.categoryId != null;
    final selectedAlbumName = criteria.albumId == null
        ? null
        : ref
              .watch(galleryAlbumNotifierProvider)
              .albums
              .findById(criteria.albumId!)
              ?.name;
    final selectedFolderName = criteria.categoryId == null
        ? null
        : viewModel.categories.categories
              .findById(criteria.categoryId!)
              ?.displayName;
    final scopeLabel =
        selectedAlbumName ??
        selectedFolderName ??
        l.localGallery_albumSectionTitle;
    final colors = Theme.of(context).colorScheme;

    Widget chip({
      required Key key,
      required Widget label,
      required bool selected,
      required VoidCallback onSelected,
    }) => FilterChip(
      key: key,
      label: label,
      selected: selected,
      onSelected: (_) => onSelected(),
      showCheckmark: false,
      elevation: 0,
      pressElevation: 0,
      shape: const StadiumBorder(),
      backgroundColor: colors.surfaceContainer,
      selectedColor: colors.primary.withValues(alpha: .14),
      side: selected
          ? BorderSide(color: colors.primary.withValues(alpha: .50))
          : BorderSide.none,
      labelStyle: TextStyle(
        fontSize: 13,
        fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
        color: selected ? colors.primary : colors.onSurfaceVariant,
      ),
      labelPadding: const EdgeInsets.symmetric(horizontal: 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: const VisualDensity(horizontal: 0, vertical: -1),
    );

    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
        child: Row(
          spacing: 8,
          children: [
            chip(
              key: const ValueKey('local-gallery-filter-all'),
              label: Text(l.showroom_all),
              selected: allSelected,
              onSelected: () => controller.handleCategorySelected(null),
            ),
            chip(
              key: const ValueKey('local-gallery-filter-favorites'),
              label: Text(l.common_favorite),
              selected: criteria.showFavoritesOnly,
              onSelected: () => controller.handleCategorySelected('favorites'),
            ),
            chip(
              key: const ValueKey('local-gallery-filter-scope'),
              label: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 140),
                    child: Text(
                      scopeLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(
                    Icons.expand_more_rounded,
                    size: 16,
                    color: scopeSelected
                        ? colors.primary
                        : colors.onSurfaceVariant,
                  ),
                ],
              ),
              selected: scopeSelected,
              onSelected: controller.showCategoryPanelSheet,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildToolbar(BuildContext context, WidgetRef ref) {
    final bulk = viewModel.bulkOperation;
    return LocalGalleryToolbar(
      showPageTitle: false,
      searchFocusNode: controller.searchFocusNode,
      onRefresh: controller.refreshGallery,
      onEnterSelectionMode: () =>
          ref.read(localGallerySelectionNotifierProvider.notifier).enter(),
      canUndo: bulk.canUndo,
      canRedo: bulk.canRedo,
      onUndo: bulk.canUndo ? actions.undo : null,
      onRedo: bulk.canRedo ? actions.redo : null,
      groupedGridViewKey: groupedGridViewKey,
      showCategoryPanel: viewModel.showPersistentCategories,
      onToggleCategoryPanel: viewModel.usePersistentCategories
          ? controller.toggleCategoryPanel
          : () => unawaited(controller.showCategoryPanelSheet()),
      onOpenFolder: PlatformCapabilities.current.supportsOpenFolder
          ? controller.openGalleryFolder
          : null,
    );
  }

  Widget _buildBody(BuildContext context, WidgetRef ref) {
    final gallery = viewModel.gallery;
    final error = gallery.error;
    if (error != null || (!gallery.isGroupedView && gallery.pageNeedsRetry)) {
      return GalleryErrorView(
        error: error?.localized(context.l10n),
        onRetry: () {
          final notifier = ref.read(localGalleryNotifierProvider.notifier);
          if (!gallery.isGroupedView &&
              (error == null ||
                  (error.code == LocalGalleryErrorCode.databaseFailed &&
                      gallery.isInitialized))) {
            notifier.loadPage(gallery.currentPage);
          } else {
            notifier.refresh();
          }
        },
      );
    }
    final images = gallery.isGroupedView
        ? gallery.groupedImages
        : gallery.currentImages;
    final loading = gallery.isGroupedView
        ? gallery.isGroupedLoading
        : gallery.isLoading;
    if (loading && images.isEmpty) {
      return const GalleryLoadingView();
    }
    if (images.isEmpty) {
      if (gallery.filterCriteria.hasClearableFilters) {
        return const GalleryNoResultsView();
      }
      if (gallery.filterCriteria.hasBrowsingScope) {
        return GalleryEmptyView(
          title: context.l10n.localGallery_emptyScopeTitle,
          subtitle: '',
        );
      }
      return const GalleryEmptyView();
    }

    return LocalGalleryContentView(
      columns: viewModel.columns,
      itemWidth: viewModel.itemWidth,
      groupedGridViewKey: groupedGridViewKey,
      onDelete: actions.confirmDeleteImage,
      onSendAction: (record, action, {onSent}) => actions.routeImageAction(
        LocalGalleryImageAction(record: record, action: action),
        onSent: onSent,
      ),
      onContextMenu: actions.showImageContextMenu,
      inAlbum: ref.watch(
        galleryAlbumNotifierProvider.select((s) => s.isInRegularAlbum),
      ),
    );
  }
}
