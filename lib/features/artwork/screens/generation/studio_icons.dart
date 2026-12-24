import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../design_system/layouts/adaptive_presenter.dart';
import '../../../../design_system/theme/core/layered_surface_style.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../design_system/feedback/app_toast.dart';
import '../../../prompt/domain/studio_presets.dart';
import '../../../../app/composition/creation_feedback.dart';
import 'studio_button.dart';

typedef DrawIcon = Future<String?> Function(String description, String? last);

const _icons = [
  [
    Icons.ac_unit,
    Icons.favorite_border,
    Icons.star_outline,
    Icons.diamond_outlined,
    Icons.music_note,
    Icons.local_florist_outlined,
    Icons.cloud_outlined,
    Icons.sunny,
    Icons.dark_mode_outlined,
    Icons.auto_awesome,
    Icons.checkroom,
    Icons.pets,
    Icons.person_outline,
    Icons.cake_outlined,
    Icons.landscape_outlined,
  ],
  [
    Icons.person,
    Icons.face,
    Icons.people_outline,
    Icons.accessibility_new,
    Icons.directions_walk,
    Icons.directions_run,
    Icons.sports_gymnastics,
    Icons.front_hand_outlined,
    Icons.visibility_outlined,
    Icons.emoji_emotions_outlined,
  ],
  [
    Icons.checkroom,
    Icons.diamond_outlined,
    Icons.watch,
    Icons.shopping_bag_outlined,
    Icons.umbrella,
    Icons.camera_alt_outlined,
    Icons.chair_outlined,
    Icons.local_cafe_outlined,
    Icons.directions_car,
    Icons.home_outlined,
  ],
  [
    Icons.ac_unit,
    Icons.local_florist_outlined,
    Icons.cloud_outlined,
    Icons.sunny,
    Icons.dark_mode_outlined,
    Icons.water_outlined,
    Icons.grass,
    Icons.park_outlined,
    Icons.thunderstorm_outlined,
    Icons.pets,
  ],
  [
    Icons.star_outline,
    Icons.favorite_border,
    Icons.diamond_outlined,
    Icons.music_note,
    Icons.auto_awesome,
    Icons.circle_outlined,
    Icons.change_history,
    Icons.rectangle_outlined,
    Icons.bolt,
    Icons.all_inclusive,
  ],
];

/// 只接收 24×24 视口内的绝对路径指令，每段显式指定指令。
Path? studioPath(String value) {
  if (value.length > 4096 || !value.startsWith('M')) return null;
  final token = RegExp(r'\s*,?\s*([MLQCZ]|(?:\d+(?:\.\d+)?|\.\d+))');
  final path = Path();
  var at = 0;
  bool visible = false;
  String? next() {
    final match = token.matchAsPrefix(value, at);
    if (match == null) return null;
    at = match.end;
    return match[1];
  }

  while (at < value.length) {
    final command = next();
    final count = switch (command) {
      'M' || 'L' => 2,
      'Q' => 4,
      'C' => 6,
      'Z' => 0,
      _ => -1,
    };
    if (count < 0) return null;
    final args = <double>[];
    for (var n = 0; n < count; n++) {
      final v = double.tryParse(next() ?? '');
      if (v == null || !v.isFinite || v < 0 || v > 24) return null;
      args.add(v);
    }
    switch (command) {
      case 'M':
        path.moveTo(args[0], args[1]);
      case 'L':
        path.lineTo(args[0], args[1]);
        visible = true;
      case 'Q':
        path.quadraticBezierTo(args[0], args[1], args[2], args[3]);
        visible = true;
      case 'C':
        path.cubicTo(args[0], args[1], args[2], args[3], args[4], args[5]);
        visible = true;
      case 'Z':
        path.close();
    }
  }
  return visible && path.computeMetrics().any((m) => m.length > 0)
      ? path
      : null;
}

class _Vector extends CustomPainter {
  _Vector(this.path, this.color);
  final Path path;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24);
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_Vector old) => path != old.path || color != old.color;
}

Widget categoryIcon(BuildContext context, String icon, {double size = 20}) {
  final color =
      IconTheme.of(context).color ?? Theme.of(context).colorScheme.onSurface;
  for (final item in _icons.expand((e) => e)) {
    if (icon == item.codePoint.toString()) {
      return Icon(item, size: size, color: color);
    }
  }
  final path = studioPath(icon);
  if (path == null) return Icon(Icons.label_outline, size: size, color: color);
  return CustomPaint(size: Size.square(size), painter: _Vector(path, color));
}

