import '../../../../../design_system/components/card_selection_scope.dart';
import 'package:flutter/material.dart';

import '../../../../../design_system/components/image_card_frame.dart';
import '../../../../../design_system/theme/core/layered_surface_style.dart';
import 'package:flutter/services.dart';

import '../../../../../shared/utils/localization_extension.dart';
import '../../../data/models/tag_library/tag_library_entry.dart';
import '../../../../../design_system/layouts/interaction_policy.dart';
import '../../../../../design_system/feedback/app_toast.dart';
import 'library_card_badges.dart';
import '../../../../../design_system/thumbnail_display.dart';
import '../../../widgets/tag_library/tag_library_entry_hover_preview.dart';

import 'tag_library_entry_menu.dart';

/// 词库条目卡片
///
/// 布局：
/// - 正常：名称左对齐，触控和批选操作保留右侧空间
/// - 悬浮：名称隐藏，操作按钮占满空间居中显示
class EntryCard extends StatefulWidget {
  final TagLibraryEntry entry;
  final VoidCallback onTap;
  final VoidCallback onDelete;
  final VoidCallback onToggleFavorite;
  final VoidCallback? onEdit;

  /// 打开「发送到主页」对话框，出现在卡片的更多菜单里。
  final VoidCallback? onSend;
  final VoidCallback? onClassify;

  /// 所属分类名称
  final String? categoryName;

  // ===== 批量选择相关属性 =====
  /// 是否处于选择模式
  final bool isSelectionMode;

  /// 是否被选中
  final bool isSelected;

  /// 切换选择状态回调
  final VoidCallback? onToggleSelection;

  /// 长按进入选择模式；长按交给拖动排序时关闭
  final bool longPressSelects;

  const EntryCard({
    super.key,
    required this.entry,
    required this.onTap,
    required this.onDelete,
    required this.onToggleFavorite,
    this.onEdit,
    this.onSend,
    this.onClassify,
    this.categoryName,
    this.isSelectionMode = false,
    this.isSelected = false,
    this.onToggleSelection,
    this.longPressSelects = true,
  });

  @override
  State<EntryCard> createState() => _EntryCardState();
}

class _EntryCardState extends State<EntryCard> {
  bool _isHovering = false;

  void _onEnter() {
    if (!widget.isSelectionMode) {
      setState(() => _isHovering = true);
    }
  }

