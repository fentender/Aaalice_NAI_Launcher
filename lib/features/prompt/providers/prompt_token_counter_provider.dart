import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/api_constants.dart';
import '../../../core/constants/model_capabilities.dart';
import '../../../core/enums/image_model_mode.dart';
import '../services/prompt_token_counter_service.dart';
import '../../generation/utils/novelai_auto_text.dart';
import '../../generation/utils/novelai_dataset_prefix.dart';
import '../utils/prompt_effective_params.dart';
import '../utils/prompt_edit_document.dart';
import '../../character/utils/character_prompt_block_parser.dart';
import '../utils/prompt_semantics_utils.dart';
import '../../character/data/models/character/character_prompt.dart'
    as ui_character;
import '../../generation/data/models/image/image_params.dart';
import 'alias_resolver_service.dart';
import '../../character/providers/character_prompt_provider.dart';
import 'fixed_tags_provider.dart';
import '../../generation/providers/generation/generation_params_notifier.dart';
import 'studio_presets.dart';

enum PromptTokenCountTarget { positive, negative }

class PromptTokenCountPayload {
  const PromptTokenCountPayload({
    required this.mainText,
    this.extraTexts = const [],
    this.breakdown = const [],
  });

  final String mainText;
  final List<String> extraTexts;
  final List<PromptTokenCountBreakdownGroup> breakdown;
}

class PromptTokenCountBreakdownGroup {
  const PromptTokenCountBreakdownGroup({
    required this.label,
    required this.texts,
  });

  final String label;
  final List<String> texts;
}

final promptTokenCounterServiceProvider =
    FutureProvider<PromptTokenCounterService>((ref) async {
      return PromptTokenCounterService.createDefault();
    });

Future<PromptTokenCounterService?> _afterTyping(Ref ref) async {
  final serviceFuture = ref.watch(promptTokenCounterServiceProvider.future);

  // 停止输入 400ms 后才计数。分词是纯 Dart、在 UI 线程同步执行，逐键全量
  // 重算会在连续输入（连按删除、输入法组合串）时卡住主线程，移动端尤其
  // 明显。期间的重建会触发 onDispose，放弃本次计算并取消计时器；token 条
  // 使用 skipLoadingOnReload，等待期间保留旧值，不会闪烁。
  var restarted = false;
  final debounce = Completer<void>();
  final debounceTimer = Timer(
    const Duration(milliseconds: 400),
    debounce.complete,
  );
  ref.onDispose(() {
    restarted = true;
    debounceTimer.cancel();
    if (!debounce.isCompleted) {
      debounce.complete();
    }
  });
  await debounce.future;
  if (restarted) {
    return null;
  }
  return serviceFuture;
}

/// 作品和电脑工作流已有实际生效的文本，计数时无需再叠加生成页的预设。
final preparedPromptUsageProvider = FutureProvider.autoDispose
    .family<
      PromptTokenUsage?,
      ({ImageParams params, bool negative, bool computer})
    >((ref, input) async {
      final service = await _afterTyping(ref);
      if (service == null) return null;
      final (:params, :negative, :computer) = input;
      if (computer) {
        return service.countUsageFromTexts(
          model: params.model,
          mainText: negative ? params.negativePrompt : params.prompt,
        );
      }
      final request = effectivePromptParams(params).resolveFixedSettings();
      final semantics = requestPromptSemantics(request);
      return service.countUsageFromTexts(
        model: request.model,
        mainText: negative
            ? semantics.effectiveNegativePrompt
            : semantics.effectivePrompt,
        extraTexts: request.characters.map(
          (c) => negative ? c.negativePrompt : c.prompt,
        ),
      );
    });

final promptTokenUsageProvider =
    FutureProvider.family<PromptTokenUsage?, PromptTokenCountTarget>((
      ref,
      target,
    ) async {
      final promptState = ref.watch(
        generationParamsNotifierProvider.select(
          (params) => (
            prompt: params.prompt,
            negativePrompt: params.negativePrompt,
            model: params.model,
            isEnhanceRequest:
                target == PromptTokenCountTarget.positive &&
                params.shouldApplyEnhancePromptAddition,
            modelMode: params.modelMode,
          ),
        ),
      );
      final characterConfig = ref.watch(characterPromptNotifierProvider);
      final fixedTagsState = ref.watch(fixedTagsNotifierProvider);
      final shelf = ref.watch(studioShelfProvider);
      final aliasResolver = ref.read(aliasResolverServiceProvider.notifier);
      final service = await _afterTyping(ref);
      if (service == null) return null;
      final payload = buildPromptTokenCountPayload(
        target: target,
        prompt: promptState.prompt,
        negativePrompt: promptState.negativePrompt,
        model: promptState.model,
        fixedTagsState: fixedTagsState,
        shelf: shelf,
        isEnhanceRequest: promptState.isEnhanceRequest,
        modelMode: promptState.modelMode,
        characters: characterConfig.characters,
        useCoords: !characterConfig.globalAiChoice,
        resolveAliases: aliasResolver.resolveAliases,
      );

      final breakdown = <PromptTokenBreakdownEntry>[];
      for (final group in payload.breakdown) {
        final tokens = await service.countTokensForTexts(
          group.texts,
          model: promptState.model,
        );
        if (tokens <= 0) {
          continue;
        }
        breakdown.add(
          PromptTokenBreakdownEntry(label: group.label, tokens: tokens),
        );
      }
      final webAdjustment = PromptTokenCounterService.webAdjustmentForModel(
        promptState.model,
      );
      if (breakdown.isNotEmpty && webAdjustment > 0) {
        breakdown.add(
          PromptTokenBreakdownEntry(label: '网页端校准', tokens: webAdjustment),
        );
      }

      return service.countUsageFromTexts(
        model: promptState.model,
        mainText: payload.mainText,
        extraTexts: payload.extraTexts,
        breakdown: breakdown,
      );
    });

