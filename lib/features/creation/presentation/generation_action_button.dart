import 'package:flutter/material.dart';

import '../../../design_system/components/themed_button.dart';
import '../../../shared/utils/localization_extension.dart';

/// 允许接续时在生成按钮旁独立提供取消，否则沿用专用操作的互斥状态。
class GenerationActionButton extends StatelessWidget {
  const GenerationActionButton({
    super.key,
    required this.busy,
    required this.onGenerate,
    this.onCancel,
    this.compact = false,
    this.count,
  });

  final bool busy, compact;
  final VoidCallback? onGenerate, onCancel;
  final int? count;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final alongside = onCancel != null && onGenerate != null && !busy;
    final cancel = onCancel != null && !alongside;
    final waiting = busy && !cancel;
    final label = IndexedStack(
      index: cancel
          ? 2
          : waiting
          ? 1
          : 0,
      alignment: Alignment.center,
      children: [
        _ActionLabel(
          alongside: alongside,
          icon: const Icon(Icons.auto_awesome, size: 18),
          text: count == null
              ? l.generation_generate
              : l.creation_generateCount(count!),
        ),
        _ActionLabel(
          alongside: alongside,
          icon: waiting
              ? ExcludeSemantics(
                  child: SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(
                      color: IconTheme.of(context).color,
                      strokeWidth: 2,
                      value: MediaQuery.disableAnimationsOf(context)
                          ? 0.75
                          : null,
                    ),
                  ),
                )
              : const SizedBox.square(dimension: 18),
          text: l.generation_generating,
        ),
        _ActionLabel(
          alongside: alongside,
          icon: const Icon(Icons.stop_circle_outlined, size: 18),
          text: l.common_cancel,
        ),
      ],
    );
    final button = ThemedButton(
      onPressed: waiting
          ? null
          : cancel
          ? onCancel
          : onGenerate,
      style: cancel ? ThemedButtonStyle.destructive : ThemedButtonStyle.filled,
      compact: compact,
      label: label,
    );
    final primary = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: button,
    );
    if (!alongside) return primary;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(child: primary),
        IconButton(
          tooltip: l.generation_cancelGeneration,
          onPressed: onCancel,
          icon: const Icon(Icons.stop_circle_outlined),
        ),
      ],
    );
  }
}

class _ActionLabel extends StatelessWidget {
  const _ActionLabel({
    required this.icon,
    required this.text,
    required this.alongside,
  });
  final bool alongside;

  final Widget icon;
  final String text;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final label = constraints.hasBoundedHeight || alongside
          // 窄屏并列取消时也保留单行标签，避免底栏改变高度。
          ? FittedBox(fit: BoxFit.scaleDown, child: Text(text, maxLines: 1))
          : Text(text, textAlign: TextAlign.center);
      return Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: 6,
        children: [
          icon,
          if (constraints.hasBoundedWidth) Flexible(child: label) else label,
        ],
      );
    },
  );
}
