import 'package:flutter/material.dart';

import 'theme/core/layered_surface_style.dart';

class PageTopBar extends StatelessWidget implements PreferredSizeWidget {
  PageTopBar({
    Key? key,
    required BuildContext context,
    required String title,
    IconData? icon,
    Widget? leading,
    List<Widget>? actions,
    bool scrolled = false,
  }) : this.workspace(
         key: key,
         context: context,
         title: PageTitle(title, icon: icon),
         leading: leading,
         actions: actions,
         scrolled: scrolled,
       );

  PageTopBar.workspace({
    super.key,
    required BuildContext context,
    required this.title,
    this.leading,
    this.actions,
    this.titleSpacing,
    this.leadingWidth,
    this.centerTitle,
    double? toolbarHeight,
    this.bottom,
    this.automaticallyImplyLeading = true,
    this.scrolled = false,
  }) : _toolbarHeight = toolbarHeight ?? heightOf(context);

  final Widget title;
  final Widget? leading;
  final List<Widget>? actions;
  final double? titleSpacing;
  final double? leadingWidth;
  final bool? centerTitle;
  final PreferredSizeWidget? bottom;
  final bool automaticallyImplyLeading;
  final bool scrolled;
  final double _toolbarHeight;

  @override
  Size get preferredSize =>
      Size.fromHeight(_toolbarHeight + (bottom?.preferredSize.height ?? 0));

  static double heightOf(BuildContext context) {
    final fontSize = Theme.of(context).textTheme.titleLarge?.fontSize ?? 22;
    final lineHeight = MediaQuery.textScalerOf(context).scale(fontSize) * 1.25;
    return lineHeight <= 28 ? 56 : lineHeight * 2 + 8;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return AppBar(
      title: title,
      leading: leading,
      actions: actions,
      titleSpacing: titleSpacing,
      leadingWidth: leadingWidth,
      centerTitle: centerTitle,
      bottom: bottom,
      automaticallyImplyLeading: automaticallyImplyLeading,
      toolbarHeight: _toolbarHeight,
      backgroundColor: scrolled
          ? controlSurfaceColor(colors)
          : sectionSurfaceColor(colors),
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
    );
  }
}

class PageTitle extends StatelessWidget {
  const PageTitle(this.text, {super.key, this.icon});

  final String text;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fontSize = theme.textTheme.titleLarge?.fontSize ?? 22;
    final largeText = MediaQuery.textScalerOf(context).scale(fontSize) > 22.4;
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 8,
      children: [
        if (icon != null)
          Icon(icon, size: 22, color: theme.colorScheme.primary),
        Flexible(
          child: Text(
            text,
            maxLines: largeText ? 2 : 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w700,
              height: 1.15,
            ),
          ),
        ),
      ],
    );
  }
}