@visibleForTesting
PromptTokenCountPayload buildPromptTokenCountPayload({
  required PromptTokenCountTarget target,
  required String prompt,
  required String negativePrompt,
  required String model,
  required FixedTagsState fixedTagsState,
  StudioShelf shelf = const StudioShelf(),
  bool isEnhanceRequest = false,
  required List<ui_character.CharacterPrompt> characters,
  required String Function(String text) resolveAliases,
  ImageModelMode modelMode = ImageModelMode.anime,
  bool useCoords = false,
}) {
  final presets = CanvasPresets(
    shelf,
    fixedTagsState.entries,
    studioModel(model),
  );
  final fixed = FixedTagsState(entries: presets.entries);
  String resolve(String text) => PromptEditDocument.effectiveText(
    resolveAliases(PromptEditDocument.effectiveText(text)),
  );
  return switch (target) {
    PromptTokenCountTarget.positive => _buildPositiveTokenCountPayload(
      prompt: prompt,
      negativePrompt: negativePrompt,
      model: model,
      fixedTagsState: fixed,
      presets: presets,
      isEnhanceRequest: isEnhanceRequest,
      modelMode: modelMode,
      characters: characters,
      useCoords: useCoords,
      resolveAliases: resolve,
    ),
    PromptTokenCountTarget.negative => _buildNegativeTokenCountPayload(
      prompt: prompt,
      negativePrompt: negativePrompt,
      model: model,
      fixedTagsState: fixed,
      presets: presets,
      characters: characters,
      resolveAliases: resolve,
    ),
  };
}

PromptTokenCountPayload _buildPositiveTokenCountPayload({
  required String prompt,
  required String negativePrompt,
  required String model,
  required FixedTagsState fixedTagsState,
  required CanvasPresets presets,
  required bool isEnhanceRequest,
  required List<ui_character.CharacterPrompt> characters,
  required String Function(String text) resolveAliases,
  ImageModelMode modelMode = ImageModelMode.anime,
  bool useCoords = false,
}) {
  final resolvedPrompt = CharacterPromptBlockParser.parse(
    resolveAliases(prompt),
  ).positivePrompt.trim();
  final resolvedNegativePrompt = resolveAliases(negativePrompt).trim();
  final promptWithFixedTags = presets.expand(resolvedPrompt, 0).trim();
  final enabledCharacters = characters
      .where(
        (character) =>
            character.enabled &&
            (character.prompt.isNotEmpty ||
                character.negativePrompt.isNotEmpty),
      )
      .toList(growable: false);
  final resolvedCharacters = <NovelAiAutoTextCharacter>[];
  final extraTexts = <String>[];
  for (var index = 0; index < enabledCharacters.length; index++) {
    final character = enabledCharacters[index];
    final resolvedPrompt = CharacterPromptBlockParser.parse(
      resolveAliases(character.prompt),
    ).positivePrompt.trim();
    final customPosition = character.customPosition;
    final position =
        character.positionMode == ui_character.CharacterPositionMode.custom &&
            customPosition != null
        ? ui_character.CharacterPositionLayout.clampPosition(customPosition)
        : ui_character.CharacterPositionLayout.positionForIndex(
            index,
            enabledCharacters.length,
          );
    resolvedCharacters.add(
      NovelAiAutoTextCharacter(
        prompt: resolvedPrompt,
        centerX: position.column,
        centerY: position.row,
      ),
    );
    if (resolvedPrompt.isNotEmpty) extraTexts.add(resolvedPrompt);
  }

  final promptSemantics = buildPromptSemanticsSnapshot(
    prompt: promptWithFixedTags,
    negativePrompt: resolvedNegativePrompt,
    model: model,
    qualityToggle: false,
    ucPreset: UcPresets.noneApiValue,
    isEnhanceRequest: isEnhanceRequest,
    characters: resolvedCharacters,
    useCoords: useCoords,
    modelMode: modelMode,
  );
  final fixedTagTexts = [
    ...fixedTagsState.enabledPrefixes
        .map((entry) => entry.weightedContent.trim())
        .where((text) => text.isNotEmpty),
    ...fixedTagsState.enabledSuffixes
        .map((entry) => entry.weightedContent.trim())
        .where((text) => text.isNotEmpty),
  ];
  // 只有自动补上的前缀单列，用户手写的数据集标签已计入提示词。
  final appliesDatasetPrefix =
      NovelAiDatasetPrefix.hasFurryPrefix(promptSemantics.effectivePrompt) &&
      !NovelAiDatasetPrefix.hasFurryPrefix(promptWithFixedTags);

  return PromptTokenCountPayload(
    mainText: promptSemantics.effectivePrompt,
    extraTexts: extraTexts,
    breakdown: [
      PromptTokenCountBreakdownGroup(label: '提示词', texts: [resolvedPrompt]),
      PromptTokenCountBreakdownGroup(label: '固定词', texts: fixedTagTexts),
      if (promptSemantics.autoTextBlock != null)
        PromptTokenCountBreakdownGroup(
          label: '文字转录',
          texts: [promptSemantics.autoTextBlock!],
        ),
      if (appliesDatasetPrefix)
        const PromptTokenCountBreakdownGroup(
          label: '数据集标签',
          texts: [NovelAiDatasetPrefix.furryTag],
        ),
      PromptTokenCountBreakdownGroup(label: '角色', texts: extraTexts),
    ],
  );
}

