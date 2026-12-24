import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../../design_system/layouts/interaction_policy.dart';
import '../../../../design_system/theme/core/layered_surface_style.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../library/widgets/image_card/card_action_buttons.dart';
import '../../../../design_system/components/image_viewport_surface.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../artwork_repository.dart';
import '../../creation_store.dart';
import '../../../../app/composition/creation_feedback.dart';

class CreationCard extends ConsumerStatefulWidget {
  const CreationCard({
    required super.key,
    required this.item,
    required this.status,
    required this.onOpen,
  });

  final Creation item;
  final String? status;
  final Future<void> Function(GeneratedImage) onOpen;

  @override
  ConsumerState<CreationCard> createState() => _CreationCardState();
}

class _CreationCardState extends ConsumerState<CreationCard> {
  late final store = ref.read(artworkRepositoryProvider).store;
  // 卡片以当前版本为键，任务阶段与指针变化不重新读取底图。
  late final preview = store.image(widget.item.current);
  bool hovered = false;
  bool focused = false;

  Future<void> rename(Creation item) async {
    final l = context.l10n;
    var name = item.name;
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(l.common_rename),
        content: TextFormField(
          initialValue: name,
          autofocus: true,
          onChanged: (value) => name = value,
          onFieldSubmitted: (value) => Navigator.pop(ctx, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l.common_cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, name),
            child: Text(l.common_confirm),
          ),
        ],
      ),
    );
    if (result != null && mounted && result.trim() != item.name) {
      await saveCreation(context, () => store.rename(item.id, result.trim()));
    }
  }

  Future<void> remove(Creation item) async {
    if (!item.pending &&
        !await confirmCreationAction(context, context.l10n.creation_delete)) {
      return;
    }
    if (mounted) await saveCreation(context, () => store.remove(item.id));
  }

  String modifiedLabel(DateTime modified) {
    final l = context.l10n;
    final now = DateTime.now();
    if (DateUtils.isSameDay(now, modified)) {
      final elapsed = now.difference(modified);
      if (elapsed.inMinutes < 1) return l.common_justNow;
      if (elapsed.inHours < 1) return l.common_minutesAgo(elapsed.inMinutes);
      return l.common_hoursAgo(elapsed.inHours);
    }
    if (DateUtils.isSameDay(
      DateTime(now.year, now.month, now.day - 1),
      modified,
    )) {
      return l.common_yesterday;
    }
    final locale = Localizations.localeOf(context).toString();
    final format = now.year == modified.year
        ? DateFormat.MMMd(locale)
        : DateFormat.yMMMd(locale);
    return format.format(modified);
  }

  Widget caption() {
    final item = widget.item;
    final l = context.l10n;
    final theme = Theme.of(context);
    final modified = item.modified.toLocal();
    return Padding(
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 4,
        children: [
          Text(
            item.name.isEmpty ? l.creation_untitled : item.name,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              Tooltip(
                message: DateFormat.yMd(
                  Localizations.localeOf(context).toString(),
                ).add_Hm().format(modified),
                child: Text(
                  modifiedLabel(modified),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    letterSpacing: 0,
                  ),
                ),
              ),
              if (widget.status case final status?)
                Text(
                  status,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurface,
                    fontWeight: FontWeight.w600,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget actions() {
    final item = widget.item;
    final l = context.l10n;
    // 圆面比触控区小，保留更多预览；触屏命中区仍为 48 dp。
    final style = ImageOverlayControlStyle.iconButton(context, extent: 32)
        .copyWith(
          tapTargetSize: MaterialTapTargetSize.padded,
          visualDensity: VisualDensity.standard,
        );
    if (item.pending) {
      return IconButton(
        tooltip: l.creation_remove,
        style: style,
        onPressed: () => remove(item),
        icon: const Icon(Icons.close, size: 18),
      );
    }
    return PopupMenuButton<bool>(
      tooltip: l.common_moreActions,
      style: style,
      padding: EdgeInsets.zero,
      icon: const Icon(Icons.more_horiz, size: 20),
      onSelected: (edit) => edit ? rename(item) : remove(item),
      itemBuilder: (_) => [
        PopupMenuItem(value: true, child: Text(l.common_rename)),
        PopupMenuItem(value: false, child: Text(l.common_delete)),
      ],
    );
  }

  Widget thumbnail() {
    final pending = widget.item.pending;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        // 320 dp 三列时也让图片中心避开右上角的移出按钮。
        ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: 112,
            maxHeight: pending ? 180 : 300,
          ),
          child: AspectRatio(
            aspectRatio: pending ? 1 : 1.05,
            child: ImageViewportSurface(
              child: FutureBuilder(
                future: preview,
                builder: (_, snapshot) {
                  if (snapshot.hasError) {
                    return const Center(
                      child: Icon(Icons.broken_image_outlined),
                    );
                  }
                  if (!snapshot.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  return Image.memory(
                    snapshot.requireData.bytes,
                    fit: BoxFit.cover,
                    cacheWidth: 600,
                  );
                },
              ),
            ),
          ),
        ),
        if (!context.interactionPolicy.usesAnchoredMenus || hovered || focused)
          Positioned(top: 0, right: 0, child: actions()),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    return Focus(
      canRequestFocus: false,
      onFocusChange: (value) => setState(() => focused = value),
      child: Material(
        color: sectionSurfaceColor(Theme.of(context).colorScheme),
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey('creation-${item.id}'),
          onHover: (value) => setState(() => hovered = value),
          onTap: () async {
            final image = await preview;
            if (mounted) await widget.onOpen(image);
          },
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [thumbnail(), if (!item.pending) caption()],
          ),
        ),
      ),
    );
  }
}
