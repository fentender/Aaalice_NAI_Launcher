import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/constants/storage_keys.dart';
import '../../../../infrastructure/storage/local_storage_service.dart';
import '../../../../app/routing/app_routes.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../prompt/autocomplete/autocomplete_settings.dart';
import '../../../prompt/autocomplete/fast_tag_service_provider.dart';
import '../../../prompt/autocomplete/tag_translation_lookup.dart';
import '../../../prompt/widgets/prompt/prompt_translation_caption.dart';
import '../../../prompt/widgets/prompt/prompt_translation_controller.dart';
import '../../../prompt/application/studio_catalog.dart';
import '../../../prompt/domain/studio_draft.dart';

/// 生成与作品提示词共用本机显示偏好，不改变自动补全或其他编辑器的设置。
final studioChineseProvider = NotifierProvider<StudioChinese, bool>(
  StudioChinese.new,
);

class StudioChinese extends Notifier<bool> {
  @override
  bool build() =>
      ref
          .watch(localStorageServiceProvider)
          .getSetting<bool>(
            StorageKeys.studioShowChinese,
            defaultValue: true,
          ) ??
      true;

  Future<void> setEnabled(bool enabled) async {
    state = enabled;
    await ref
        .read(localStorageServiceProvider)
        .setSetting(StorageKeys.studioShowChinese, enabled);
  }
}

final _han = RegExp(r'[\u3400-\u9fff]');

PromptTranslation? _displayTranslation(
  PromptTranslationController? controller,
  String label,
) {
  final value = controller?.values[label];
  if (value?.status == PromptTranslationStatus.missing) {
    final fallback = studioGlossary[PromptAudit.normalize(label)];
    if (fallback != null) {
      return PromptTranslation(PromptTranslationStatus.translated, fallback);
    }
  }
  return value;
}

/// 一次查询同一页的词，只用去掉权重的标签查词，原文仍由草稿持有。
class StudioTranslations extends ConsumerStatefulWidget {
  const StudioTranslations({
    super.key,
    required this.labels,
    required this.child,
    this.editorLanguage = false,
    this.offerDictionary = false,
  });
  final Iterable<String> labels;
  final Widget child;
  final bool editorLanguage;
  final bool offerDictionary;

  static PromptTranslationController? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_Translations>()?.notifier;

  static String? translated(BuildContext context, String label) =>
      _displayTranslation(of(context), label)?.text;

  @override
  ConsumerState<StudioTranslations> createState() => _StudioTranslationsState();
}

class _StudioTranslationsState extends ConsumerState<StudioTranslations> {
  PromptTranslationController? controller;
  bool checkingDictionary = false;

  void translationsChanged() {
    if (!widget.offerDictionary ||
        checkingDictionary ||
        !controller!.values.keys.any(
          (label) =>
              _displayTranslation(controller, label)?.status ==
              PromptTranslationStatus.missing,
        )) {
      return;
    }
    checkingDictionary = true;
    unawaited(offerDictionary());
  }

  Future<void> offerDictionary() async {
    try {
      if (ref.read(autocompleteSettingsProvider).zhInstallPromptDismissed) {
        return;
      }
      final dictionary = ref.read(zhDictionaryServiceProvider);
      await dictionary.initialize();
      if (!mounted ||
          !widget.offerDictionary ||
          controller == null ||
          !ref.read(studioChineseProvider) ||
          ref.read(autocompleteSettingsProvider).zhInstallPromptDismissed ||
          dictionary.state.isInstalled ||
          dictionary.state.isBusy) {
        return;
      }
      final messenger = ScaffoldMessenger.maybeOf(context);
      if (messenger == null) return;
      final router = GoRouter.maybeOf(context);
      if (router == null) return;
      final l = context.l10n;
      unawaited(
        ref
            .read(autocompleteSettingsProvider.notifier)
            .dismissZhInstallPrompt(),
      );
      messenger.showSnackBar(
        SnackBar(
          persist: false,
          showCloseIcon: true,
          content: Text(l.tagMode_dictionaryMissing),
          action: SnackBarAction(
            label: l.tagMode_dictionaryAction,
            onPressed: () => router.go(AppRoutes.storageSettings),
          ),
        ),
      );
    } finally {
      checkingDictionary = false;
    }
  }

  @override
  void dispose() {
    controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.editorLanguage
        ? ref.watch(studioChineseProvider)
        : Localizations.localeOf(context).languageCode == 'zh' &&
              ref.watch(
                autocompleteSettingsProvider.select((s) => s.showTranslations),
              );
    final labels = widget.labels.where((label) => !_han.hasMatch(label));
    final lookup = enabled && labels.isNotEmpty
        ? ref.watch(tagTranslationLookupProvider)
        : null;
    if (!identical(controller?.lookup, lookup)) {
      controller?.dispose();
      controller = lookup == null
          ? null
          : (PromptTranslationController(lookup)
              ..addListener(translationsChanged));
    }
    controller?.update(
      labels,
      immediate: !widget.editorLanguage || widget.offerDictionary,
    );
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
    this.preferTranslation = false,
  });
  final String raw;
  final String label;
  final TextStyle? style;
  final bool compact;
  final bool preferTranslation;

  @override
  Widget build(BuildContext context) {
    final controller = StudioTranslations.of(context);
    final translation = _displayTranslation(controller, label);
    if (preferTranslation) {
      final translated = translation?.text;
      return Text(
        translated == null ? raw : raw.replaceFirst(label, translated),
        style: style,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    }
    final original = Text(
      raw,
      style: style,
      maxLines: compact ? 1 : null,
      overflow: compact ? TextOverflow.ellipsis : null,
    );
    if (controller == null || label.isEmpty || _han.hasMatch(label)) {
      return original;
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        original,
        PromptTranslationLabel(
          value: translation,
          onRetry: controller.retry,
          compact: compact,
          decoration: style?.decoration,
        ),
      ],
    );
  }
}
