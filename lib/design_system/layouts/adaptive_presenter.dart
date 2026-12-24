import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/core/layered_surface_style.dart';
import '../theme/theme_extension.dart';
import 'content_sized_adaptive_form.dart';
import 'window_size_class.dart';

/// Builds a panel body with the presenter-owned scroll controller.
///
/// Centered forms receive a loose height constraint so short content can size
/// naturally. Scrollable short forms must use `ContentSizedAdaptiveForm`; long,
/// virtualized collections can consume the bounded viewport instead.
typedef AdaptivePanelBuilder =
    Widget Function(BuildContext context, ScrollController scrollController);

/// Presents secondary controls without forcing one desktop or mobile surface.
class AdaptivePresenter {
  AdaptivePresenter._();

  static const double defaultDialogWidth = 560;

  /// Presents dialog-style editing flows in a content-sized bottom sheet on
  /// compact panes and in a bounded, centered surface on wider panes.
  ///
  /// With [headerScrollsWithContent], the body returned by [builder] hosts the
  /// header in its scroll view through [AdaptivePanelHeaderScope] (as
  /// [ContentSizedAdaptiveForm] does): pinned while the panel has room,
  /// scrolling away on short viewports so a tall title cannot starve the form.
  static Future<T?> showForm<T>({
    required BuildContext context,
    String? title,
    WidgetBuilder? titleBuilder,
    required AdaptivePanelBuilder builder,
    double? dialogWidth,
    double? maxCenteredHeight,
    bool expandCompact = false,
    bool barrierDismissible = true,
    bool requestFocus = true,
    bool restoreFocus = true,
    bool showHeader = true,
    bool headerScrollsWithContent = false,
    bool useRootNavigator = true,
  }) {
    assert(!showHeader || title != null || titleBuilder != null);
    final metrics = context.adaptiveWindow;
    final resolvedTitleBuilder =
        titleBuilder ??
        (context) =>
            Text(title!, style: Theme.of(context).textTheme.titleLarge);
    return _withRestoredFocus<T>(
      context,
      restore: restoreFocus,
      present: () => metrics.isCompact
          ? _showSheet<T>(
              context: context,
              useRootNavigator: useRootNavigator,
              barrierDismissible: barrierDismissible,
              allowDragDismissal: barrierDismissible,
              requestFocus: requestFocus,
              builder: (context) => expandCompact
                  ? DraggableScrollableSheet(
                      expand: false,
                      initialChildSize: 1,
                      minChildSize: 0.5,
                      maxChildSize: 1,
                      shouldCloseOnMinExtent: barrierDismissible,
                      builder: (context, scrollController) => _PanelSurface(
                        titleBuilder: resolvedTitleBuilder,
                        scrollController: scrollController,
                        showHeader: showHeader,
                        hostHeaderInContent: headerScrollsWithContent,
                        child: builder(context, scrollController),
                      ),
                    )
                  : _BottomFormPanel(
                      titleBuilder: resolvedTitleBuilder,
                      builder: builder,
                      showHeader: showHeader,
                      hostHeaderInContent: headerScrollsWithContent,
                      maxHeight: maxCenteredHeight,
                    ),
            )
          : _showCenteredForm<T>(
              context: context,
              titleBuilder: resolvedTitleBuilder,
              builder: builder,
              width: dialogWidth ?? defaultDialogWidth,
              maxHeight: maxCenteredHeight,
              barrierDismissible: barrierDismissible,
              requestFocus: requestFocus,
              showHeader: showHeader,
              useRootNavigator: useRootNavigator,
              hostHeaderInContent: headerScrollsWithContent,
            ),
    );
  }

