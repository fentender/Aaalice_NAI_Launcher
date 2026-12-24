import 'package:flutter/material.dart';

import '../../../../design_system/layouts/interaction_policy.dart';
import '../../../../design_system/components/compact_icon_button.dart';
import '../../../../design_system/components/horizontal_action_strip.dart';
import '../../../../design_system/components/local_menu_anchor.dart';
import '../../../../shared/widgets/app_branch_visibility.dart';
import 'gallery_sidebar.dart';

/// Shared responsive toolbar for collection-style library pages.
///
/// Pages declare their title, search and action modules. This widget owns the
/// layout transition so page implementations cannot drift between desktop and
/// compact presentations.
class GalleryLibraryToolbar extends StatelessWidget {
  const GalleryLibraryToolbar({
    super.key,
    required this.title,
    required this.search,
    this.count,
    this.actions = const [],
    this.primaryAction,
    this.titleActions,
    this.supplementary,
    this.compactBreakpoint = 1050,
  });

  final Widget title;
  final Widget? count;
  final Widget search;
  final List<Widget> actions;
  final Widget? primaryAction;
  final Widget? titleActions;
  final Widget? supplementary;
  final double compactBreakpoint;

  @override
  Widget build(BuildContext context) {
    return GalleryCollectionToolbarSurface(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
          final compact =
              constraints.maxWidth / textScale < compactBreakpoint ||
              textScale > 1.5;
          return compact ? _buildCompact(context) : _buildDesktop();
        },
      ),
    );
  }

  Widget _buildDesktop() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          key: const ValueKey('gallery-library-toolbar-desktop'),
          children: [
            title,
            if (count != null) ...[const SizedBox(width: 8), count!],
            const SizedBox(width: GalleryCollectionChrome.toolbarGroupGap),
            Expanded(child: search),
            if (actions.isNotEmpty) ...[
              const SizedBox(width: 8),
              ..._spaced(actions, 6),
            ],
            if (primaryAction != null) ...[
              const SizedBox(width: 8),
              primaryAction!,
            ],
            ?titleActions,
          ],
        ),
        if (supplementary != null) ...[
          const SizedBox(height: 8),
          supplementary!,
        ],
      ],
    );
  }

  Widget _buildCompact(BuildContext context) {
    final minimumExtent = context.interactionPolicy.minimumControlExtent;
    return Column(
      key: const ValueKey('gallery-library-toolbar-compact'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            if (titleActions == null)
              Flexible(child: title)
            else
              Expanded(child: title),
            if (count != null) ...[const SizedBox(width: 8), count!],
            ?titleActions,
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(child: search),
            if (primaryAction != null) ...[
              const SizedBox(width: 8),
              primaryAction!,
            ],
          ],
        ),
        if (actions.isNotEmpty) ...[
          const SizedBox(height: 8),
          HorizontalActionStrip(
            minimumExtent: minimumExtent,
            reserveHintSpace: true,
            scrollKey: const ValueKey('gallery-library-toolbar-actions'),
            hintKey: const ValueKey('gallery-library-toolbar-scroll-hint'),
            leadingHintKey: const ValueKey('gallery-library-toolbar-back-hint'),
            child: Row(children: _spaced(actions, 4)),
          ),
        ],
        if (supplementary != null) ...[
          const SizedBox(height: 8),
          supplementary!,
        ],
      ],
    );
  }

  List<Widget> _spaced(List<Widget> children, double spacing) => [
    for (var index = 0; index < children.length; index++) ...[
      if (index > 0) SizedBox(width: spacing),
      children[index],
    ],
  ];
}

class GalleryLibraryCountBadge extends StatelessWidget {
  const GalleryLibraryCountBadge({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: theme.colorScheme.primaryContainer.withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}

class GalleryLibraryAction extends StatelessWidget {
  const GalleryLibraryAction({
    super.key,
    required this.icon,
    required this.label,
    this.tooltip,
    this.onPressed,
    this.isActive = false,
    this.isDanger = false,
    this.isLoading = false,
    this.shortcutId,
  });

  final IconData icon;
  final String label;
  final String? tooltip;
  final VoidCallback? onPressed;
  final bool isActive;
  final bool isDanger;
  final bool isLoading;
  final String? shortcutId;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: context.interactionPolicy.minimumControlExtent,
      ),
      child: CompactIconButton(
        icon: icon,
        label: label,
        tooltip: tooltip,
        onPressed: onPressed,
        isActive: isActive,
        isDanger: isDanger,
        isLoading: isLoading,
        shortcutId: shortcutId,
      ),
    );
  }
}

@immutable
class GalleryLibrarySortOption<T> {
  const GalleryLibrarySortOption({required this.value, required this.label});

  final T value;
  final String label;
}

class GalleryLibrarySortMenu<T> extends StatelessWidget {
  const GalleryLibrarySortMenu({
    super.key,
    required this.label,
    required this.value,
    required this.options,
    required this.onSelected,
    this.descending,
  });

  final String label;
  final T value;
  final List<GalleryLibrarySortOption<T>> options;
  final ValueChanged<T> onSelected;
  final bool? descending;

  @override
  Widget build(BuildContext context) {
    return LocalMenuAnchor(
      active: AppBranchVisibility.of(context),
      menuChildren: [
        for (final option in options)
          MenuItemButton(
            onPressed: () => onSelected(option.value),
            trailingIcon: option.value == value
                ? Icon(
                    descending == null
                        ? Icons.check
                        : descending!
                        ? Icons.arrow_downward
                        : Icons.arrow_upward,
                    size: 16,
                  )
                : null,
            child: Text(option.label),
          ),
      ],
      builder: (context, controller, _) => GalleryLibraryAction(
        icon: Icons.sort,
        label: label,
        tooltip: label,
        onPressed: () =>
            controller.isOpen ? controller.close() : controller.open(),
      ),
    );
  }
}

class GalleryLibraryViewToggle extends StatelessWidget {
  const GalleryLibraryViewToggle({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.tooltip,
    this.isActive = false,
  });

  final IconData icon;
  final String label;
  final String? tooltip;
  final VoidCallback? onPressed;
  final bool isActive;

  @override
  Widget build(BuildContext context) => GalleryLibraryAction(
    icon: icon,
    label: label,
    tooltip: tooltip,
    onPressed: onPressed,
    isActive: isActive,
  );
}
