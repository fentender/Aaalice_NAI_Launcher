import 'package:flutter/material.dart';

import '../../../design_system/components/themed_button.dart';
import '../../../shared/utils/localization_extension.dart';

/// 生成和取消占用同一个主操作位置，页面各自决定能否生成或取消。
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
    final cancel = onCancel != null;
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
          icon: const Icon(Icons.auto_awesome, size: 18),
          text: count == null
              ? l.generation_generate
              : l.creation_generateCount(count!),
        ),
        _ActionLabel(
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
          icon: const Icon(Icons.stop_circle_outlined, size: 18),
          text: l.common_cancel,
        ),
      ],
    );
    final button = ThemedButton(
      onPressed: waiting ? null : onCancel ?? onGenerate,
      style: cancel ? ThemedButtonStyle.destructive : ThemedButtonStyle.filled,
      compact: compact,
      label: label,
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: button,
    );
  }
}

class _ActionLabel extends StatelessWidget {
  const _ActionLabel({required this.icon, required this.text});

  final Widget icon;
  final String text;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final label = constraints.hasBoundedHeight
          // 固定高度的底栏内保持完整标签，把纵向空间留给画布。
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
