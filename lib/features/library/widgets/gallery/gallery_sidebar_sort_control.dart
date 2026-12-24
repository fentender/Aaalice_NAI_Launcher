import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/utils/app_logger.dart';
import '../../../../design_system/components/local_menu_anchor.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../l10n/app_localizations.dart';
import '../../../settings/providers/library_sidebar_sort_provider.dart';
import '../../../../design_system/theme/core/layered_surface_style.dart';
import '../../../../shared/utils/library_sidebar_sort.dart';
import '../../../../shared/widgets/app_branch_visibility.dart';
import '../../../../design_system/feedback/app_toast.dart';

class GallerySidebarSortControl extends ConsumerWidget {
  const GallerySidebarSortControl({super.key, required this.section});

  final LibrarySidebarSection section;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final preference = ref.watch(librarySidebarSortProvider(section));
    final l10n = context.l10n;
    final sort = preference.sort;
    final colors = Theme.of(context).colorScheme;
    return LocalMenuAnchor(
      active: AppBranchVisibility.of(context),
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(controlSurfaceColor(colors)),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        shadowColor: WidgetStatePropertyAll(
          colors.shadow.withValues(alpha: 0.28),
        ),
        elevation: const WidgetStatePropertyAll(4),
        side: WidgetStatePropertyAll(
          BorderSide(color: colors.onSurface.withValues(alpha: 0.16)),
        ),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(vertical: 6)),
        maximumSize: WidgetStatePropertyAll(
          Size(
            (MediaQuery.sizeOf(context).width - 24).clamp(160.0, 360.0),
            (MediaQuery.sizeOf(context).height - 48).clamp(160.0, 480.0),
          ),
        ),
      ),
      menuChildren: _menuItems(context, ref, l10n, sort, colors),
      builder: (context, controller, _) => IconButton(
        key: ValueKey('sidebar-sort-${section.name}'),
        tooltip: '${l10n.sidebarSort_title}: ${_label(l10n, sort)}',
        onPressed: preference.isSaving
            ? null
            : () => controller.isOpen ? controller.close() : controller.open(),
        style: IconButton.styleFrom(
          fixedSize: const Size(40, 40),
          minimumSize: const Size(40, 40),
          padding: EdgeInsets.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          hoverColor: colors.onSurface.withValues(alpha: 0.10),
        ),
        icon: ExcludeSemantics(child: _SortModeIcon(sort: sort)),
      ),
    );
  }

  List<Widget> _menuItems(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
    LibrarySidebarSort sort,
    ColorScheme colors,
  ) => [
    for (final value in LibrarySidebarSort.values)
      MenuItemButton(
        key: ValueKey('sidebar-sort-option-${value.name}'),
        onPressed: () async {
          final owner = ref.read(librarySidebarSortProvider(section).notifier);
          try {
            await owner.setSort(value);
          } catch (error, stack) {
            AppLogger.e(
              'Failed to save sidebar sort: ${section.name}',
              error,
              stack,
              'GallerySidebar',
            );
            if (context.mounted) {
              AppToast.error(
                context,
                l10n.globalSettings_saveFailed(error.toString()),
              );
            }
          }
        },
        style: MenuItemButton.styleFrom(
          foregroundColor: sort == value ? colors.primary : colors.onSurface,
          minimumSize: const Size(160, 42),
          padding: const EdgeInsets.symmetric(horizontal: 14),
        ),
        leadingIcon: SizedBox(
          width: 20,
          child: sort == value
              ? Icon(Icons.check_rounded, size: 18, color: colors.primary)
              : null,
        ),
        child: Semantics(
          selected: sort == value,
          child: Text(
            _label(l10n, value),
            style: TextStyle(
              fontWeight: sort == value ? FontWeight.w600 : FontWeight.w400,
              color: sort == value ? colors.primary : colors.onSurface,
            ),
          ),
        ),
      ),
  ];

  String _label(AppLocalizations l10n, LibrarySidebarSort sort) =>
      switch (sort) {
        LibrarySidebarSort.original => l10n.sidebarSort_original,
        LibrarySidebarSort.nameAscending => l10n.sidebarSort_nameAscending,
        LibrarySidebarSort.nameDescending => l10n.sidebarSort_nameDescending,
        LibrarySidebarSort.countDescending => l10n.sidebarSort_countDescending,
        LibrarySidebarSort.countAscending => l10n.sidebarSort_countAscending,
      };
}

class _SortModeIcon extends StatelessWidget {
  const _SortModeIcon({required this.sort});

  final LibrarySidebarSort sort;

  @override
  Widget build(BuildContext context) {
    final isName =
        sort == LibrarySidebarSort.nameAscending ||
        sort == LibrarySidebarSort.nameDescending;
    final ascending =
        sort == LibrarySidebarSort.nameAscending ||
        sort == LibrarySidebarSort.countAscending;
    return SizedBox(
      width: 28,
      height: 26,
      child: Stack(
        children: [
          const Positioned(
            left: 0,
            top: 1,
            child: Icon(Icons.sort_rounded, size: 18),
          ),
          Positioned(
            right: 0,
            bottom: 0,
            child: sort == LibrarySidebarSort.original
                ? const Icon(Icons.drag_indicator_rounded, size: 12)
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        isName ? 'A' : '#',
                        textScaler: TextScaler.noScaling,
                        style: const TextStyle(
                          fontSize: 10,
                          height: 1,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Icon(
                        ascending
                            ? Icons.arrow_upward_rounded
                            : Icons.arrow_downward_rounded,
                        size: 10,
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