  void _onExit() {
    setState(() => _isHovering = false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final entry = widget.entry;
    final isTouch = context.interactionPolicy.shouldExposeTouchAlternatives;
    final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final cardHeight = 80 + (textScale.clamp(1.0, 3.0) - 1) * 12;

    // 构建卡片主体内容（在GestureDetector内）
    final cardBody = GestureDetector(
      onTap: () {
        if (CardSelectionScope.handleTap(context, entry.id)) return;
        (widget.isSelectionMode ? widget.onToggleSelection : widget.onTap)
            ?.call();
      },
      onLongPress: widget.isSelectionMode || !widget.longPressSelects
          ? null
          : () {
              HapticFeedback.mediumImpact();
              widget.onToggleSelection?.call();
            },
      child: Stack(
        fit: StackFit.expand,
        children: [
          _buildBackgroundImage(entry),
          if (entry.hasThumbnail) _buildDarkenOverlay(),
          if (isTouch || widget.isSelectionMode || !_isHovering)
            _buildNameArea(theme, entry),
          if (!isTouch &&
              !widget.isSelectionMode &&
              !_isHovering &&
              entry.isFavorite)
            Positioned(
              top: 8,
              left: 8,
              child: LibraryCardFavoriteBadge(
                semanticLabel: context.l10n.common_favorite,
              ),
            ),
          if (isTouch && !widget.isSelectionMode)
            Positioned(
              top: 16,
              right: 0,
              child: _buildTouchActions(entry),
            ),
          if (widget.isSelectionMode)
            Positioned(
              top: 8,
              right: 8,
              child: _SelectionCheckbox(
                isSelected: widget.isSelected,
                onTap: widget.onToggleSelection,
              ),
            ),
        ],
      ),
    );

    // 外层包装：MouseRegion + 悬浮按钮层
    final cardVisual = MouseRegion(
      onEnter: (_) => _onEnter(),
      onExit: (_) => _onExit(),
      child: ImageCardFrame(
        height: cardHeight,
        radius: 16,
        hovered: _isHovering,
        hoverScaleEnabled: false,
        hoverLift: 2,
        selected: widget.isSelected,
        overlays: [
          if (!isTouch && !widget.isSelectionMode)
            Positioned.fill(
              child: IgnorePointer(
                ignoring: !_isHovering,
                child: Opacity(
                  opacity: _isHovering ? 1 : 0,
                  child: ColoredBox(
                    color: Colors.black.withValues(alpha: 0.5),
                    child: _buildFloatingButtons(theme, entry),
                  ),
                ),
              ),
            ),
        ],
        child: cardBody,
      ),
    );
    final cardContent = TagLibraryEntryHoverPreview(
      entry: entry,
      enabled: !widget.isSelectionMode,
      child: cardVisual,
    );

    return cardContent;
  }

  /// 构建背景图片
  Widget _buildBackgroundImage(TagLibraryEntry entry) {
    if (entry.hasThumbnail && entry.thumbnail != null) {
      return LayoutBuilder(
        builder: (context, constraints) {
          return ThumbnailDisplay(
            imagePath: entry.thumbnail!,
            offsetX: entry.thumbnailOffsetX,
            offsetY: entry.thumbnailOffsetY,
            scale: entry.thumbnailScale,
            width: constraints.maxWidth,
            height: constraints.maxHeight,
            borderRadius: BorderRadius.circular(12),
          );
        },
      );
    }
    return ColoredBox(
      color: controlSurfaceColor(Theme.of(context).colorScheme),
    );
  }

  /// 构建轻微暗化遮罩
  Widget _buildDarkenOverlay() {
    // 标题固定在左侧；只加强文字所在区域，避免为了可读性整体压暗缩略图。
    return const DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [Color(0xA6000000), Color(0x52000000)],
          stops: [0, 0.72],
        ),
      ),
    );
  }

  /// 构建名称显示区域
  Widget _buildNameArea(ThemeData theme, TagLibraryEntry entry) {
    final isTouch = context.interactionPolicy.shouldExposeTouchAlternatives;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        12,
        isTouch || widget.isSelectionMode ? 52 : 16,
        12,
      ),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(
          entry.displayName,
          style: theme.textTheme.bodyLarge?.copyWith(
            color: entry.hasThumbnail
                ? Colors.white
                : theme.colorScheme.onSurface,
            fontWeight: FontWeight.w600,
            fontSize: 20,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.left,
        ),
      ),
    );
  }

  Widget _buildTouchActions(TagLibraryEntry entry) {
    final l10n = context.l10n;
    return Container(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.4),
        borderRadius: const BorderRadius.horizontal(left: Radius.circular(12)),
      ),
      child: TagLibraryEntryMenu(
        favorite: entry.isFavorite,
        onSelect: widget.onToggleSelection,
        onSend: widget.onSend,
        onEdit: widget.onEdit,
        onFavorite: widget.onToggleFavorite,
        onClassify: widget.onClassify,
        onCopy: () => _copyToClipboard(entry.content),
        onDelete: widget.onDelete,
        builder: (_, controller, _) => IconButton(
          tooltip: l10n.common_moreActions,
          icon: const Icon(Icons.more_vert_rounded, color: Colors.white),
          onPressed: () =>
              controller.isOpen ? controller.close() : controller.open(),
        ),
      ),
    );
  }

  /// 构建悬浮操作按钮
  Widget _buildFloatingButtons(ThemeData theme, TagLibraryEntry entry) {
    final l10n = context.l10n;
    return Center(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _ActionIcon(
            icon: Icons.delete_outline,
            tooltip: l10n.common_delete,
            onTap: widget.onDelete,
            isDestructive: true,
          ),
          const SizedBox(width: 8),
          if (widget.onEdit != null)
            _ActionIcon(
              icon: Icons.edit_outlined,
              tooltip: l10n.common_edit,
              onTap: widget.onEdit!,
            ),
          if (widget.onEdit != null) const SizedBox(width: 8),
          _ActionIcon(
            icon: entry.isFavorite ? Icons.favorite : Icons.favorite_border,
            tooltip: entry.isFavorite
                ? l10n.common_unfavorite
                : l10n.common_favorite,
            onTap: widget.onToggleFavorite,
            color: entry.isFavorite ? Colors.redAccent : null,
          ),
          const SizedBox(width: 8),
          _ActionIcon(
            icon: Icons.content_copy,
            tooltip: l10n.common_copy,
            onTap: () => _copyToClipboard(entry.content),
          ),
        ],
      ),
    );
  }

  void _copyToClipboard(String content) {
    Clipboard.setData(ClipboardData(text: content));
    AppToast.success(context, context.l10n.common_copied);
  }
}

/// 操作图标按钮（带悬浮动效和Tooltip）
class _ActionIcon extends StatefulWidget {
  final IconData icon;
  final VoidCallback onTap;
  final bool isDestructive;
  final Color? color;
  final String tooltip;

  const _ActionIcon({
    required this.icon,
    required this.onTap,
    required this.tooltip,
    this.isDestructive = false,
    this.color,
  });

  @override
  State<_ActionIcon> createState() => _ActionIconState();
}

class _ActionIconState extends State<_ActionIcon> {
  bool _isHovering = false;

  @override
  Widget build(BuildContext context) {
    final bgColor = Colors.white.withValues(alpha: 0.15);
    final hoverBgColor = Colors.white.withValues(alpha: 0.35);

    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 300),
      child: MouseRegion(
        onEnter: (_) => setState(() => _isHovering = true),
        onExit: (_) => setState(() => _isHovering = false),
        child: GestureDetector(
          onTap: widget.onTap,
          behavior: HitTestBehavior.opaque,
          child: AnimatedContainer(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 150),
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: _isHovering ? hoverBgColor : bgColor,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              widget.icon,
              size: 20,
              color:
                  widget.color ??
                  (widget.isDestructive ? Colors.redAccent : Colors.white),
            ),
          ),
        ),
      ),
    );
  }
}

/// 选择复选框
class _SelectionCheckbox extends StatelessWidget {
  final bool isSelected;
  final VoidCallback? onTap;

  const _SelectionCheckbox({required this.isSelected, this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return SizedBox.square(
      dimension: 40,
      child: Checkbox(
        value: isSelected,
        onChanged: onTap == null ? null : (_) => onTap?.call(),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        side: WidgetStateBorderSide.resolveWith(
          (states) => BorderSide(
            color: states.contains(WidgetState.selected)
                ? theme.colorScheme.primary
                : Colors.white70,
            width: 1.5,
          ),
        ),
        fillColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? theme.colorScheme.primary
              : Colors.black45,
        ),
        checkColor: theme.colorScheme.onPrimary,
      ),
    );
  }
}