PromptTokenCountPayload _buildNegativeTokenCountPayload({
  required String prompt,
  required String negativePrompt,
  required String model,
  required FixedTagsState fixedTagsState,
  required CanvasPresets presets,
  required List<ui_character.CharacterPrompt> characters,
  required String Function(String text) resolveAliases,
}) {
  final resolvedPrompt = resolveAliases(prompt).trim();
  final resolvedNegativePrompt = resolveAliases(negativePrompt).trim();
  final promptWithFixedTags = presets.expand(resolvedPrompt, 0).trim();
  final fixedSettings = ModelCapabilityRegistry.of(model).fixedSettings;
  if (fixedSettings != null) {
    return _buildFixedNegativeTokenCountPayload(
      prompt: promptWithFixedTags,
      model: model,
      ucPreset: fixedSettings.ucPreset,
    );
  }
  final promptSemantics = buildPromptSemanticsSnapshot(
    prompt: promptWithFixedTags,
    negativePrompt: presets.expand(resolvedNegativePrompt, 1).trim(),
    model: model,
    qualityToggle: false,
    ucPreset: UcPresets.noneApiValue,
  );

  final extraTexts = characters
      .where((character) => character.enabled)
      .map((character) {
        final parsedPrompt = CharacterPromptBlockParser.parse(
          resolveAliases(character.prompt),
        );
        return parsedPrompt.mergeNegativePrompt(
          resolveAliases(character.negativePrompt),
        );
      })
      .where((text) => text.isNotEmpty)
      .toList(growable: false);
  final negativeFixedTagTexts = [
    ...fixedTagsState.negativeEnabledPrefixes
        .map((entry) => entry.weightedContent.trim())
        .where((text) => text.isNotEmpty),
    ...fixedTagsState.negativeEnabledSuffixes
        .map((entry) => entry.weightedContent.trim())
        .where((text) => text.isNotEmpty),
  ];

  return PromptTokenCountPayload(
    mainText: promptSemantics.effectiveNegativePrompt,
    extraTexts: extraTexts,
    breakdown: [
      PromptTokenCountBreakdownGroup(
        label: '负面提示词',
        texts: [resolvedNegativePrompt],
      ),
      PromptTokenCountBreakdownGroup(
        label: '负面固定词',
        texts: negativeFixedTagTexts,
      ),
      PromptTokenCountBreakdownGroup(label: '角色负面', texts: extraTexts),
    ],
  );
}

/// 固定参数模型只发送固定 UC 预设，用户与角色负面词都不参与计数。
PromptTokenCountPayload _buildFixedNegativeTokenCountPayload({
  required String prompt,
  required String model,
  required int ucPreset,
}) {
  final effectiveNegativePrompt = buildPromptSemanticsSnapshot(
    prompt: prompt,
    negativePrompt: '',
    model: model,
    qualityToggle: false,
    ucPreset: ucPreset,
  ).effectiveNegativePrompt;
  return PromptTokenCountPayload(
    mainText: effectiveNegativePrompt,
    breakdown: [
      PromptTokenCountBreakdownGroup(
        label: '负面预设',
        texts: [effectiveNegativePrompt],
      ),
    ],
  );
}
