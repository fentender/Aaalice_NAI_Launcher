import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../generation/utils/comfyui_prompt_parser/pipe_parser.dart';
import '../../../../../shared/utils/localization_extension.dart';
import '../../../../character/data/models/character/character_prompt.dart';
import '../../../../gallery/data/models/metadata/metadata_import_options.dart';
import '../../../../../shared/adaptive/adaptive_presenter.dart';
import '../../../prompt_assistant/widgets/prompt_assistant_quick_settings.dart';
import '../../../../character/providers/character_prompt_provider.dart';
import '../../../../generation/providers/generation/local_generation_controller.dart';
import '../../../../generation/providers/image_generation_provider.dart';
import '../../../providers/pending_prompt_provider.dart';
import '../../../../queue/providers/queue_execution_provider.dart';
import '../../../providers/prompt_config_provider.dart';
import '../../../../generation/services/generation_prompt_transfer_service.dart';
import '../../../../character/widgets/character/mobile_character_manager_sheet.dart';
import '../../../../../shared/widgets/common/app_toast.dart';
import 'prompt_input_controller.dart';

/// Coordinates prompt commands that span providers, navigation and editors.
class PromptInputCoordinator {
  PromptInputCoordinator({
    required WidgetRef ref,
    required PromptInputController controller,
    required BuildContext Function() context,
    required bool Function() mounted,
  }) : _ref = ref,
       _controller = controller,
       _context = context,
       _mounted = mounted;

  final WidgetRef _ref;
  final PromptInputController _controller;
  final BuildContext Function() _context;
  final bool Function() _mounted;

