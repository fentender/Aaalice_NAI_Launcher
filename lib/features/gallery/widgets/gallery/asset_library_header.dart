import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../shared/router/app_routes.dart';
import '../../../../shared/themes/theme_extension.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../shared/utils/single_line_text_width.dart';
import '../../../../shared/widgets/common/horizontal_action_strip.dart';
import '../../../agent/agent_chat/widgets/workspace_assistant.dart';
import 'gallery_library_toolbar.dart';

class AssetLibraryHeader extends StatelessWidget {
  const AssetLibraryHeader({
    super.key,
    required this.online,
    this.count,
    this.more,
  });
  final bool online;
  final Widget? count;
  final Widget? more;

  void _switch(BuildContext context, bool next) {
    if (online == next) return;
    FocusScope.of(context).unfocus();
    context.go(next ? AppRoutes.onlineGallery : AppRoutes.localGallery);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final compact = MediaQuery.sizeOf(context).width < 600;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            if (compact)
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: _LibrarySwitch(
                    online: online,
                    onChanged: (value) => _switch(context, value),
                  ),
                ),
              )
            else ...[
              const SizedBox(width: 16),
              Expanded(child: GalleryLibraryTitle(l.creation_library)),
            ],
            if (count != null)
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.sizeOf(context).width * .25,
                ),
                child: FittedBox(fit: BoxFit.scaleDown, child: count),
              ),
            const GeneralAssistant(),
            if (more != null) more!,
          ],
        ),
        if (!compact)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SegmentedButton<bool>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(
                  value: false,
                  label: Text(l.autocomplete_statusBase),
                ),
                ButtonSegment(
                  value: true,
                  label: Text(l.autocomplete_statusOnline),
                ),
              ],
              selected: {online},
              onSelectionChanged: (selection) =>
                  _switch(context, selection.single),
            ),
          ),
      ],
    );
  }
}

// 两个页签各自保留导航分支。用共同的 Navigator 驱动滑块，切页后仍从当前帧继续。
final _librarySlide = Provider.autoDispose
    .family<AnimationController, NavigatorState>((ref, navigator) {
      final slide = AnimationController(vsync: navigator);
      // 切分支时只会暂停监听。顶栏真正卸载后须在 Navigator 销毁前停帧。
      ref.onRemoveListener(() {
        if (ref.isPaused) slide.stop();
      });
      ref.onDispose(slide.dispose);
      return slide;
    });

class _LibrarySwitch extends ConsumerWidget {
  const _LibrarySwitch({required this.online, required this.onChanged});

  final bool online;
  final ValueChanged<bool> onChanged;

  static const _labelStyle = TextStyle(
    fontSize: 16,
    fontWeight: FontWeight.bold,
  );
  static const _iconSize = 22.0;
  static const _gap = 6.0;
  static const _inset = 3.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final localLabel = context.l10n.autocomplete_statusBase;
    final onlineLabel = context.l10n.autocomplete_statusOnline;
    final slide = ref.watch(
      _librarySlide(Navigator.of(context, rootNavigator: true)),
    );
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final labelWidth = math.max(
      singleLineTextWidth(context, localLabel, _labelStyle),
      singleLineTextWidth(context, onlineLabel, _labelStyle),
    );
    final minWidth = 2 * (labelWidth + _iconSize + _gap + 4 + _inset);
    final padding = EdgeInsets.fromLTRB(
      MediaQuery.sizeOf(context).width < 340 ? 6 : 12,
      4,
      2,
      4,
    );

    Widget segment(
      BuildContext tabContext,
      bool value,
      String label,
      IconData icon,
    ) {
      final selected = value == online;
      final color = selected ? colors.primary : colors.onSurfaceVariant;
      return Expanded(
        child: Semantics(
          button: true,
          selected: selected,
          child: InkWell(
            borderRadius: BorderRadius.circular(11),
            onTap: () {
              if (selected) return;
              // 大字页签横滑后，回到这个分支时应先看到当前项。
              final strip = Scrollable.of(
                tabContext,
                axis: Axis.horizontal,
              ).position;
              if (strip.pixels != 0) strip.jumpTo(0);
              if (!slide.isAnimating) slide.value = online ? 1 : 0;
              slide.animateTo(
                value ? 1 : 0,
                duration: reduceMotion
                    ? Duration.zero
                    : theme.appTheme.normalDuration,
                curve: Curves.easeOutCubic,
              );
              onChanged(value);
            },
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, color: color, size: _iconSize),
                  const SizedBox(width: _gap),
                  Text(
                    label,
                    style: _labelStyle.copyWith(
                      color: color,
                      fontWeight: selected ? FontWeight.bold : FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final highlight = AnimatedBuilder(
      animation: slide,
      builder: (context, child) {
        final target = online ? 1.0 : 0.0;
        final position = slide.isAnimating && !reduceMotion
            ? slide.value
            : target;
        return FractionallySizedBox(
          widthFactor: .5,
          alignment: AlignmentDirectional(2 * position - 1, 0),
          child: child,
        );
      },
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(11),
          color: colors.primary.withValues(alpha: .21),
          border: Border.all(color: colors.primary.withValues(alpha: .5)),
        ),
      ),
    );
    final track = Stack(
      children: [
        Positioned.fill(
          top: 3,
          bottom: 3,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              color: colors.onSurfaceVariant.withValues(alpha: .09),
              border: Border.all(
                color: colors.onSurfaceVariant.withValues(alpha: .3),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.all(_inset),
              child: highlight,
            ),
          ),
        ),
        Material(
          type: MaterialType.transparency,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: _inset),
            child: Builder(
              builder: (tabContext) => Row(
                children: [
                  segment(tabContext, false, localLabel, Icons.folder_outlined),
                  segment(
                    tabContext,
                    true,
                    onlineLabel,
                    Icons.language_rounded,
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.maxWidth - padding.horizontal;
        final width = math.max(minWidth, math.min(185.0, available));
        return HorizontalActionStrip(
          reverse: online,
          padding: padding,
          child: SizedBox(width: width, child: track),
        );
      },
    );
  }
}