Future<PresetCategory?> editCategory(
  BuildContext context,
  DrawIcon draw, {
  PresetCategory? initial,
}) => AdaptivePresenter.showForm<PresetCategory>(
  context: context,
  showHeader: false,
  builder: (ctx, scroll) => Theme(
    data: Theme.of(context),
    child: _CategoryEdit(initial, draw, scroll),
  ),
);

enum _CategoryAction { edit, up, down, delete }

class PresetCategoryMenu extends ConsumerWidget {
  const PresetCategoryMenu({
    super.key,
    required this.category,
    required this.draw,
    required this.canMoveUp,
    required this.canMoveDown,
  });

  final PresetCategory category;
  final DrawIcon draw;
  final bool canMoveUp, canMoveDown;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    return PopupMenuButton<_CategoryAction>(
      tooltip: l.common_moreActions,
      onSelected: (action) async {
        final store = ref.read(studioShelfProvider.notifier);
        switch (action) {
          case _CategoryAction.edit:
            await editCategory(context, draw, initial: category);
          case _CategoryAction.delete:
            if (await confirmCreationAction(context, l.common_confirmDelete) &&
                context.mounted) {
              await saveCreation(
                context,
                () => store.change((s) => s.withoutCategory(category.id)),
              );
            }
          case _CategoryAction.up:
          case _CategoryAction.down:
            await saveCreation(
              context,
              () => store.change((s) {
                final list = [...s.categories];
                final from = list.indexWhere((c) => c.id == category.id);
                final to = from + (action == _CategoryAction.up ? -1 : 1);
                if (from < 0 || to < 0 || to >= list.length) return s;
                list.insert(to, list.removeAt(from));
                return s.copy(categories: list);
              }),
            );
        }
      },
      itemBuilder: (_) => [
        PopupMenuItem(value: _CategoryAction.edit, child: Text(l.common_edit)),
        if (canMoveUp)
          PopupMenuItem(
            value: _CategoryAction.up,
            child: Text(l.tagMode_movePrevious),
          ),
        if (canMoveDown)
          PopupMenuItem(
            value: _CategoryAction.down,
            child: Text(l.tagMode_moveNext),
          ),
        PopupMenuItem(
          value: _CategoryAction.delete,
          child: Text(l.common_delete),
        ),
      ],
    );
  }
}

class _CategoryEdit extends ConsumerStatefulWidget {
  const _CategoryEdit(this.initial, this.draw, this.scroll);
  final PresetCategory? initial;
  final DrawIcon draw;
  final ScrollController? scroll;
  @override
  ConsumerState<_CategoryEdit> createState() => _CategoryEditState();
}

class _CategoryEditState extends ConsumerState<_CategoryEdit> {
  late final name = TextEditingController(text: widget.initial?.name);
  final description = TextEditingController();
  late String icon =
      widget.initial?.icon ?? _icons.first.first.codePoint.toString();
  int tab = 0, section = 0;
  String? preview;
  bool busy = false;
  bool saving = false;
  @override
  void dispose() {
    name.dispose();
    description.dispose();
    super.dispose();
  }