  /// 画布和桌面输入框共用导入及外部参数同步，队列运行期间保留本地草稿。
  void listenForChanges({VoidCallback? afterImport}) {
    _ref.listen(
      generationParamsNotifierProvider.select(
        (params) =>
            (prompt: params.prompt, negativePrompt: params.negativePrompt),
      ),
      (previous, next) {
        var queueActive = false;
        try {
          final queue = _ref.read(queueExecutionNotifierProvider);
          queueActive = queue.isRunning || queue.isReady;
        } catch (_) {
          // Some focused widget tests intentionally omit queue dependencies.
        }
        if (queueActive) return;
        if (previous?.prompt != next.prompt) {
          _controller.syncPrompt(next.prompt);
        }
        if (previous?.negativePrompt != next.negativePrompt) {
          _controller.syncNegativePrompt(next.negativePrompt);
        }
      },
    );
    _ref.listen(hasPendingPromptProvider, (previous, next) {
      if (!next) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_mounted()) return;
        consumePendingPrompt();
        afterImport?.call();
      });
    });
  }

  void consumePendingPrompt() {
    final pending = _ref.read(pendingPromptNotifierProvider);
    if (pending.prompt == null && pending.negativePrompt == null) return;

    final consumed = _ref
        .read(pendingPromptNotifierProvider.notifier)
        .consume();
    final target = consumed.targetType;
    final sourcePrompt = consumed.prompt;
    if (sourcePrompt != null && sourcePrompt.isNotEmpty) {
      final prompt = _normalize(sourcePrompt);
      switch (target) {
        case SendTargetType.smartDecompose:
          _applySmartDecompose(prompt, negativePrompt: consumed.negativePrompt);
        case SendTargetType.replaceCharacter:
          _applyToCharacterPrompt(
            prompt,
            negativePrompt: consumed.negativePrompt,
            clearExisting: true,
          );
        case SendTargetType.appendCharacter:
          _applyToCharacterPrompt(
            prompt,
            negativePrompt: consumed.negativePrompt,
            clearExisting: false,
          );
        case SendTargetType.mainPrompt:
        case SendTargetType.fixedTag:
        case null:
          applyToMainPrompt(prompt);
      }
    }

    if (target == null || target == SendTargetType.mainPrompt) {
      final sourceNegative = consumed.negativePrompt;
      if (sourceNegative != null && sourceNegative.isNotEmpty) {
        final negative = _normalize(sourceNegative);
        _controller.negativeController.text = negative;
        updateNegativePrompt(negative);
      }
    }
  }

  String _normalize(String prompt) =>
      _ref.read(generationPromptTransferServiceProvider).normalize(prompt);

  void applyToMainPrompt(String prompt) {
    _controller.promptController.text = prompt;
    updatePrompt(prompt);
  }

  void _applyToCharacterPrompt(
    String prompt, {
    String? negativePrompt,
    required bool clearExisting,
  }) {
    final notifier = _ref.read(characterPromptNotifierProvider.notifier);
    if (clearExisting) notifier.clearAllCharacters();
    final normalizedNegative = negativePrompt == null
        ? null
        : _normalize(negativePrompt);

    if (PipeParser.isPipeFormat(prompt)) {
      final result = PipeParser.parse(prompt);
      if (result.globalPrompt.isNotEmpty) {
        notifier.addCharacter(
          _inferGender(result.globalPrompt),
          prompt: result.globalPrompt,
          negativePrompt: normalizedNegative,
        );
      }
      for (final character in result.characters) {
        if (character.prompt.isNotEmpty) {
          notifier.addCharacter(
            character.inferredGender ?? CharacterGender.other,
            prompt: character.prompt,
            negativePrompt: normalizedNegative,
          );
        }
      }
    } else {
      notifier.addCharacter(
        _inferGender(prompt),
        prompt: prompt,
        negativePrompt: normalizedNegative,
      );
    }

    if (_mounted()) {
      final context = _context();
      final message = clearExisting
          ? context.l10n.prompt_characterPromptReplaced
          : context.l10n.prompt_characterPromptAppended(
              _ref.read(characterPromptNotifierProvider).characters.length,
            );
      AppToast.success(context, message);
    }
  }

  CharacterGender _inferGender(String prompt) {
    final value = prompt.toLowerCase();
    if (value.contains('1boy') ||
        value.contains('2boys') ||
        value.contains('male')) {
      return CharacterGender.male;
    }
    if (value.contains('1girl') ||
        value.contains('2girls') ||
        value.contains('female')) {
      return CharacterGender.female;
    }
    return CharacterGender.other;
  }

  void _applySmartDecompose(String prompt, {String? negativePrompt}) {
    final result = PipeParser.parse(prompt);
    if (result.globalPrompt.isNotEmpty) applyToMainPrompt(result.globalPrompt);
    final normalizedNegative = negativePrompt == null
        ? null
        : _normalize(negativePrompt);

    final notifier = _ref.read(characterPromptNotifierProvider.notifier);
    notifier.clearAllCharacters();
    for (final character in result.characters) {
      if (character.prompt.isNotEmpty) {
        notifier.addCharacter(
          character.inferredGender ?? CharacterGender.other,
          prompt: character.prompt,
          negativePrompt: normalizedNegative,
        );
      }
    }

    if (_mounted()) {
      final context = _context();
      final count = result.characters.length;
      AppToast.success(
        context,
        count > 0
            ? context.l10n.prompt_smartDecomposedWithCharacters(count)
            : context.l10n.prompt_appliedToMainPrompt,
      );
    }
  }

  void updatePrompt(String value) {
    _ref.read(generationParamsNotifierProvider.notifier).updatePrompt(value);
  }

  void updateNegativePrompt(String value) {
    _ref
        .read(generationParamsNotifierProvider.notifier)
        .updateNegativePrompt(value);
  }

  void importComfyuiPrompt(
    String globalPrompt,
    List<CharacterPrompt> characters,
    CharacterImportMode mode,
  ) {
    // 只在确认导入时记住方式；取消不改上次的选择。
    _ref.read(pasteCharacterImportModeSettingsProvider.notifier).set(mode);
    if (mode == CharacterImportMode.append) {
      _appendImportedCharacters(globalPrompt, characters);
      return;
    }
    final notifier = _ref.read(characterPromptNotifierProvider.notifier);
    notifier.clearAll();
    notifier.replaceAll(characters);
    updatePrompt(globalPrompt);
    if (_mounted()) {
      final context = _context();
      AppToast.success(
        context,
        context.l10n.prompt_importedCharacters(characters.length),
      );
    }
  }

  /// 保留现有角色，把粘贴解析出的角色接在末尾；超出模型上限的部分跳过并提示。
  void _appendImportedCharacters(
    String globalPrompt,
    List<CharacterPrompt> characters,
  ) {
    final notifier = _ref.read(characterPromptNotifierProvider.notifier);
    // 解析器固定从 Character 1 起编号，接在已有角色后面要顺延，避免重名。
    final offset = _ref.read(characterPromptNotifierProvider).characters.length;
    final added = notifier.appendCharacters([
      for (final (index, character) in characters.indexed)
        character.copyWith(name: 'Character ${offset + index + 1}'),
    ]);
    updatePrompt(globalPrompt);
    if (!_mounted()) return;

    final context = _context();
    final skipped = characters.length - added;
    if (skipped > 0) {
      AppToast.warning(
        context,
        context.l10n.metadataImport_characterAppendResult(
          added,
          skipped,
          notifier.characterLimit,
        ),
      );
    } else {
      AppToast.success(context, context.l10n.prompt_importedCharacters(added));
    }
  }

  void clearPrompt() {
    _controller.promptController.clear();
    updatePrompt('');
    _ref.read(characterPromptNotifierProvider.notifier).clearAllCharacters();
  }

  void clearNegativePrompt() {
    _controller.negativeController.clear();
    updateNegativePrompt('');
  }

  Future<void> generateRandomPrompt() async {
    try {
      await _ref
          .read(imageGenerationNotifierProvider.notifier)
          .generateAndApplyRandomPrompt();
      final characters = _ref
          .read(characterPromptNotifierProvider)
          .characters
          .where(
            (character) => character.enabled && character.prompt.isNotEmpty,
          )
          .length;
      if (characters > 0) _showGeneratedCharacters(characters);
    } catch (error) {
      _showRandomError(error);
    }
  }

  void _showGeneratedCharacters(int characters) {
    if (!_mounted()) return;
    final context = _context();
    AppToast.success(
      context,
      context.l10n.tagLibrary_generatedCharacters(characters.toString()),
    );
  }

  void _showRandomError(Object error) {
    if (!_mounted()) return;
    final context = _context();
    final message = error is UnsupportedRandomPromptModelException
        ? context.l10n.randomPrompt_unsupportedModelHint
        : context.l10n.tagLibrary_generateFailed(error.toString());
    AppToast.error(context, message);
  }

  void openAssistantSettings() {
    if (!_mounted()) return;
    PromptAssistantQuickSettings.show(_context());
  }

  Future<void> showMobileCharacterManager() async {
    if (!_mounted()) return;
    FocusManager.instance.primaryFocus?.unfocus();
    _ref.read(selectedCharacterIdProvider.notifier).clear();
    final pc = _ref.read(localGenerationProvider);
    final selection = pc.selection;
    final address = pc.address;
    final context = _context();
    await AdaptivePresenter.showForm<void>(
      context: context,
      title: context.l10n.prompt_characterPrompts,
      dialogWidth: 560,
      builder: (context, scrollController) =>
          MobileCharacterManagerSheet(scrollController: scrollController),
    );
    if (!context.mounted) return;
    _ref.read(selectedCharacterIdProvider.notifier).clear();

    // 电脑模型独立授权带入角色，管理和确认期间均可能更换模型或配对。
    bool needsConfirmation() =>
        _ref.read(localGenerationProvider) == pc &&
        pc.usesComputer &&
        pc.selection == selection &&
        pc.address == address &&
        !pc.includeCharacters &&
        _ref
            .read(characterPromptNotifierProvider)
            .characters
            .any((c) => c.enabled);
    if (!needsConfirmation()) return;
    final l = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l.studio_includeCharacters),
        content: Text(l.studio_pcScope),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l.common_cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l.common_confirm),
          ),
        ],
      ),
    );
    if (confirmed == true && _mounted() && needsConfirmation()) {
      pc.useCharacters(true);
    }
  }
}
