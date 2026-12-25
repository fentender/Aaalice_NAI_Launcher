import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../generation/utils/comfyui_prompt_parser/pipe_parser.dart';
import '../../../../../shared/utils/localization_extension.dart';
import '../../../../library/data/models/metadata/metadata_import_options.dart';
import '../../../prompt_assistant/widgets/prompt_assistant_quick_settings.dart';
import '../../../../generation/providers/image_generation_provider.dart';
import '../../../providers/pending_prompt_provider.dart';
import '../../../../queue/providers/queue_execution_provider.dart';
import '../../../providers/prompt_config_provider.dart';
import '../../../../generation/services/generation_prompt_transfer_service.dart';
import '../../../../../design_system/feedback/app_toast.dart';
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

  /// 直接编辑文本的输入框同步外部参数，队列运行期间保留本地草稿。
  void listenForTextChanges() {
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
  }

  void listenForPendingPrompt({VoidCallback? afterImport}) {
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
    applyToMainPrompt(prompt);
  }

  void _applySmartDecompose(String prompt, {String? negativePrompt}) {
    final result = PipeParser.parse(prompt);
    final resolved = result.globalPrompt.isNotEmpty
        ? result.globalPrompt
        : prompt;
    applyToMainPrompt(resolved);

    if (_mounted()) {
      final context = _context();
      AppToast.success(context, context.l10n.prompt_appliedToMainPrompt);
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
    List<Object> characters,
    CharacterImportMode mode,
  ) {
    // 只在确认导入时记住方式；取消不改上次的选择。
    _ref.read(pasteCharacterImportModeSettingsProvider.notifier).set(mode);
    updatePrompt(globalPrompt);
  }

  void clearPrompt() {
    _controller.promptController.clear();
    updatePrompt('');
  }

  void clearNegativePrompt() {
    _controller.negativeController.clear();
    updateNegativePrompt('');
  }

  Future<void> generateRandomPrompt() async {
    try {
      final applied = await _ref
          .read(imageGenerationNotifierProvider.notifier)
          .generateAndApplyRandomPrompt(current: _mounted);
      if (applied.isEmpty && _mounted()) {
        final context = _context();
        if (context.mounted) {
          AppToast.warning(
            context,
            context.l10n.randomManager_generationFailed,
          );
        }
      }
    } catch (error) {
      _showRandomError(error);
    }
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

  Future<void> showMobileCharacterManager() async {}
}