  /// Presents a searchable picker using a bottom sheet below the expanded
  /// breakpoint and a geometrically stable, centered surface on wider panes.
  static Future<T?> showPicker<T>({
    required BuildContext context,
    required AdaptivePanelBuilder builder,
    double initialChildSize = 0.9,
    double minChildSize = 0.5,
    double maxChildSize = 0.96,
    double? width,
    double? maxCenteredHeight,
    bool barrierDismissible = true,
    bool requestFocus = true,
    bool restoreFocus = true,
    bool useRootNavigator = true,
  }) {
    final metrics = context.adaptiveWindow;
    if (!metrics.isExpandedOrWider) {
      final motion = Theme.of(context).appTheme;
      return showPanel<T>(
        context: context,
        title: '',
        builder: builder,
        initialChildSize: initialChildSize,
        minChildSize: minChildSize,
        maxChildSize: maxChildSize,
        dialogWidth: width,
        barrierDismissible: barrierDismissible,
        requestFocus: requestFocus,
        restoreFocus: restoreFocus,
        showHeader: false,
        useRootNavigator: useRootNavigator,
        sheetAnimationStyle: MediaQuery.disableAnimationsOf(context)
            ? AnimationStyle.noAnimation
            : AnimationStyle(
                duration: motion.normalDuration,
                reverseDuration: motion.fastDuration,
              ),
      );
    }
    return _withRestoredFocus<T>(
      context,
      restore: restoreFocus,
      present: () => _showCenteredForm<T>(
        context: context,
        titleBuilder: (_) => const SizedBox.shrink(),
        builder: builder,
        width: width ?? defaultDialogWidth,
        maxHeight: maxCenteredHeight,
        barrierDismissible: barrierDismissible,
        requestFocus: requestFocus,
        showHeader: false,
        useRootNavigator: useRootNavigator,
      ),
    );
  }

  /// Presents auxiliary content as a bottom sheet on compact panes and as an
  /// independent, centered dialog everywhere else.
  ///
  /// 当前页面的辅助操作可以选用页面所在的 Navigator，弹层随页面返回，
  /// 不占用应用的全屏导航层。
  static Future<T?> showPanel<T>({
    required BuildContext context,
    String? title,
    WidgetBuilder? titleBuilder,
    required AdaptivePanelBuilder builder,
    double initialChildSize = 0.72,
    double minChildSize = 0.38,
    double maxChildSize = 0.94,
    double? dialogWidth,
    bool barrierDismissible = true,
    bool allowDragDismissal = true,
    bool requestFocus = true,
    bool restoreFocus = true,
    bool showHeader = true,
    bool useRootNavigator = true,
    bool headerScrollsWithContent = false,
    AnimationStyle? sheetAnimationStyle,
  }) {
    assert(!showHeader || title != null || titleBuilder != null);
    final resolvedTitleBuilder =
        titleBuilder ??
        (context) =>
            Text(title!, style: Theme.of(context).textTheme.titleLarge);
    final metrics = context.adaptiveWindow;
    return _withRestoredFocus<T>(
      context,
      restore: restoreFocus,
      present: () => metrics.isExpandedOrWider
          ? _showCenteredForm<T>(
              context: context,
              titleBuilder: resolvedTitleBuilder,
              builder: builder,
              width: dialogWidth ?? defaultDialogWidth,
              barrierDismissible: barrierDismissible,
              requestFocus: requestFocus,
              showHeader: showHeader,
              useRootNavigator: useRootNavigator,
              hostHeaderInContent: headerScrollsWithContent,
            )
          : _showSheet<T>(
              context: context,
              useRootNavigator: useRootNavigator,
              anchorPoint: Offset(
                metrics.paneSize.width - 1,
                metrics.paneSize.height - 1,
              ),
              barrierDismissible: barrierDismissible,
              allowDragDismissal: allowDragDismissal,
              requestFocus: requestFocus,
              animationStyle: sheetAnimationStyle,
              builder: (context) => DraggableScrollableSheet(
                expand: false,
                initialChildSize: initialChildSize,
                minChildSize: minChildSize,
                maxChildSize: maxChildSize,
                shouldCloseOnMinExtent: allowDragDismissal,
                snap: true,
                snapSizes: initialChildSize == maxChildSize
                    ? [maxChildSize]
                    : [initialChildSize, maxChildSize],
                builder: (context, scrollController) => _PanelSurface(
                  titleBuilder: resolvedTitleBuilder,
                  scrollController: scrollController,
                  showHeader: showHeader,
                  hostHeaderInContent: headerScrollsWithContent,
                  child: builder(context, scrollController),
                ),
              ),
            ),
    );
  }

  /// 关闭当前弹层后才开始下一项需要导航或焦点的操作。
  static Future<bool> dismiss<T extends Object?>(
    BuildContext panelContext, [
    T? result,
  ]) async {
    final route = ModalRoute.of(panelContext)!;
    if (!route.isCurrent) return false;
    route.navigator!.pop<T>(result);
    await route.completed;
    return true;
  }

