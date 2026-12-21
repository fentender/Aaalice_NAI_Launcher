import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/autocomplete/autocomplete_settings.dart';
import '../../../core/autocomplete/tag_translation_lookup.dart';
import '../../widgets/prompt/prompt_translation_caption.dart';
import '../../widgets/prompt/prompt_translation_controller.dart';

/// 一次查询同一页的词，只用去掉权重的标签查词，原文仍由草稿持有。
class StudioTranslations extends ConsumerStatefulWidget {
  const StudioTranslations({
    super.key,
    required this.labels,
    required this.child,
  });
  final Iterable<String> labels;
  final Widget child;
  @override
  ConsumerState<StudioTranslations> createState() => _StudioTranslationsState();
}

class _StudioTranslationsState extends ConsumerState<StudioTranslations> {
  PromptTranslationController? controller;

  @override
  void dispose() {
    controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final enabled =
        widget.labels.isNotEmpty &&
        Localizations.localeOf(context).languageCode == 'zh' &&
        ref.watch(
          autocompleteSettingsProvider.select((s) => s.showTranslations),
        );
    final lookup = enabled ? ref.watch(tagTranslationLookupProvider) : null;
    if (!identical(controller?.lookup, lookup)) {
      controller?.dispose();
      controller = lookup == null ? null : PromptTranslationController(lookup);
    }
    controller?.update(widget.labels, immediate: true);
    return _Translations(notifier: controller, child: widget.child);
  }
}

class _Translations extends InheritedNotifier<PromptTranslationController> {
  const _Translations({required super.notifier, required super.child});
}

class StudioTagLabel extends StatelessWidget {
  const StudioTagLabel(
    this.raw, {
    super.key,
    required this.label,
    this.style,
    this.compact = false,
  });
  final String raw;
  final String label;
  final TextStyle? style;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final controller = context
        .dependOnInheritedWidgetOfExactType<_Translations>()
        ?.notifier;
    final original = Text(
      raw,
      style: style,
      maxLines: compact ? 1 : null,
      overflow: compact ? TextOverflow.ellipsis : null,
    );
    if (controller == null || label.isEmpty) return original;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        original,
        PromptTranslationLabel(
          value: controller.values[label],
          onRetry: controller.retry,
          compact: compact,
          decoration: style?.decoration,
        ),
      ],
    );
  }
}
