import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../core/constants/storage_keys.dart';
import '../../../../core/platform/platform_capabilities.dart';
import '../../../settings/shortcuts/default_shortcuts.dart';
import '../../../../core/utils/app_background_return.dart';
import '../../../../core/utils/app_logger.dart';
import '../../../../core/utils/file_explorer_utils.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../core/utils/permission_utils.dart';
import '../../data/models/gallery/gallery_category.dart';
import '../../data/repositories/gallery_folder_repository.dart';
import '../../../../shared/adaptive/adaptive_presenter.dart';
import '../../../../shared/adaptive/window_size_class.dart';
import '../../../../shared/themes/creation_theme.dart';
import '../../../prompt/schemes/prompt_scheme_sheet.dart';
import '../../providers/collection_provider.dart';
import '../../providers/gallery_album_provider.dart';
import '../../providers/gallery_category_provider.dart';
import '../../providers/gallery_scan_progress_provider.dart';
import '../../providers/local_gallery_provider.dart';
import '../../../../shared/providers/selection_mode_provider.dart';
import '../../../../shared/services/library_sidebar_move_service.dart';
import '../../../generation/utils/asset_protection_guard.dart';
import '../../utils/image_date_grouping.dart' show ImageDateGroup;
import '../../../../shared/widgets/common/app_toast.dart';
import '../../../../shared/widgets/common/image_card_action.dart';
import '../../../../shared/widgets/common/themed_confirm_dialog.dart';
import '../../../../shared/widgets/common/themed_input_dialog.dart';
import '../../widgets/gallery_filter_panel.dart';
import '../../../../shared/widgets/grouped_grid_view.dart'
    show GroupedGridViewState;
import 'local_gallery_action_coordinator.dart';
import 'local_gallery_category_panel.dart';

class LocalGalleryScreenController extends ChangeNotifier {
  LocalGalleryScreenController({
    required WidgetRef ref,
    required BuildContext Function() context,
    required bool Function() mounted,
    required this.groupedGridViewKey,
    required LocalGalleryActionCoordinator actions,
  }) : _ref = ref,
       _context = context,
       _mounted = mounted,
       _actions = actions {
    shortcuts = {
      ShortcutIds.previousPage: goToPreviousPage,
      ShortcutIds.nextPage: goToNextPage,
      ShortcutIds.refreshGallery: refreshGallery,
      ShortcutIds.focusSearch: focusSearch,
      ShortcutIds.enterSelectionMode: enterSelectionMode,
      ShortcutIds.openFilterPanel: () => showGalleryFilterPanel(_context()),
      ShortcutIds.clearFilter: clearFilters,
      ShortcutIds.toggleCategoryPanel: toggleCategoryPanel,
      ShortcutIds.jumpToDate: jumpToDate,
      if (PlatformCapabilities.current.supportsOpenFolder)
        ShortcutIds.openFolder: openGalleryFolder,
    };
  }

  static const Duration _refreshDebounce = Duration(milliseconds: 500);
  static const Duration _minimumRefreshInterval = Duration(seconds: 30);

  final WidgetRef _ref;
  final BuildContext Function() _context;
  final bool Function() _mounted;
  final LocalGalleryActionCoordinator _actions;
  final GlobalKey<GroupedGridViewState> groupedGridViewKey;

  late final Map<String, VoidCallback> shortcuts;
  final FocusNode searchFocusNode = FocusNode(debugLabel: 'LocalGallerySearch');

  AppBackgroundReturnListener? _backgroundReturnListener;
  Timer? _refreshDebounceTimer;
  Completer<void>? _refreshCompleter;
  DateTime? _lastRefreshTime;
  bool _refreshAfterScan = false;
  bool _needsOpeningSync = true;
  bool _showCategoryPanel = true;
  bool _isPackingImages = false;

  bool get showCategoryPanel => _showCategoryPanel;
  bool get isPackingImages => _isPackingImages;