  Future<void> draw() async {
    final prompt = description.text.trim();
    if (prompt.isEmpty || busy) return;
    setState(() => busy = true);
    try {
      final result = await widget.draw(prompt, preview);
      if (!mounted) return;
      if (result == null || studioPath(result) == null) {
        AppToast.warning(context, context.l10n.studioPicker_failed);
        return;
      }
      final saved = await saveCreation(
        context,
        () => ref
            .read(studioShelfProvider.notifier)
            .change((s) => s.copy(icons: {result, ...s.icons}.toList())),
      );
      if (saved && mounted) setState(() => preview = result);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> save() async {
    setState(() => saving = true);
    final item = widget.initial == null
        ? PresetCategory.create(name.text.trim(), icon)
        : PresetCategory(widget.initial!.id, name.text.trim(), icon);
    final saved = await saveCreation(
      context,
      () => ref
          .read(studioShelfProvider.notifier)
          .change((s) => s.putCategory(item)),
    );
    if (!mounted) return;
    if (saved) {
      Navigator.pop(context, item);
    } else {
      setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final mine = ref.watch(studioShelfProvider.select((s) => s.icons));
    final choices = tab == 0
        ? _icons[section].map((i) => i.codePoint.toString())
        : mine;
    return ListView(
      controller: widget.scroll,
      shrinkWrap: true,
      padding: const EdgeInsets.all(16),
      children: [
        PresetFormHeader(
          title: widget.initial == null
              ? l.tagLibrary_newCategory
              : l.studio_category,
          action: l.common_save,
          onCancel: saving ? null : () => Navigator.pop(context),
          onAction: name.text.trim().isEmpty || busy || saving ? null : save,
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Container(
              width: 64,
              height: 64,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: controlSurfaceColor(colors),
                borderRadius: BorderRadius.circular(12),
              ),
              child: categoryIcon(context, icon, size: 38),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: TextField(
                controller: name,
                onChanged: (_) => setState(() {}),
                readOnly: saving,
                decoration: InputDecoration(
                  labelText: l.tagLibrary_categoryNameHint,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        StudioPromptTabs(
          labels: l.studio_iconTabs.split(','),
          active: tab,
          choose: (i) => setState(() => tab = i),
          assistantIndex: 2,
        ),
        if (tab == 2) ...[
          const SizedBox(height: 12),
          TextField(controller: description, maxLines: 3),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton.icon(
              icon: const Icon(Icons.auto_awesome),
              onPressed: busy || saving ? null : draw,
              label: Text(preview == null ? l.studio_draw : l.studio_redraw),
            ),
          ),
          if (busy) const LinearProgressIndicator(),
          if (preview != null) ...[
            Container(
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(vertical: 16),
              decoration: BoxDecoration(
                color: sectionSurfaceColor(colors),
                borderRadius: BorderRadius.circular(12),
              ),
              child: categoryIcon(context, preview!, size: 96),
            ),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton.icon(
                onPressed: busy || saving || icon == preview
                    ? null
                    : () => setState(() => icon = preview!),
                icon: const Icon(Icons.check),
                label: Text(l.showroom_choose),
              ),
            ),
          ],
        ] else ...[
          if (tab == 0)
            StudioPromptTabs(
              labels: l.studio_iconGroups.split(','),
              active: section,
              choose: (i) => setState(() => section = i),
            ),
          Container(
            constraints: const BoxConstraints(minHeight: 144),
            alignment: choices.isEmpty ? Alignment.center : Alignment.topCenter,
            margin: const EdgeInsets.only(top: 8),
            decoration: BoxDecoration(
              color: sectionSurfaceColor(colors),
              borderRadius: BorderRadius.circular(12),
            ),
            child: choices.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 8,
                      children: [
                        Icon(
                          Icons.draw_outlined,
                          color: colors.onSurfaceVariant,
                        ),
                        Text(
                          l.studioPreset_noPersonalIcons,
                          textAlign: TextAlign.center,
                          style: TextStyle(color: colors.onSurfaceVariant),
                        ),
                      ],
                    ),
                  )
                : LayoutBuilder(
                    builder: (ctx, box) => Wrap(
                      children: [
                        for (final value in choices)
                          SizedBox(
                            width: box.maxWidth / 5,
                            child: IconButton(
                              isSelected: value == icon,
                              onPressed: saving
                                  ? null
                                  : () => setState(() => icon = value),
                              style: value == icon
                                  ? IconButton.styleFrom(
                                      backgroundColor: colors.primaryContainer,
                                      foregroundColor:
                                          colors.onPrimaryContainer,
                                    )
                                  : null,
                              icon: Builder(
                                builder: (context) =>
                                    categoryIcon(context, value),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
          ),
        ],
      ],
    );
  }
}

class PresetFormHeader extends StatelessWidget {
  const PresetFormHeader({
    super.key,
    required this.title,
    required this.action,
    required this.onCancel,
    required this.onAction,
  });

  final String title, action;
  final VoidCallback? onCancel, onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      spacing: 10,
      children: [
        IconButton.filledTonal(
          tooltip: context.l10n.common_cancel,
          onPressed: onCancel,
          icon: const Icon(Icons.close),
        ),
        Expanded(child: Text(title, style: theme.textTheme.titleLarge)),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 112),
          child: FilledButton(
            style: FilledButton.styleFrom(
              minimumSize: const Size(48, 44),
              padding: const EdgeInsets.symmetric(horizontal: 12),
            ),
            onPressed: onAction,
            child: Text(action, textAlign: TextAlign.center),
          ),
        ),
      ],
    );
  }
}
