import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:nai_launcher/shared/utils/localization_extension.dart';
import 'package:nai_launcher/design_system/components/themed_button.dart';

/// 生成与取消共用的画布主按钮
class GenerateButtonWithCost extends ConsumerWidget {
  final bool isGenerating;
  final bool showCancel;
  final VoidCallback onGenerate;
  final VoidCallback onCancel;
  final bool compact;
  final int? count;

  /// 按钮高度（紧凑布局可压低）
  final double height;

  const GenerateButtonWithCost({
    super.key,
    required this.isGenerating,
    required this.showCancel,
    required this.onGenerate,
    required this.onCancel,
    this.compact = false,
    this.count,
    this.height = 48,
  });

  String _generateLabelText(BuildContext context) {
    return count == null
        ? context.l10n.generation_generate
        : context.l10n.creation_generateCount(count!);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: height),
      child: _buildPrimaryButton(context),
    );
  }

  Widget _buildPrimaryButton(BuildContext context) {
    final theme = Theme.of(context);
    final cancelTheme = theme.copyWith(
      colorScheme: theme.colorScheme.copyWith(
        primary: theme.colorScheme.errorContainer,
        onPrimary: theme.colorScheme.onErrorContainer,
        primaryContainer: theme.colorScheme.error,
        onPrimaryContainer: theme.colorScheme.onError,
      ),
    );
    // Krita 占用时启动器自身没有可取消的任务，只能转圈禁用等待。
    final isLoading = isGenerating && !showCancel;

    final buttonTheme = showCancel ? cancelTheme : theme;
    final effectiveTheme = compact
        ? buttonTheme.copyWith(
            filledButtonTheme: FilledButtonThemeData(
              style:
                  buttonTheme.filledButtonTheme.style?.copyWith(
                    padding: const WidgetStatePropertyAll(
                      EdgeInsets.symmetric(horizontal: 8),
                    ),
                  ) ??
                  const ButtonStyle(
                    padding: WidgetStatePropertyAll(
                      EdgeInsets.symmetric(horizontal: 8),
                    ),
                  ),
            ),
          )
        : buttonTheme;

    return AnimatedTheme(
      data: effectiveTheme,
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 160),
      curve: Curves.easeOut,
      child: ThemedButton(
        onPressed: showCancel
            ? onCancel
            : isGenerating
            ? null
            : onGenerate,
        label: IndexedStack(
          index: showCancel
              ? 2
              : isLoading
              ? 1
              : 0,
          alignment: Alignment.center,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.auto_awesome),
                const SizedBox(width: 8),
                Text(_generateLabelText(context)),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TickerMode(
                  enabled: isLoading,
                  child: const GenerateButtonSpinner(),
                ),
                const SizedBox(width: 8),
                Text(context.l10n.generation_generating),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.stop_circle_outlined),
                const SizedBox(width: 8),
                Text(context.l10n.common_cancel),
              ],
            ),
          ],
        ),
        style: ThemedButtonStyle.filled,
      ),
    );
  }
}

/// 跟随按钮前景色的小转圈，供准备期的可取消态复用。
class GenerateButtonSpinner extends StatelessWidget {
  const GenerateButtonSpinner({super.key});

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: SizedBox.square(
        dimension: 16,
        child: CircularProgressIndicator(
          strokeWidth: 2,
          color: IconTheme.of(context).color,
        ),
      ),
    );
  }
}