  void start() {
    _ref.listenManual(galleryScanProgressProvider.select((s) => s.isScanning), (
      _,
      scanning,
    ) {
      if (!scanning && _refreshAfterScan) {
        _refreshAfterScan = false;
        unawaited(_autoRefreshNow(afterScan: true));
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _checkPermissionsAndScan();
      if (!_mounted()) return;
      // 扫描中的首屏由结束通知接手，避免扫描在防抖期间完成而漏掉刷新。
      if (_ref.read(galleryScanProgressProvider).isScanning) {
        _refreshAfterScan = true;
      } else {
        unawaited(autoRefresh());
      }
      await _showFirstTimeTip();
    });
    _backgroundReturnListener = AppBackgroundReturnListener(
      onReturn: () {
        Future<void>.delayed(const Duration(milliseconds: 500), () async {
          if (!_mounted()) return;
          try {
            await autoRefresh();
          } catch (error, stackTrace) {
            AppLogger.e(
              'Auto refresh on resume failed',
              error,
              stackTrace,
              'LocalGalleryScreen',
            );
          }
        });
      },
    );
  }

  @override
  void dispose() {
    _refreshDebounceTimer?.cancel();
    if (_refreshCompleter case final completer? when !completer.isCompleted) {
      completer.complete();
    }
    _backgroundReturnListener?.dispose();
    searchFocusNode.dispose();
    super.dispose();
  }

  void goToPreviousPage() {
    _ref.read(localGalleryNotifierProvider.notifier).loadPreviousPage();
  }

  void goToNextPage() {
    _ref.read(localGalleryNotifierProvider.notifier).loadNextPage();
  }

  /// 刷新图片，并让文件夹列表与磁盘同步（工具栏刷新按钮与快捷键共用）
  Future<void> refreshGallery({bool scan = true}) async {
    await _ref.read(localGalleryNotifierProvider.notifier).refresh(scan: scan);
    await _syncCategories();
  }

  Future<void> _syncCategories() async {
    if (!_mounted()) return;
    _needsOpeningSync = false;
    // 分类提供者在树锁内等待初始加载，whenLoaded 本身还会触发一次启动同步。
    await _ref
        .read(galleryCategoryNotifierProvider.notifier)
        .syncWithFileSystem();
  }

  void focusSearch() => searchFocusNode.requestFocus();

  void enterSelectionMode() {
    _ref.read(localGallerySelectionNotifierProvider.notifier).enter();
  }

  void clearFilters() {
    _ref.read(localGalleryNotifierProvider.notifier).clearFiltersWithinScope();
  }

  Future<void> runPacking(Future<void> Function() action) async {
    if (_isPackingImages) {
      AppToast.info(
        _context(),
        _context().l10n.localGallery_packAlreadyInProgress,
      );
      return;
    }
    _isPackingImages = true;
    notifyListeners();
    try {
      await action();
    } finally {
      if (_isPackingImages) {
        _isPackingImages = false;
        notifyListeners();
      }
    }
  }

  Future<void> autoRefresh() {
    _refreshDebounceTimer?.cancel();
    final completer = _refreshCompleter ??= Completer<void>();
    _refreshDebounceTimer = Timer(_refreshDebounce, () {
      _refreshDebounceTimer = null;
      if (identical(_refreshCompleter, completer)) {
        _refreshCompleter = null;
      }
      completer.complete(_autoRefreshNow());
    });
    return completer.future;
  }

  Future<void> _autoRefreshNow({bool afterScan = false}) async {
    if (!_mounted() ||
        GoRouter.of(_context()).routeInformationProvider.value.uri.path !=
            '/local-gallery') {
      return;
    }
    if (_ref.read(galleryScanProgressProvider).isScanning) {
      _refreshAfterScan = true;
      return;
    }
    final now = DateTime.now();
    final last =
        _lastRefreshTime ??
        _ref.read(localGalleryNotifierProvider.notifier).lastSynchronizedAt;
    if (!afterScan &&
        last != null &&
        now.difference(last) < _minimumRefreshInterval) {
      // 图片刚初始化时仍要同步打开页面后的文件夹变动。
      if (_needsOpeningSync) await _syncCategories();
      return;
    }
    _lastRefreshTime = now;
    await refreshGallery(scan: false);
  }

  Future<void> showCategoryPanelSheet() {
    final context = _context();
    final theme = CreationTheme.of(context);
    final colors = theme.colorScheme;
    if (context.adaptiveWindow.isExpandedOrWider) {
      return AdaptivePresenter.showPanel<void>(
        context: context,
        title:
            '${context.l10n.localGallery_albumSectionTitle} · ${context.l10n.localGallery_folderSectionTitle}',
        initialChildSize: 0.82,
        minChildSize: 0.45,
        maxChildSize: 0.96,
        builder: (sheetContext, scrollController) => Theme(
          data: theme,
          child: Consumer(
            builder: (context, sheetRef, _) => buildCategoryPanel(
              galleryState: sheetRef.watch(localGalleryNotifierProvider),
              categoryState: sheetRef.watch(galleryCategoryNotifierProvider),
              albumState: sheetRef.watch(galleryAlbumNotifierProvider),
              modal: true,
              scrollController: scrollController,
              afterSelection: () => Navigator.of(sheetContext).maybePop(),
            ),
          ),
        ),
      );
    }
    return showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: schemePanelColor(colors),
      barrierColor: colors.scrim.withValues(alpha: 0.45),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetContext) => Theme(
        data: theme,
        child: DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.82,
          minChildSize: 0.45,
          maxChildSize: 0.96,
          snap: true,
          snapSizes: const [0.82, 0.96],
          builder: (context, scrollController) => Consumer(
            builder: (context, sheetRef, _) {
              final galleryState = sheetRef.watch(localGalleryNotifierProvider);
              final categoryState = sheetRef.watch(
                galleryCategoryNotifierProvider,
              );
              final albumState = sheetRef.watch(galleryAlbumNotifierProvider);
              final hasActiveScope =
                  albumState.selectedAlbumId != null ||
                  categoryState.selectedCategoryId != null;
              return SafeArea(
                top: false,
                child: Column(
                  children: [
                    _CategorySheetHeader(
                      title:
                          '${context.l10n.localGallery_albumSectionTitle} · ${context.l10n.localGallery_folderSectionTitle}',
                      onResetScope: hasActiveScope
                          ? () {
                              unawaited(handleCategorySelected(null));
                              Navigator.of(sheetContext).maybePop();
                            }
                          : null,
                      onClose: () => Navigator.of(sheetContext).maybePop(),
                    ),
                    Expanded(
                      child: buildCategoryPanel(
                        galleryState: galleryState,
                        categoryState: categoryState,
                        albumState: albumState,
                        modal: true,
                        scrollController: scrollController,
                        afterSelection: () =>
                            Navigator.of(sheetContext).maybePop(),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget buildCategoryPanel({
    required LocalGalleryState galleryState,
    required GalleryCategoryState categoryState,
    required GalleryAlbumState albumState,
    bool modal = false,
    ScrollController? scrollController,
    VoidCallback? afterSelection,
  }) {
    return LocalGalleryCategoryPanel(
      galleryState: galleryState,
      categoryState: categoryState,
      albumState: albumState,
      favoriteCount: _ref
          .read(localGalleryNotifierProvider.notifier)
          .getTotalFavoriteCount(),
      modal: modal,
      scrollController: scrollController,
      afterSelection: afterSelection,
      onCreateCategory: () => unawaited(createCategory()),
      onCategorySelected: (id) => unawaited(handleCategorySelected(id)),
      onCategoryRename: (id, name) => _ref
          .read(galleryCategoryNotifierProvider.notifier)
          .renameCategory(id, name),
      onCategoryDelete: handleCategoryDelete,
      onAddSubCategory: handleAddSubCategory,
      onCategoryMove: (id, parentId) => _ref
          .read(galleryCategoryNotifierProvider.notifier)
          .moveCategory(id, parentId),
      onCategoryMoveToSlot: (id, targetId, slot) => _ref
          .read(librarySidebarMoveServiceProvider)
          .moveFolder(id, targetId, slot),
      onImagesDrop: handleImagesDrop,
      onCreateAlbum: (parentId) => createAlbum(parentId),
      onAlbumSelected: (id) => unawaited(handleAlbumSelected(id)),
      onAlbumRename: (id, newName) => _ref
          .read(galleryAlbumNotifierProvider.notifier)
          .renameAlbum(id, newName),
      onAlbumDeleteRequest: handleAlbumDelete,
      onAddAlbumRequest: (parentId) => createAlbum(parentId),
      onAlbumMove: (id, parentId) => _ref
          .read(galleryAlbumNotifierProvider.notifier)
          .moveAlbum(id, parentId),
      onAlbumMoveToSlot: (id, targetId, slot) => _ref
          .read(librarySidebarMoveServiceProvider)
          .moveAlbum(id, targetId, slot),
      onImagesDropToAlbum: handleImagesDropToAlbum,
      onImagesFavoriteDrop: handleImagesFavoriteDrop,
    );
  }

  Future<void> createAlbum(String? parentId) async {
    final context = _context();
    final name = await ThemedInputDialog.show(
      context: context,
      title: parentId == null
          ? context.l10n.localGallery_createAlbumTitle
          : context.l10n.localGallery_createSubAlbumTitle,
      hintText: context.l10n.localGallery_createAlbumHint,
      confirmText: context.l10n.common_create,
      cancelText: context.l10n.common_cancel,
    );
    if (name == null || name.trim().isEmpty || !_mounted()) return;
    await _ref
        .read(galleryAlbumNotifierProvider.notifier)
        .createAlbum(name, parentId: parentId);
  }

  Future<void> handleAlbumSelected(String? id) async {
    await _ref.read(galleryAlbumNotifierProvider.notifier).selectAlbum(id);
  }

  Future<void> handleAlbumDelete(String albumId) async {
    final context = _context();
    final confirmed = await ThemedConfirmDialog.show(
      context: context,
      title: context.l10n.localGallery_deleteAlbumTitle,
      content: context.l10n.localGallery_deleteAlbumContent,
      confirmText: context.l10n.common_delete,
      cancelText: context.l10n.common_cancel,
      type: ThemedConfirmDialogType.danger,
      icon: Icons.delete_outline,
    );
    if (!confirmed || !_mounted()) return;
    await _ref.read(galleryAlbumNotifierProvider.notifier).deleteAlbum(albumId);
  }

  Future<void> handleImagesDropToAlbum(
    List<String> imagePaths,
    String albumId,
  ) async {
    final albums = _ref.read(galleryAlbumNotifierProvider.notifier);
    final owner = _ref.read(localGalleryNotifierProvider.notifier);
    final service = await owner.getService();
    final images = await service.getRecordsByPaths(imagePaths);
    if (images.length != imagePaths.toSet().length) {
      throw StateError('Some dropped gallery images are unavailable');
    }
    final added = await albums.addImagesByPaths(albumId, imagePaths);
    if (!_mounted()) return;
    AppToast.info(
      _context(),
      added > 0
          ? _context().l10n.localGallery_addedToAlbum
          : _context().l10n.localGallery_albumAddFailed,
    );
  }

  void toggleCategoryPanel() {
    final context = _context();
    final availableWidth =
        context.size?.width ?? MediaQuery.sizeOf(context).width;
    if (availableWidth < 1000) {
      unawaited(showCategoryPanelSheet());
      return;
    }
    _showCategoryPanel = !_showCategoryPanel;
    notifyListeners();
  }

  Future<void> createCategory() async {
    final context = _context();
    final name = await ThemedInputDialog.show(
      context: context,
      title: context.l10n.localGallery_createCategoryTitle,
      hintText: context.l10n.localGallery_createCategoryHint,
      confirmText: context.l10n.localGallery_createCategoryConfirm,
      cancelText: context.l10n.common_cancel,
    );
    if (name != null && name.isNotEmpty) {
      await _ref
          .read(galleryCategoryNotifierProvider.notifier)
          .createCategory(name, parentId: null);
    }
  }

  Future<void> handleCategorySelected(String? id, {bool? hasGeneration}) async {
    final gallery = _ref.read(localGalleryNotifierProvider.notifier);

    // 分类、收藏与相簿必须同时清理状态和真实过滤条件，避免空相簿
    // 留下不可见的 albumId，导致“全部图片”仍显示空结果。
    await _ref.read(galleryAlbumNotifierProvider.notifier).selectAlbum(null);
    if (!_mounted()) return;

    _ref.read(galleryCategoryNotifierProvider.notifier).selectCategory(id);
    final categoryState = _ref.read(galleryCategoryNotifierProvider);
    final category = id != null ? categoryState.categories.findById(id) : null;
    if (id == 'favorites') {
      await gallery.setSelectedCategory(null, null);
      await gallery.setShowFavoritesOnly(true);
    } else if (id != null && category != null) {
      await gallery.setShowFavoritesOnly(false);
      await gallery.setSelectedCategory(id, category.folderPath);
    } else {
      await gallery.setShowFavoritesOnly(false);
      await gallery.setSelectedCategory(
        null,
        null,
        hasGeneration: hasGeneration,
      );
    }
  }

  Future<void> handleCategoryDelete(String id) async {
    final context = _context();
    final confirmed = await ThemedConfirmDialog.show(
      context: context,
      title: context.l10n.common_confirmDelete,
      content: context.l10n.localGallery_categoryDeleteContent,
      confirmText: context.l10n.common_delete,
      cancelText: context.l10n.common_cancel,
      type: ThemedConfirmDialogType.danger,
      icon: Icons.delete_outline,
    );
    if (!confirmed || !_mounted()) return;
    final protected = await AssetProtectionGuard.confirmDangerousAction(
      context: _context(),
      ref: _ref,
      title: _context().l10n.localGallery_protectedDeleteCategoryTitle,
      content: _context().l10n.localGallery_protectedDeleteCategoryContent,
      confirmText: _context().l10n.localGallery_confirmDelete,
      icon: Icons.delete_outline,
    );
    if (!protected || !_mounted()) return;
    await _ref
        .read(galleryCategoryNotifierProvider.notifier)
        .deleteCategory(id, deleteFolder: false);
  }

  Future<void> handleAddSubCategory(String? parentId) async {
    final context = _context();
    final name = await ThemedInputDialog.show(
      context: context,
      title: parentId == null
          ? context.l10n.localGallery_createCategoryTitle
          : context.l10n.localGallery_createSubCategoryTitle,
      hintText: context.l10n.localGallery_createCategoryHint,
      confirmText: context.l10n.localGallery_createCategoryConfirm,
      cancelText: context.l10n.common_cancel,
    );
    if (name != null && name.isNotEmpty) {
      await _ref
          .read(galleryCategoryNotifierProvider.notifier)
          .createCategory(name, parentId: parentId);
    }
  }

  Future<void> handleImagesDrop(List<String> imagePaths, String? categoryId) =>
      _actions.moveImagesToCategory(imagePaths, categoryId);

  Future<void> handleImagesFavoriteDrop(List<String> imagePaths) async {
    final owner = _ref.read(localGalleryNotifierProvider.notifier);
    final service = await owner.getService();
    final images = await service.getRecordsByPaths(imagePaths);
    if (images.length != imagePaths.toSet().length) {
      throw StateError('Some dropped gallery images are unavailable');
    }
    final result = await ImageCardBatchResult.execute(images, (image) async {
      if (image.isFavorite) return;
      if (!await owner.toggleFavorite(image.path)) {
        throw StateError('Unable to favorite image: ${image.path}');
      }
    });
    result.requireComplete();
  }

  Future<void> openGalleryFolder() async {
    if (!PlatformCapabilities.current.supportsOpenFolder) return;
    try {
      final rootPath = await GalleryFolderRepository.instance.getRootPath();
      if (rootPath == null || rootPath.isEmpty) {
        if (_mounted()) {
          AppToast.info(
            _context(),
            _context().l10n.localGallery_saveDirectoryNotSet,
          );
        }
        return;
      }
      if (!await Directory(rootPath).exists()) {
        if (_mounted()) {
          AppToast.info(
            _context(),
            _context().l10n.localGallery_folderNotFound,
          );
        }
        return;
      }
      await FileExplorerUtils.openDirectory(rootPath);
    } catch (error) {
      if (_mounted()) {
        AppToast.error(
          _context(),
          _context().l10n.localGallery_openFolderFailed('$error'),
        );
      }
    }
  }

  Future<void> jumpToDate() async {
    final context = _context();
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: now,
      firstDate: DateTime(2020),
      lastDate: now,
      builder: (pickerContext, child) => Theme(
        data: Theme.of(pickerContext).copyWith(
          dialogTheme: DialogThemeData(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
        ),
        child: child!,
      ),
    );
    if (picked == null || !_mounted()) return;
    final notifier = _ref.read(localGalleryNotifierProvider.notifier);
    if (!_ref.read(localGalleryNotifierProvider).isGroupedView) {
      await notifier.setGroupedView(true);
    }
    await Future<void>.delayed(const Duration(milliseconds: 300));
    if (!_mounted()) return;

    final today = DateTime(now.year, now.month, now.day);
    final selectedDate = DateTime(picked.year, picked.month, picked.day);
    final daysDiff = today.difference(selectedDate).inDays;
    final targetGroup = daysDiff == 0
        ? ImageDateGroup.today
        : daysDiff == 1
        ? ImageDateGroup.yesterday
        : daysDiff < today.weekday
        ? ImageDateGroup.thisWeek
        : ImageDateGroup.earlier;
    groupedGridViewKey.currentState?.scrollToGroup(targetGroup);
    if (_mounted()) {
      final month = picked.month.toString().padLeft(2, '0');
      AppToast.info(
        _context(),
        _context().l10n.localGallery_jumpedToMonth(picked.year, month),
      );
    }
  }

  Future<void> _checkPermissionsAndScan() async {
    final hasPermission = await PermissionUtils.checkGalleryPermission();
    if (!hasPermission) {
      final granted = await PermissionUtils.requestGalleryPermission();
      if (!granted && _mounted()) {
        unawaited(_showPermissionDeniedDialog());
        return;
      }
    }
    if (!_mounted()) return;
    await _ref.read(localGalleryNotifierProvider.notifier).initialize();
    await _ref.read(collectionNotifierProvider.notifier).initialize();
    _showFirstTimeIndexTipIfNeeded();
  }

  void _showFirstTimeIndexTipIfNeeded() {
    final imageCount = _ref
        .read(localGalleryNotifierProvider)
        .firstTimeIndexCount;
    if (imageCount == null || !_mounted()) return;
    Future<void>.delayed(const Duration(milliseconds: 500), () {
      if (_mounted()) {
        AppToast.info(
          _context(),
          _context().l10n.localGallery_firstIndexHint(imageCount),
        );
      }
    });
  }

  Future<void> _showPermissionDeniedDialog() async {
    final context = _context();
    final confirmed = await ThemedConfirmDialog.show(
      context: context,
      title: context.l10n.localGallery_permissionRequiredTitle,
      content: context.l10n.localGallery_permissionRequiredContent,
      confirmText: context.l10n.localGallery_openSettings,
      cancelText: context.l10n.common_cancel,
      type: ThemedConfirmDialogType.warning,
      icon: Icons.folder_off_outlined,
    );
    if (confirmed) PermissionUtils.openAppSettings();
  }

  Future<void> _showFirstTimeTip() async {
    final prefs = await SharedPreferences.getInstance();
    final hasSeenTip =
        prefs.getBool(StorageKeys.hasSeenLocalGalleryTip) ?? false;
    if (hasSeenTip || !_mounted()) return;
    await prefs.setBool(StorageKeys.hasSeenLocalGalleryTip, true);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    if (!_mounted()) return;
    await ThemedConfirmDialog.showInfo(
      context: _context(),
      title: _context().l10n.localGallery_firstTimeTipTitle,
      content: _context().l10n.localGallery_firstTimeTipContent,
      confirmText: _context().l10n.localGallery_gotIt,
      icon: Icons.lightbulb_outline,
    );
  }
}

class _CategorySheetHeader extends StatelessWidget {
  const _CategorySheetHeader({
    required this.title,
    required this.onClose,
    this.onResetScope,
  });

  final String title;
  final VoidCallback onClose;
  final VoidCallback? onResetScope;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 10, bottom: 6),
          child: Container(
            width: 35,
            height: 4,
            decoration: BoxDecoration(
              color: colors.onSurfaceVariant.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 2, 8, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: colors.onSurface,
                  ),
                ),
              ),
              if (onResetScope != null)
                TextButton(
                  key: const ValueKey('local-gallery-sheet-reset-all'),
                  onPressed: onResetScope,
                  style: TextButton.styleFrom(
                    foregroundColor: colors.primary,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    minimumSize: const Size(0, 36),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(
                    context.l10n.showroom_all,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              IconButton(
                tooltip: context.l10n.common_close,
                onPressed: onClose,
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
        ),
        Divider(
          height: 1,
          thickness: 0.7,
          color: colors.onSurface.withValues(alpha: 0.10),
        ),
      ],
    );
  }
}
