import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'theme/core/layered_surface_style.dart';
import 'theme/semantic_theme.dart';

class PageTopBar extends StatelessWidget implements PreferredSizeWidget {
  PageTopBar({
    Key? key,
    required BuildContext context,
    required String title,
    IconData? icon,
    Widget? leading,
    List<Widget>? actions,
    bool scrolled = false,
  }) : this.withTitle(
         key: key,
         context: context,
         title: PageTitle(title, icon: icon),
         leading: leading,
         actions: actions,
         scrolled: scrolled,
       );

  /// 页面标题可换行，操作区需要更高时一并计入顶栏高度。
  PageTopBar.withTitle({
    Key? key,
    required BuildContext context,
    required Widget title,
    Widget? leading,
    List<Widget>? actions,
    double? titleSpacing,
    double? leadingWidth,
    bool? centerTitle,
    PreferredSizeWidget? bottom,
    bool automaticallyImplyLeading = true,
    bool scrolled = false,
    double minimumToolbarHeight = 0,
  }) : this._(
         key: key,
         title: scaleTitle(context, title),
         leading: leading,
         actions: actions,
         titleSpacing: titleSpacing,
         leadingWidth: leadingWidth,
         centerTitle: centerTitle,
         bottom: bottom,
         automaticallyImplyLeading: automaticallyImplyLeading,
         scrolled: scrolled,
         toolbarHeight: math.max(heightOf(context), minimumToolbarHeight),
       );

  /// 工作台标题由可自适应的模型或版本控件占用，维持主题的工具栏高度。
  PageTopBar.workspace({
    Key? key,
    required BuildContext context,
    required Widget title,
    Widget? leading,
    List<Widget>? actions,
    double? titleSpacing,
    double? leadingWidth,
    bool? centerTitle,
    PreferredSizeWidget? bottom,
    bool automaticallyImplyLeading = true,
    bool scrolled = false,
  }) : this._(
         key: key,
         title: title,
         leading: leading,
         actions: actions,
         titleSpacing: titleSpacing,
         leadingWidth: leadingWidth,
         centerTitle: centerTitle,
         bottom: bottom,
         automaticallyImplyLeading: automaticallyImplyLeading,
         scrolled: scrolled,
         toolbarHeight: AppBarTheme.of(context).toolbarHeight ?? kToolbarHeight,
       );

  const PageTopBar._({
    super.key,
    required this.title,
    this.leading,
    this.actions,
    this.titleSpacing,
    this.leadingWidth,
    this.centerTitle,
    required double toolbarHeight,
    this.bottom,
    this.automaticallyImplyLeading = true,
    this.scrolled = false,
  }) : _toolbarHeight = toolbarHeight;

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

  /// 页面标题的文字缩放与顶栏高度一致，也供可折叠顶栏使用。
  static Widget scaleTitle(BuildContext context, Widget title) {
    final scaler = MediaQuery.textScalerOf(context);
    return Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: scaler),
        child: title,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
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
          ? controlSurfaceColor(theme.colorScheme)
          : theme.semantic.surface(AppSurfaceRole.panel),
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
