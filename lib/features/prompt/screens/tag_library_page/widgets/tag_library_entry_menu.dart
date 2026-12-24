import 'package:flutter/material.dart';

import '../../../../../design_system/components/local_menu_anchor.dart';
import '../../../../../design_system/theme/semantic_theme.dart';
import '../../../../../shared/utils/localization_extension.dart';
import '../../../../../shared/widgets/app_branch_visibility.dart';

/// 卡片与列表共用条目操作，入口仍各自适配缩略图或普通列表。
class TagLibraryEntryMenu extends StatelessWidget {
  const TagLibraryEntryMenu({
    super.key,
    required this.builder,
    required this.favorite,
    required this.onFavorite,
    required this.onCopy,
    required this.onDelete,
    this.onSelect,
    this.onSend,
    this.onEdit,
    this.onClassify,
  });

  final MenuAnchorChildBuilder builder;
  final bool favorite;
  final VoidCallback onFavorite;
  final VoidCallback onCopy;
  final VoidCallback onDelete;
  final VoidCallback? onSelect;
  final VoidCallback? onSend;
  final VoidCallback? onEdit;
  final VoidCallback? onClassify;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final error = Theme.of(context).semantic.state(AppStateRole.error);
    return LocalMenuAnchor.snapshot(
      active: AppBranchVisibility.of(context),
      style: const MenuStyle(minimumSize: WidgetStatePropertyAll(Size(200, 0))),
      menuChildren: [
        if (onSelect != null)
          MenuItemButton(
            onPressed: onSelect,
            leadingIcon: const Icon(Icons.check_circle_outline),
            child: Text(l.common_select),
          ),
        if (onSend != null)
          MenuItemButton(
            onPressed: onSend,
            leadingIcon: const Icon(Icons.send_outlined),
            child: Text(l.sendToHome_dialogTitle),
          ),
        if (onEdit != null)
          MenuItemButton(
            onPressed: onEdit,
            leadingIcon: const Icon(Icons.edit_outlined),
            child: Text(l.common_edit),
          ),
        MenuItemButton(
          onPressed: onFavorite,
          leadingIcon: Icon(favorite ? Icons.favorite : Icons.favorite_border),
          child: Text(favorite ? l.common_unfavorite : l.common_favorite),
        ),
        if (onClassify != null)
          MenuItemButton(
            onPressed: onClassify,
            leadingIcon: const Icon(Icons.drive_file_move_outline),
            child: Text(l.tagLibrary_moveToCategoryTitle),
          ),
        MenuItemButton(
          onPressed: onCopy,
          leadingIcon: const Icon(Icons.content_copy),
          child: Text(l.common_copy),
        ),
        MenuItemButton(
          onPressed: onDelete,
          style: MenuItemButton.styleFrom(foregroundColor: error.foreground),
          leadingIcon: const Icon(Icons.delete_outline),
          child: Text(l.common_delete),
        ),
      ],
      builder: builder,
    );
  }
}
