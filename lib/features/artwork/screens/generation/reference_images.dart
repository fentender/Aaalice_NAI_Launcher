import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/themes/core/layered_surface_style.dart';
import '../../../../shared/themes/creation_theme.dart';
import '../../../../shared/themes/theme_extension.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../shared/utils/single_line_text_width.dart';
import '../../../../shared/widgets/common/card_action_buttons.dart';
import '../../../../shared/widgets/common/image_viewport_surface.dart';
import '../../../generation/screens/generation/widgets/creation_controls.dart';
import '../../creation_material.dart';
import 'material_picker.dart';

/// 单底图工作流再次点选即替换。多选面板在同一份临时列表上计数，取消时不回填。
Future<List<Uint8List>?> pickReferences(
  WidgetRef ref, {
  required int limit,
  required List<Uint8List> current,
  required bool Function() stillCurrent,
}) async {
  final selected = await pickCreationMaterials(
    ref.context,
    limit: limit,
    initial: limit == 1 ? const [] : current.map(CreationMaterial.new).toList(),
  );
  if (selected == null || !stillCurrent()) return null;
  final additions = selected
      .where((item) => !current.contains(item.bytes))
      .toList();
  if (!await rememberSelection(ref, additions) || !stillCurrent()) return null;
  return [for (final item in selected) item.bytes];
}

class SourceImageButton extends StatelessWidget {
  const SourceImageButton({
    super.key,
    required this.count,
    required this.onPressed,
  });
  final int count;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => CreationShortcut(
    label: [context.l10n.img2img_sourceImage, if (count > 0) count].join(' '),
    icon: const Icon(Icons.image_outlined, size: 18),
    onPressed: onPressed,
  );
}

class ReferenceStrip extends StatelessWidget {
  const ReferenceStrip({
    super.key,
    required this.images,
    required this.onRemove,
    required this.onReplace,
    this.startIndex = 0,
    this.sourceSize,
  });
  final List<Uint8List> images;
  // 分行编辑时共享整个列表的编号。回调仍按当前 images 的局部下标取图。
  final int startIndex;
  final (int, int)? sourceSize;
  final ValueChanged<int> onRemove;
  final ValueChanged<int> onReplace;

