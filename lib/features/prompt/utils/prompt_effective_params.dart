import '../../../core/constants/api_constants.dart';
import '../../generation/data/models/image/image_params.dart';
import 'prompt_edit_document.dart';

/// 执行、重试和预览只取显式文本与通用预设。旧记录的专项偏好保留在原对象中，
/// 模型强制参数仍在请求适配时由 resolveFixedSettings 决定。
ImageParams effectivePromptParams(ImageParams params) => params.copyWith(
  qualityToggle: false,
  ucPreset: UcPresets.noneApiValue,
  transparentBackground: false,
  omitQualityTagHint: true,
  omitUcPresetTagHint: true,
  prompt: PromptEditDocument.effectiveText(params.prompt),
  negativePrompt: PromptEditDocument.effectiveText(params.negativePrompt),
  characters: params.characters
      .map(
        (character) => character.copyWith(
          prompt: PromptEditDocument.effectiveText(character.prompt),
          negativePrompt: PromptEditDocument.effectiveText(
            character.negativePrompt,
          ),
        ),
      )
      .toList(growable: false),
);
