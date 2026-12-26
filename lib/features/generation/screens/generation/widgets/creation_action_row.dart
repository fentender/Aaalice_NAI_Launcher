import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../../../design_system/theme/core/layered_surface_style.dart';
import '../../../../../shared/utils/localization_extension.dart';
import '../../../../creation/domain/creation_parameters.dart';

class CreationActionRow extends StatefulWidget {
  const CreationActionRow({
    super.key,
    required this.parameters,
    required this.onChanged,
    required this.child,
    this.busy = false,
    this.quality,
    this.requestedCount,
    this.onCount,
  });

  final CreationParameters? parameters;
  final ValueChanged<CreationParameters> onChanged;
  final Widget child;
  final Widget? quality;
  final int? requestedCount;
  final ValueChanged<int?>? onCount;
  final bool busy;

  @override
  State<CreationActionRow> createState() => _CreationActionRowState();
}

class _CreationActionRowState extends State<CreationActionRow> {
  LocalHistoryEntry? _countHistory;

  @override
  void didUpdateWidget(CreationActionRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.busy ||
        !mapEquals(
          widget.parameters?.fields['batch_size'],
          oldWidget.parameters?.fields['batch_size'],
        )) {
      final entry = _countHistory;
      _countHistory = null;
      entry?.remove();
    }
  }

  @override
  void dispose() {
    final entry = _countHistory;
    _countHistory = null;
    entry?.remove();
    super.dispose();
  }

  void _expand() {
    final route = ModalRoute.of(context)!;
    final entry = LocalHistoryEntry(
      impliesAppBarDismissal: false,
      onRemove: () {
        if (_countHistory != null) setState(() => _countHistory = null);
      },
    );
    setState(() => _countHistory = entry);
    route.addLocalHistoryEntry(entry);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final parameters = widget.parameters;
    final rawCount = parameters?.values['batch_size'];
    final extended = parameters != null && widget.onCount != null;
    final count =
        widget.requestedCount ??
        (rawCount is int
            ? rawCount
            : extended
            ? 1
            : null);
    final options = [
      for (var n = 1; n <= (extended ? 50 : 4); n++)
        if (extended || (parameters?.valid('batch_size', n) ?? false)) n,
    ];
    final adjustable = options.length > 1 && !widget.busy;
    final locked = parameters?.locks.contains('batch_size') ?? false;
    final expanded = adjustable && !locked && _countHistory != null;
    final countLabel = count == null
        ? l.creation_countShort
        : l.onlineGallery_imageCount(count);
    final countButton = SizedBox(
      width: expanded ? 44 : 78,
      child: TextButton(
        key: const ValueKey('creation-count'),
        style: TextButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 5),
          foregroundColor: locked ? colors.primary : colors.onSurface,
          shape: const RoundedRectangleBorder(),
        ),
        onPressed: expanded
            ? _countHistory!.remove
            : adjustable && !locked
            ? _expand
            : null,
        onLongPress:
            adjustable &&
                !expanded &&
                parameters?.fields.containsKey('batch_size') == true &&
                widget.requestedCount == null
            ? () => widget.onChanged(parameters!.toggle('batch_size'))
            : null,
        child: Tooltip(
          message: locked ? '$countLabel · ${l.studio_locked}' : countLabel,
          triggerMode: TooltipTriggerMode.manual,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              children: [
                const Icon(Icons.filter_none_rounded, size: 18),
                if (!expanded && count != null) ...[
                  const SizedBox(width: 5),
                  Text('$count'),
                ],
                if (expanded || adjustable || locked)
                  Icon(
                    locked
                        ? Icons.lock_outline
                        : expanded
                        ? Icons.chevron_left
                        : Icons.chevron_right,
                    size: 15,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    return TapRegion(
      onTapOutside: expanded ? (_) => _countHistory?.remove() : null,
      child: Material(
        color: controlSurfaceColor(colors),
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          height: widget.quality == null ? 48 : 54,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.quality case final quality?)
                SizedBox(width: 72, child: quality),
              countButton,
              VerticalDivider(
                width: 1,
                indent: 9,
                endIndent: 9,
                color: colors.onSurface.withValues(alpha: .18),
              ),
              Expanded(
                child: expanded
                    ? LayoutBuilder(
                        builder: (context, bounds) => ListView(
                          scrollDirection: Axis.horizontal,
                          itemExtent: (bounds.maxWidth / options.length)
                              .clamp(44.0, double.infinity)
                              .toDouble(),
                          children: [
                            for (final n in options)
                              Semantics(
                                selected: n == count,
                                child: TextButton(
                                  style: TextButton.styleFrom(
                                    padding: EdgeInsets.zero,
                                    backgroundColor: n == count
                                        ? colors.surfaceContainerHighest
                                        : null,
                                  ),
                                  onPressed: () {
                                    _countHistory!.remove();
                                    if (n == count) return;
                                    if (parameters!.fields.containsKey(
                                          'batch_size',
                                        ) &&
                                        parameters.valid('batch_size', n)) {
                                      widget.onCount?.call(null);
                                      widget.onChanged(
                                        parameters.change({'batch_size': n}),
                                      );
                                    } else {
                                      widget.onCount?.call(n);
                                    }
                                  },
                                  child: FittedBox(child: Text('$n')),
                                ),
                              ),
                          ],
                        ),
                      )
                    : widget.child,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