  static Future<T?> _showSheet<T>({
    required BuildContext context,
    required bool useRootNavigator,
    required bool barrierDismissible,
    required bool allowDragDismissal,
    required bool requestFocus,
    required WidgetBuilder builder,
    Offset? anchorPoint,
    AnimationStyle? animationStyle,
  }) {
    return showModalBottomSheet<T>(
      context: context,
      useRootNavigator: useRootNavigator,
      anchorPoint: anchorPoint,
      isScrollControlled: true,
      useSafeArea: true,
      isDismissible: barrierDismissible,
      enableDrag: allowDragDismissal,
      requestFocus: requestFocus,
      backgroundColor: Colors.transparent,
      barrierColor: Theme.of(context).colorScheme.scrim.withValues(alpha: 0.4),
      sheetAnimationStyle: animationStyle,
      builder: (context) => _PanelKeyboardInset(child: builder(context)),
    );
  }

  /// 键盘焦点返回到打开弹层的位置。调用方已打开其他路由时交给新路由。
  static Future<T?> _withRestoredFocus<T>(
    BuildContext context, {
    required bool restore,
    required Future<T?> Function() present,
  }) async {
    final previousFocus = restore ? FocusManager.instance.primaryFocus : null;
    final opener = ModalRoute.of(context);
    final result = await present();
    if (context.mounted && previousFocus?.context != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted ||
            opener?.isCurrent == false ||
            previousFocus!.context == null ||
            !previousFocus.canRequestFocus) {
          return;
        }
        final currentScope = FocusManager.instance.primaryFocus?.enclosingScope;
        if (currentScope == null ||
            currentScope == previousFocus.enclosingScope) {
          previousFocus.requestFocus();
        }
      });
    }
    return result;
  }

  static Future<T?> _showCenteredForm<T>({
    required BuildContext context,
    required WidgetBuilder titleBuilder,
    required AdaptivePanelBuilder builder,
    required double width,
    required bool barrierDismissible,
    required bool requestFocus,
    required bool showHeader,
    bool hostHeaderInContent = false,
    bool useRootNavigator = true,
    double? maxHeight,
  }) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final motion = Theme.of(context).appTheme;
    return showGeneralDialog<T>(
      context: context,
      useRootNavigator: useRootNavigator,
      barrierDismissible: barrierDismissible,
      barrierLabel: barrierDismissible
          ? MaterialLocalizations.of(context).modalBarrierDismissLabel
          : null,
      requestFocus: requestFocus,
      barrierColor: Theme.of(context).colorScheme.scrim.withValues(alpha: 0.36),
      transitionDuration: reduceMotion ? Duration.zero : motion.fastDuration,
      pageBuilder: (dialogContext, _, __) => _CenteredFormPanel(
        width: width,
        titleBuilder: titleBuilder,
        builder: builder,
        showHeader: showHeader,
        hostHeaderInContent: hostHeaderInContent,
        maxHeight: maxHeight,
      ),
      transitionBuilder: (context, animation, _, child) {
        if (reduceMotion) return child;
        return FadeTransition(opacity: animation, child: child);
      },
    );
  }
}

class _BottomFormPanel extends StatefulWidget {
  const _BottomFormPanel({
    required this.titleBuilder,
    required this.builder,
    required this.showHeader,
    required this.hostHeaderInContent,
    this.maxHeight,
  });

  final WidgetBuilder titleBuilder;
  final AdaptivePanelBuilder builder;
  final bool showHeader;
  final bool hostHeaderInContent;
  final double? maxHeight;

  @override
  State<_BottomFormPanel> createState() => _BottomFormPanelState();
}

class _BottomFormPanelState extends State<_BottomFormPanel> {
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final availableHeight = math.max(0.0, constraints.maxHeight - 16);
        final maxPanelHeight = math.min(
          availableHeight,
          widget.maxHeight ?? double.infinity,
        );
        return Align(
          alignment: Alignment.bottomCenter,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxPanelHeight),
            child: _PanelSurface(
              titleBuilder: widget.titleBuilder,
              scrollController: _scrollController,
              contentSized: true,
              showHeader: widget.showHeader,
              hostHeaderInContent: widget.hostHeaderInContent,
              child: widget.builder(context, _scrollController),
            ),
          ),
        );
      },
    );
  }
}

class _CenteredFormPanel extends StatefulWidget {
  const _CenteredFormPanel({
    required this.width,
    required this.titleBuilder,
    required this.builder,
    required this.showHeader,
    required this.hostHeaderInContent,
    this.maxHeight,
  });

