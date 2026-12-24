import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../../design_system/components/local_menu_anchor.dart';
import '../../../mosaic/mosaic_derivative_registry.dart';
import '../../../../../infrastructure/storage/local_storage_service.dart';
import '../../../../../shared/utils/localization_extension.dart';
import '../../../../settings/watermark/watermark_derivative_registry.dart';
import '../../../data/models/gallery/local_image_record.dart';
import '../../../providers/local_gallery_provider.dart';
import '../../../../settings/providers/mosaic_settings_provider.dart';
import '../../../../settings/providers/watermark_settings_provider.dart';
import '../../image_card/animated_favorite_button.dart';
import '../../image_card/card_action_buttons.dart';
import '../../../../../design_system/components/menu_action_label.dart';
import '../image_detail_data.dart';

/// 顶部控制栏
///
/// 显示关闭按钮、图片索引信息和操作按钮
class DetailTopBar extends StatelessWidget {
  final int currentIndex;
  final bool summaryBelow;
  final int totalImages;
  final ImageDetailData currentImage;
  final VoidCallback onClose;
  final VoidCallback? onDelete;
  final VoidCallback? onShowMetadata;
  final VoidCallback? onReuseMetadata;
  final VoidCallback? onFavoriteToggle;
  final VoidCallback? onSave;
  final VoidCallback? onSaveAs;
  final VoidCallback? onCopyImage;
  final VoidCallback? onShare;
  final VoidCallback? onWatermark;
  final VoidCallback? onMosaic;
  final VoidCallback? onSendToImg2Img;
  final VoidCallback? onSendToReversePrompt;
  final VoidCallback? onAddToAlbum;

  /// 缩放是否已锁定；为 null 的回调表示不提供锁定缩放
  final bool zoomLocked;
  final VoidCallback? onToggleZoomLock;