  Future<void> preview(BuildContext context, int index) async {
    final l = context.l10n;
    final colors = CreationTheme.of(context).colorScheme;
    final replace = await showDialog<bool>(
      context: context,
      builder: (ctx) => Dialog.fullscreen(
        backgroundColor: colors.surface,
        child: SafeArea(
          child: Column(
            children: [
              Row(
                children: [
                  CloseButton(color: colors.onSurface),
                  Expanded(
                    child: Text(
                      l.creation_imageNumber(startIndex + index + 1),
                      style: TextStyle(color: colors.onSurface),
                    ),
                  ),
                  Flexible(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: () => Navigator.pop(ctx, true),
                        icon: const Icon(Icons.swap_horiz),
                        label: Text(l.common_replace),
                        style: TextButton.styleFrom(
                          foregroundColor: colors.onSurface,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              Expanded(
                child: ImageViewportSurface(
                  child: InteractiveViewer(
                    child: Center(
                      child: Image.memory(
                        images[index],
                        fit: BoxFit.contain,
                        errorBuilder: _unreadable,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (replace == true && context.mounted) onReplace(index);
  }

  @override
  Widget build(BuildContext context) {
    if (images.isEmpty) return const SizedBox.shrink();
    if (images.length == 1) {
      return _SingleReference(
        image: images.single,
        index: startIndex,
        sourceSize: sourceSize,
        onPreview: () => preview(context, 0),
        onRemove: () => onRemove(0),
      );
    }
    final l = context.l10n;
    final theme = Theme.of(context);
    return SizedBox(
      height: 72,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        itemCount: images.length,
        itemExtent: 92,
        itemBuilder: (_, index) => Stack(
          children: [
            // 透明边距容纳移除按钮的触控区，缩略图中心始终可预览。
            Positioned.fill(
              top: 8,
              right: 8,
              child: TextButton(
                key: ValueKey('reference-preview-${startIndex + index}'),
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  backgroundColor: ImageViewportSurface.background,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(
                      theme.appTheme.cardRadius,
                    ),
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                onPressed: () => preview(context, index),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Image.memory(
                      images[index],
                      cacheWidth: 288,
                      fit: BoxFit.cover,
                      errorBuilder: _unreadable,
                    ),
                    Positioned(
                      bottom: 0,
                      left: 0,
                      right: 0,
                      child: Container(
                        constraints: const BoxConstraints(maxHeight: 28),
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        color: ImageOverlayControlStyle.toolbarSurface,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            l.creation_imageNumber(startIndex + index + 1),
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: ImageOverlayControlStyle.foreground,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Positioned(
              top: 0,
              right: 0,
              child: IconButton(
                key: ValueKey('reference-remove-${startIndex + index}'),
                tooltip: l.img2img_removeImage,
                style: ImageOverlayControlStyle.iconButton(context, extent: 24)
                    .copyWith(
                      visualDensity: VisualDensity.standard,
                      tapTargetSize: MaterialTapTargetSize.padded,
                    ),
                onPressed: () => onRemove(index),
                icon: const Icon(Icons.close, size: 16),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Widget _unreadable(BuildContext context, Object error, StackTrace? stack) =>
    Icon(
      Icons.broken_image_outlined,
      color: ImageViewportSurface.mutedForeground,
      semanticLabel: context.l10n.imagePicker_fileDataUnavailable,
    );

class _SingleReference extends StatelessWidget {
  const _SingleReference({
    required this.image,
    required this.index,
    required this.sourceSize,
    required this.onPreview,
    required this.onRemove,
  });

  final Uint8List image;
  final int index;
  final (int, int)? sourceSize;
  final VoidCallback onPreview;
  final VoidCallback onRemove;

  static const _thumbnailWidth = 69.0;
  static const _thumbnailHeight = 43.0;
  static const _inset = 6.0;
  static const _gap = 5.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: content);

  Widget content(BuildContext context, BoxConstraints box) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final sizeStyle = theme.textTheme.bodySmall!.copyWith(
      color: colors.onSurfaceVariant,
      letterSpacing: 0,
      height: 1.2,
    );
    final size = sourceSize;
    final dimensions = size == null ? null : '${size.$1} × ${size.$2}';
    const margin = 4.0;
    const controls =
        2 * margin +
        _thumbnailWidth +
        2 * _inset +
        _gap +
        kMinInteractiveDimension;
    // 大字时把尺寸移到整行，保持数字完整和两个操作的命中范围。
    final separate =
        dimensions != null &&
        singleLineTextWidth(context, dimensions, sizeStyle) >
            box.maxWidth - controls;
    final title = Text(
      context.l10n.creation_imageNumber(index + 1),
      style: theme.textTheme.titleSmall!.copyWith(
        color: colors.onSurface,
        fontWeight: FontWeight.w600,
        height: separate ? 1.1 : 1.2,
      ),
    );
    final row = Row(
      children: [
        thumbnail(context, compact: separate),
        const SizedBox(width: _gap),
        Expanded(
          child: dimensions == null || separate
              ? title
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    title,
                    const SizedBox(height: 3),
                    Text(dimensions, style: sizeStyle),
                  ],
                ),
        ),
        IconButton(
          key: ValueKey('reference-remove-$index'),
          tooltip: context.l10n.img2img_removeImage,
          style: IconButton.styleFrom(
            minimumSize: const Size.square(kMinInteractiveDimension),
            visualDensity: VisualDensity.standard,
            foregroundColor: colors.onSurfaceVariant,
          ),
          onPressed: onRemove,
          icon: const Icon(Icons.close, size: 20),
        ),
      ],
    );
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: margin,
        vertical: separate ? 0 : margin,
      ),
      child: Material(
        color: sectionSurfaceColor(colors),
        borderRadius: BorderRadius.circular(10),
        child: separate
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  row,
                  Text(
                    dimensions,
                    style: sizeStyle.copyWith(height: 1.05),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 2),
                ],
              )
            : row,
      ),
    );
  }

  Widget thumbnail(BuildContext context, {required bool compact}) => InkWell(
    key: ValueKey('reference-preview-$index'),
    onTap: onPreview,
    borderRadius: BorderRadius.circular(10),
    child: Padding(
      padding: EdgeInsets.symmetric(
        horizontal: _inset,
        vertical: compact
            ? (kMinInteractiveDimension - _thumbnailHeight) / 2
            : _inset,
      ),
      child: SizedBox(
        width: _thumbnailWidth,
        height: _thumbnailHeight,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(_inset),
          child: Image.memory(
            image,
            cacheWidth: 288,
            fit: BoxFit.cover,
            semanticLabel: context.l10n.shortcut_action_fullscreen_preview,
            errorBuilder: _unreadable,
          ),
        ),
      ),
    ),
  );
}