  final double width;
  final WidgetBuilder titleBuilder;
  final AdaptivePanelBuilder builder;
  final bool showHeader;
  final bool hostHeaderInContent;
  final double? maxHeight;

  @override
  State<_CenteredFormPanel> createState() => _CenteredFormPanelState();
}

class _CenteredFormPanelState extends State<_CenteredFormPanel> {
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _PanelKeyboardInset(
      child: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final paneWidth = MediaQuery.sizeOf(context).width;
            final maxPanelWidth = math.min(
              constraints.maxWidth,
              math.max(320.0, paneWidth * 0.9),
            );
            final maxPanelHeight = math.min(
              math.max(0.0, constraints.maxHeight - 32),
              widget.maxHeight ?? double.infinity,
            );
            final panel = _PanelSurface(
              titleBuilder: widget.titleBuilder,
              scrollController: _scrollController,
              centered: true,
              showHeader: widget.showHeader,
              hostHeaderInContent: widget.hostHeaderInContent,
              child: widget.builder(context, _scrollController),
            );
            return Center(
              child: SizedBox(
                width: math.min(math.max(320.0, widget.width), maxPanelWidth),
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: maxPanelHeight),
                  child: panel,
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _PanelHeader extends StatelessWidget {
  const _PanelHeader({required this.titleBuilder});

  final WidgetBuilder titleBuilder;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      key: const ValueKey('adaptive-panel-header-surface'),
      color: sectionSurfaceColor(Theme.of(context).colorScheme),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: 20, end: 8),
          child: Row(
            children: [
              Expanded(
                child: DefaultTextStyle.merge(
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  child: titleBuilder(context),
                ),
              ),
              IconButton(
                onPressed: () => Navigator.of(context).maybePop(),
                tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                icon: const Icon(Icons.close),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PanelKeyboardInset extends StatelessWidget {
  const _PanelKeyboardInset({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final motion = theme.appTheme;
    // Android 逐帧报告键盘高度，面板要与 EditableText 同帧更新视口。
    final followSystem =
        theme.platform == TargetPlatform.android ||
        MediaQuery.disableAnimationsOf(context);
    final bottom = ModalRoute.isCurrentOf(context) == false
        ? 0.0
        : MediaQuery.viewInsetsOf(context).bottom;
    return AnimatedPadding(
      duration: followSystem ? Duration.zero : motion.fastDuration,
      curve: motion.standardCurve,
      padding: EdgeInsets.only(bottom: bottom),
      child: child,
    );
  }
}

class _PanelSurface extends StatelessWidget {
  const _PanelSurface({
    required this.titleBuilder,
    required this.scrollController,
    required this.child,
    this.centered = false,
    this.contentSized = false,
    this.showHeader = true,
    this.hostHeaderInContent = false,
  });

  final WidgetBuilder titleBuilder;
  final ScrollController scrollController;
  final Widget child;
  final bool centered;
  final bool contentSized;
  final bool showHeader;
  final bool hostHeaderInContent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final header = showHeader ? _PanelHeader(titleBuilder: titleBuilder) : null;
    final hostedHeader = hostHeaderInContent ? header : null;
    final body = PrimaryScrollController(
      controller: scrollController,
      child: child,
    );
    return FocusTraversalGroup(
      policy: ReadingOrderTraversalPolicy(),
      child: Semantics(
        scopesRoute: true,
        explicitChildNodes: true,
        child: Material(
          key: ValueKey(
            centered ? 'adaptive-centered-form' : 'adaptive-bottom-sheet',
          ),
          color: theme.colorScheme.surface,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: centered
                ? BorderRadius.circular(24)
                : const BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: Column(
            mainAxisSize: centered || contentSized
                ? MainAxisSize.min
                : MainAxisSize.max,
            children: [
              if (!centered)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: theme.colorScheme.onSurfaceVariant.withValues(
                        alpha: 0.35,
                      ),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              if (header != null && hostedHeader == null) header,
              Flexible(
                fit: centered || contentSized ? FlexFit.loose : FlexFit.tight,
                child: SafeArea(
                  top: false,
                  left: false,
                  right: false,
                  bottom: true,
                  child: hostedHeader == null
                      ? body
                      : AdaptivePanelHeaderScope(
                          header: hostedHeader,
                          child: body,
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