  const DetailTopBar({
    super.key,
    required this.currentIndex,
    this.summaryBelow = false,
    required this.totalImages,
    required this.currentImage,
    required this.onClose,
    this.onDelete,
    this.onShowMetadata,
    this.onReuseMetadata,
    this.onFavoriteToggle,
    this.onSave,
    this.onSaveAs,
    this.onCopyImage,
    this.onShare,
    this.onWatermark,
    this.onMosaic,
    this.onSendToImg2Img,
    this.onSendToReversePrompt,
    this.onAddToAlbum,
    this.zoomLocked = false,
    this.onToggleZoomLock,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final metadata = currentImage.metadata;

    return Container(
      padding: EdgeInsets.only(
        top: MediaQuery.of(context).padding.top + 8,
        left: 16,
        right: 16,
        bottom: 8,
      ),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.black.withValues(alpha: 0.7), Colors.transparent],
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          children: [
            if (summaryBelow)
              BackButton(color: Colors.white, onPressed: onClose)
            else
              IconButton(
                icon: const Icon(Icons.close, color: Colors.white),
                onPressed: onClose,
                tooltip: l10n.common_close,
              ),

            const SizedBox(width: 16),

            // 图片信息
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${currentIndex + 1} / $totalImages',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (!summaryBelow && metadata?.model != null)
                    Text(
                      metadata!.model!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.7),
                        fontSize: 12,
                      ),
                    ),
                ],
              ),
            ),

            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth),
              child: _DetailTopBarActions(
                currentImage: currentImage,
                hasMetadata: metadata != null,
                onDelete: onDelete,
                onShowMetadata: summaryBelow ? null : onShowMetadata,
                onReuseMetadata: onReuseMetadata,
                onFavoriteToggle: summaryBelow ? null : onFavoriteToggle,
                onSave: onSave,
                onSaveAs: onSaveAs,
                onCopyImage: onCopyImage,
                onShare: summaryBelow ? null : onShare,
                onWatermark: onWatermark,
                onMosaic: onMosaic,
                onSendToImg2Img: onSendToImg2Img,
                onSendToReversePrompt: onSendToReversePrompt,
                onAddToAlbum: summaryBelow ? null : onAddToAlbum,
                zoomLocked: zoomLocked,
                onToggleZoomLock: onToggleZoomLock,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DetailTopBarActions extends ConsumerWidget {
  const _DetailTopBarActions({
    required this.currentImage,
    required this.hasMetadata,
    this.onDelete,
    this.onShowMetadata,
    this.onReuseMetadata,
    this.onFavoriteToggle,
    this.onSave,
    this.onSaveAs,
    this.onCopyImage,
    this.onShare,
    this.onWatermark,
    this.onMosaic,
    this.onSendToImg2Img,
    this.onSendToReversePrompt,
    this.onAddToAlbum,
    this.zoomLocked = false,
    this.onToggleZoomLock,
  });

  final ImageDetailData currentImage;
  final bool hasMetadata;
  final VoidCallback? onDelete;
  final VoidCallback? onShowMetadata;
  final VoidCallback? onReuseMetadata;
  final VoidCallback? onFavoriteToggle;
  final VoidCallback? onSave;
  final VoidCallback? onSaveAs;
  final VoidCallback? onCopyImage;
  final VoidCallback? onShare;
  final VoidCallback? onWatermark;
  final VoidCallback? onMosaic;
  final VoidCallback? onSendToImg2Img;
  final VoidCallback? onSendToReversePrompt;
  final VoidCallback? onAddToAlbum;
  final bool zoomLocked;
  final VoidCallback? onToggleZoomLock;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final textScaler = MediaQuery.textScalerOf(context);
        final compact =
            constraints.maxWidth < 720 || textScaler.scale(1) >= 1.3;
        final veryCompact =
            constraints.maxWidth < 420 || textScaler.scale(1) >= 2;
        return _buildActions(context, ref, compact, veryCompact);
      },
    );
  }

  Widget _buildActions(
    BuildContext context,
    WidgetRef ref,
    bool compact,
    bool veryCompact,
  ) {
    final l10n = context.l10n;
    final watermarkEnabled = ref.watch(
      watermarkSettingsProvider.select((state) => state.configuration.enabled),
    );
    final isWatermarkDerivative =
        watermarkEnabled &&
        currentImage is LocalImageDetailData &&
        WatermarkDerivativeRegistry(
          ref.read(localStorageServiceProvider),
        ).isDerivative(currentImage.identifier);
    final watermarkLabel = isWatermarkDerivative
        ? l10n.watermark_actionRegenerate
        : l10n.watermark_actionCreate;
    final mosaicEnabled = ref.watch(
      mosaicSettingsProvider.select((state) => state.configuration.enabled),
    );
    final isMosaicDerivative =
        mosaicEnabled &&
        currentImage is LocalImageDetailData &&
        MosaicDerivativeRegistry(
          ref.read(localStorageServiceProvider),
        ).isDerivative(currentImage.identifier);
    final mosaicLabel = isMosaicDerivative
        ? l10n.mosaic_actionRegenerate
        : l10n.mosaic_actionCreate;
    final favorite = currentImage.showFavoriteButton && onFavoriteToggle != null
        ? _buildFavorite(ref)
        : null;
    final canSaveAs = currentImage.showSaveAsButton && onSaveAs != null;

    if (compact) {
      final overflowActions = <Widget>[
        if (veryCompact && currentImage.showSaveButton && onSave != null)
          MenuItemButton(
            onPressed: onSave,
            leadingIcon: const Icon(Icons.save_alt),
            child: Text(l10n.common_save),
          ),
        if (canSaveAs)
          MenuItemButton(
            onPressed: onSaveAs,
            leadingIcon: const Icon(Icons.save_as),
            child: Text(l10n.image_saveAs),
          ),
        if (veryCompact && onShare != null)
          MenuItemButton(
            onPressed: onShare,
            leadingIcon: const Icon(Icons.share_rounded),
            child: Text(l10n.common_share),
          ),
        if (veryCompact && favorite != null)
          MenuItemButton(
            onPressed: onFavoriteToggle,
            leadingIcon: Icon(currentImage.isFavorite ? Icons.favorite : Icons.favorite_border),
            child: Text(currentImage.isFavorite ? l10n.common_unfavorite : l10n.common_favorite),
          ),
        if (hasMetadata && onReuseMetadata != null)
          MenuItemButton(
            onPressed: onReuseMetadata,
            leadingIcon: const Icon(Icons.input),
            child: Text(l10n.shortcut_action_reuse_params),
          ),
        if (onSendToImg2Img != null)
          MenuItemButton(
            onPressed: onSendToImg2Img,
            leadingIcon: const Icon(Icons.image_search),
            child: Text(l10n.detail_sendToImg2Img),
          ),
        if (onSendToReversePrompt != null)
          MenuItemButton(
            onPressed: onSendToReversePrompt,
            leadingIcon: const Icon(Icons.auto_fix_high),
            child: Text(l10n.detail_sendToReversePrompt),
          ),
        if (onCopyImage != null)
          MenuItemButton(
            onPressed: onCopyImage,
            leadingIcon: const Icon(Icons.copy),
            child: Text(l10n.shortcut_action_copy_image),
          ),
        if (onToggleZoomLock != null)
          MenuItemButton(
            onPressed: onToggleZoomLock,
            leadingIcon: Icon(zoomLocked ? Icons.lock : Icons.lock_open),
            child: Text(zoomLocked ? l10n.detail_unlockZoom : l10n.detail_lockZoom),
          ),
        if (onAddToAlbum != null)
          MenuItemButton(
            onPressed: onAddToAlbum,
            leadingIcon: const Icon(Icons.photo_album_outlined),
            child: Text(l10n.localGallery_addToAlbum),
          ),
        if (watermarkEnabled && onWatermark != null)
          MenuItemButton(
            onPressed: onWatermark,
            leadingIcon: const Icon(Icons.branding_watermark_outlined),
            child: Text(watermarkLabel),
          ),
        if (mosaicEnabled && onMosaic != null)
          MenuItemButton(
            onPressed: onMosaic,
            leadingIcon: const Icon(Icons.grid_on_rounded),
            child: Text(mosaicLabel),
          ),
      ];
      if (onDelete != null) {
        overflowActions.addAll([
          if (overflowActions.isNotEmpty) const Divider(),
          MenuItemButton(
            onPressed: onDelete,
            child: MenuActionLabel(
              leading: const Icon(Icons.delete_outline),
              label: l10n.common_delete,
              iconSize: 24,
              destructive: true,
            ),
          ),
        ]);
      }
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!veryCompact && currentImage.showSaveButton && onSave != null)
            IconButton(
              icon: const Icon(Icons.save_alt, color: Colors.white),
              onPressed: onSave,
              tooltip: l10n.common_save,
            ),
          if (!veryCompact && onShare != null)
            IconButton(
              icon: const Icon(Icons.share_rounded, color: Colors.white),
              onPressed: onShare,
              tooltip: l10n.common_share,
            ),
          if (!veryCompact && favorite != null) favorite,
          if (onShowMetadata != null)
            IconButton(
              icon: const Icon(Icons.info_outline, color: Colors.white),
              onPressed: onShowMetadata,
              tooltip: l10n.detail_imageDetails,
            ),
          if (overflowActions.isNotEmpty)
            LocalMenuAnchor.snapshot(
              menuChildren: overflowActions,
              builder: (_, controller, _) => IconButton(
                icon: const Icon(Icons.more_vert, color: Colors.white),
                tooltip: l10n.nav_more,
                onPressed: () =>
                    controller.isOpen ? controller.close() : controller.open(),
              ),
            ),
        ],
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (onToggleZoomLock != null)
          IconButton(
            icon: Icon(
              zoomLocked ? Icons.lock : Icons.lock_open,
              color: zoomLocked
                  ? Theme.of(context).colorScheme.primary
                  : Colors.white,
            ),
            onPressed: onToggleZoomLock,
            tooltip: zoomLocked ? l10n.detail_unlockZoom : l10n.detail_lockZoom,
          ),
        if (currentImage.showSaveButton && onSave != null)
          IconButton(
            icon: const Icon(Icons.save_alt, color: Colors.white),
            onPressed: onSave,
            tooltip: l10n.common_save,
          ),
        if (canSaveAs)
          IconButton(
            icon: const Icon(Icons.save_as, color: Colors.white),
            onPressed: onSaveAs,
            tooltip: l10n.image_saveAs,
          ),
        if (onShare != null)
          IconButton(
            icon: const Icon(Icons.share_rounded, color: Colors.white),
            onPressed: onShare,
            tooltip: l10n.common_share,
          ),
        if (watermarkEnabled && onWatermark != null)
          IconButton(
            icon: const Icon(
              Icons.branding_watermark_outlined,
              color: Colors.white,
            ),
            onPressed: onWatermark,
            tooltip: watermarkLabel,
          ),
        if (mosaicEnabled && onMosaic != null)
          IconButton(
            icon: const Icon(Icons.grid_on_rounded, color: Colors.white),
            onPressed: onMosaic,
            tooltip: mosaicLabel,
          ),
        if (hasMetadata && onReuseMetadata != null)
          IconButton(
            icon: const Icon(Icons.input, color: Colors.white),
            onPressed: onReuseMetadata,
            tooltip: l10n.shortcut_action_reuse_params,
          ),
        if (onSendToImg2Img != null)
          IconButton(
            icon: const Icon(Icons.image_search, color: Colors.white),
            onPressed: onSendToImg2Img,
            tooltip: l10n.detail_sendToImg2Img,
          ),
        if (onSendToReversePrompt != null)
          IconButton(
            icon: const Icon(Icons.auto_fix_high, color: Colors.white),
            onPressed: onSendToReversePrompt,
            tooltip: l10n.detail_sendToReversePrompt,
          ),
        if (onCopyImage != null)
          IconButton(
            icon: const Icon(Icons.copy, color: Colors.white),
            onPressed: onCopyImage,
            tooltip: l10n.shortcut_action_copy_image,
          ),
        if (onAddToAlbum != null)
          IconButton(
            icon: const Icon(Icons.photo_album_outlined, color: Colors.white),
            onPressed: onAddToAlbum,
            tooltip: l10n.localGallery_addToAlbum,
          ),
        if (favorite != null) favorite,
        if (onDelete != null)
          IconButton(
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            icon: Icon(
              Icons.delete_outline,
              color: ImageOverlayControlStyle.errorForeground(
                Theme.of(context).colorScheme,
              ),
            ),
            onPressed: onDelete,
            tooltip: l10n.common_delete,
          ),
      ],
    );
  }

  Widget _buildFavorite(WidgetRef ref) {
    var isFavorite = currentImage.isFavorite;
    if (currentImage.identifier.isNotEmpty &&
        currentImage is LocalImageDetailData) {
      final galleryState = ref.watch(localGalleryNotifierProvider);
      final record = galleryState.currentImages
          .cast<LocalImageRecord?>()
          .firstWhere(
            (image) => image?.path == currentImage.identifier,
            orElse: () => null,
          );
      isFavorite = record?.isFavorite ?? isFavorite;
    }

    return SizedBox.square(
      dimension: 48,
      child: Center(
        child: AnimatedFavoriteButton(
          isFavorite: isFavorite,
          size: 24,
          inactiveColor: Colors.white,
          showBackground: true,
          backgroundColor: Colors.black.withValues(alpha: 0.4),
          onToggle: onFavoriteToggle,
        ),
      ),
    );
  }
}
