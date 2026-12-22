import '../../../core/constants/api_constants.dart';
import '../../../core/constants/model_capabilities.dart';
import '../../../core/enums/image_model_mode.dart';
import '../../character/utils/character_center_resolver.dart';
import '../../generation/data/models/image/image_params.dart';
import '../../generation/utils/novelai_auto_text.dart';
import '../../generation/utils/novelai_dataset_prefix.dart';
import 'prompt_edit_document.dart';

/// 提示词语义快照
///
/// - basePrompt/baseNegativePrompt: 结构化元数据中保留的基础文本
/// - effectivePrompt/effectiveNegativePrompt: 当前实际送给模型时的等效文本
class PromptSemanticsSnapshot {
  const PromptSemanticsSnapshot({
    required this.basePrompt,
    required this.baseNegativePrompt,
    required this.effectivePrompt,
    required this.effectiveNegativePrompt,
    this.autoTextBlock,
  });

  final String basePrompt;
  final String baseNegativePrompt;
  final String effectivePrompt;
  final String effectiveNegativePrompt;
  final String? autoTextBlock;
}

/// 提交与原文计数使用相同的模型适配和角色坐标。
PromptSemanticsSnapshot requestPromptSemantics(ImageParams params) {
  return buildPromptSemanticsSnapshot(
    prompt: params.prompt,
    negativePrompt: params.negativePrompt,
    model: ImageModels.resolveBaseModel(params.model),
    qualityToggle: params.qualityToggle,
    ucPreset: params.ucPreset,
    isEnhanceRequest: params.shouldApplyEnhancePromptAddition,
    transparentBackground: params.transparentBackground,
    qualityTier: params.qualityTier,
    characters: List.generate(params.characters.length, (index) {
      final character = params.characters[index];
      final center = CharacterCenterResolver.resolve(
        character,
        index: index,
        total: params.characters.length,
        useCoords: params.useCoords,
      );
      return NovelAiAutoTextCharacter(
        prompt: character.prompt,
        centerX: center.x,
        centerY: center.y,
      );
    }, growable: false),
    useCoords: params.useCoords,
    modelMode: params.modelMode,
  );
}

PromptSemanticsSnapshot buildPromptSemanticsSnapshot({
  required String prompt,
  required String negativePrompt,
  required String model,
  required bool qualityToggle,
  required int ucPreset,
  bool isEnhanceRequest = false,
  bool transparentBackground = false,
  String qualityTier = QualityTags.standardTier,
  List<NovelAiAutoTextCharacter> characters = const [],
  bool useCoords = false,
  ImageModelMode modelMode = ImageModelMode.anime,
}) {
  final basePrompt = prompt;
  final baseNegativePrompt = negativePrompt;
  prompt = PromptEditDocument.effectiveText(prompt);
  negativePrompt = PromptEditDocument.effectiveText(negativePrompt);
  characters = characters
      .map(
        (character) => NovelAiAutoTextCharacter(
          prompt: PromptEditDocument.effectiveText(character.prompt),
          centerX: character.centerX,
          centerY: character.centerY,
          enabled: character.enabled,
        ),
      )
      .toList(growable: false);
  final capabilities = ModelCapabilityRegistry.of(model);
  var effectivePrompt = QualityTags.applySuffix(
    prompt,
    QualityTags.composeSuffix(
      model,
      qualityToggle: qualityToggle,
      transparentBackground:
          transparentBackground && capabilities.supportsTransparentBackground,
      qualityTier: qualityTier,
    ),
    capabilities,
  );
  if (isEnhanceRequest && capabilities.supportsEnhancePromptAdd) {
    effectivePrompt = EnhanceLevels.applyPromptAddition(effectivePrompt);
  }

  String? autoTextBlock;
  if (capabilities.supportsAutoText) {
    autoTextBlock = NovelAiAutoText.buildBlock(
      effectivePrompt,
      characters: characters,
      useCoords: useCoords,
    );
    effectivePrompt = NovelAiAutoText.apply(
      effectivePrompt,
      characters: characters,
      useCoords: useCoords,
    );
  }
  effectivePrompt = NovelAiDatasetPrefix.apply(
    effectivePrompt,
    mode: modelMode,
    capabilities: capabilities,
  );

  final effectiveNegativePrompt = UcPresets.applyPresetWithNsfwCheck(
    negativePrompt,
    prompt,
    model,
    ucPreset,
  );

  return PromptSemanticsSnapshot(
    basePrompt: basePrompt,
    baseNegativePrompt: baseNegativePrompt,
    effectivePrompt: effectivePrompt,
    effectiveNegativePrompt: effectiveNegativePrompt,
    autoTextBlock: autoTextBlock,
  );
}
