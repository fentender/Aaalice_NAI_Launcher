import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/adaptive/adaptive_presenter.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../shared/widgets/common/app_toast.dart';
import '../../studio_presets.dart';
import 'creation_actions.dart';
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
    final item = widget.initial == null
        ? PresetCategory.create(name.text.trim(), icon)
        : PresetCategory(widget.initial!.id, name.text.trim(), icon);
    final saved = await saveCreation(
      context,
      () => ref
          .read(studioShelfProvider.notifier)
          .change((s) => s.putCategory(item)),
    );
    if (saved && mounted) Navigator.pop(context, item);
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
        Row(
          children: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(l.common_cancel),
            ),
            Expanded(
              child: Text(l.studio_category, textAlign: TextAlign.center),
            ),
            TextButton(
              onPressed: name.text.trim().isEmpty || busy ? null : save,
              child: Text(l.common_save),
            ),
          ],
        ),
        Row(
          children: [
            Container(
              width: 64,
              height: 64,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                border: Border.all(color: colors.outlineVariant),
                borderRadius: BorderRadius.circular(12),
              ),
              child: categoryIcon(context, icon, size: 38),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: TextField(
                controller: name,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: l.tagLibrary_categoryNameHint,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),
        Text(l.studio_icon),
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
              onPressed: busy ? null : draw,
              label: Text(l.studio_draw),
            ),
          ),
          if (busy) const LinearProgressIndicator(),
          if (preview != null) ...[
            Container(
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(vertical: 16),
              decoration: BoxDecoration(
                border: Border.all(color: colors.outlineVariant),
                borderRadius: BorderRadius.circular(12),
              ),
              child: categoryIcon(context, preview!, size: 96),
            ),
            Wrap(
              alignment: WrapAlignment.spaceAround,
              children: [
                TextButton(
                  onPressed: busy ? null : draw,
                  child: Text(l.studio_redraw),
                ),
                TextButton(
                  onPressed: busy
                      ? null
                      : () => setState(() => icon = preview!),
                  child: Text(l.showroom_choose),
                ),
              ],
            ),
          ],
        ] else ...[
          if (tab == 0)
            StudioPromptTabs(
              labels: l.studio_iconGroups.split(','),
              active: section,
              choose: (i) => setState(() => section = i),
            ),
          LayoutBuilder(
            builder: (ctx, box) => Wrap(
              children: [
                for (final value in choices)
                  SizedBox(
                    width: box.maxWidth / 5,
                    child: IconButton(
                      isSelected: value == icon,
                      onPressed: () => setState(() => icon = value),
                      style: value == icon
                          ? IconButton.styleFrom(
                              backgroundColor: colors.primaryContainer,
                              foregroundColor: colors.onPrimaryContainer,
                            )
                          : null,
                      icon: Builder(
                        builder: (context) => categoryIcon(context, value),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
        const Divider(),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(l.settings_saveNamingPreview),
            Chip(avatar: categoryIcon(context, icon), label: Text(name.text)),
          ],
        ),
      ],
    );
  }
}
