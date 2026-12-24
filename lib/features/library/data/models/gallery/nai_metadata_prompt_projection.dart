import '../../../../../core/constants/api_constants.dart';
import '../../../../prompt/utils/nai_prompt_parser.dart';
import 'nai_image_metadata.dart';

/// 单行复制保留主提示词和各角色的边界，不改写片段内部的权重语法。
String inlinePromptWithRoles(String main, Iterable<String> roles) {
  final text = StringBuffer(main.trim());
  for (final role in roles) {
    final prompt = role.trim();
    if (prompt.isEmpty) continue;
    if (text.isNotEmpty) text.write(' ');
    text.write('| $prompt');
  }
  return text.toString();
}

/// 判定 [source] 从 [start] 起是否逐段等于 [expected]（trim 后大小写不敏感）。
///
/// 固定词的剥离与回填必须共用这一条规则，否则会出现"判定说能剥、实际没剥"。
bool promptSegmentsMatchAt(
  List<String> source,
  List<String> expected,
  int start,
) {
  if (expected.isEmpty ||
      start < 0 ||
      start + expected.length > source.length) {
    return false;
  }
  for (var offset = 0; offset < expected.length; offset++) {
    if (NaiPromptParser.normalizeSegment(source[start + offset]) !=
        NaiPromptParser.normalizeSegment(expected[offset])) {
      return false;
    }
  }
  return true;
}

/// Projects imported metadata into prompt text and reusable image references.
///
/// This keeps display/copy policy separate from the persisted Hive/Freezed
/// record while preserving the model's compatibility getters.
class NaiMetadataPromptProjection {
  const NaiMetadataPromptProjection(this.metadata);

  final NaiImageMetadata metadata;

  bool get hasData =>
      (metadata.software == 'ComfyUI' &&
          (metadata.source != null ||
              metadata.model != null ||
              metadata.steps != null ||
              metadata.sampler != null)) ||
      metadata.prompt.isNotEmpty ||
      metadata.negativePrompt.isNotEmpty ||
      metadata.characterPrompts.isNotEmpty ||
      metadata.characterNegativePrompts.isNotEmpty ||
      metadata.characterInfos.isNotEmpty ||
      metadata.seed != null ||
      metadata.preciseReferenceImages.isNotEmpty;

  bool get hasRecordedTransparentBackgroundTag =>
      metadata.transparentBackground == true &&
      NaiPromptParser.splitSegments(metadata.prompt).any(
        (tag) =>
            tag.trim().toLowerCase() ==
            QualityTags.transparentBackgroundTag.toLowerCase(),
      );

  int get characterCount => [
    metadata.characterPrompts.length,
    metadata.characterNegativePrompts.length,
    metadata.characterInfos.length,
  ].reduce((left, right) => left > right ? left : right);

  bool get hasCharacters => Iterable<int>.generate(characterCount)
      .any((index) => characterPositive(index).trim().isNotEmpty);

  String characterPositive(int index) {
    final prompt = metadata.characterPrompts.elementAtOrNull(index) ?? '';
    if (prompt.trim().isNotEmpty) return prompt;
    return metadata.characterInfos.elementAtOrNull(index)?.prompt ?? prompt;
  }

  String characterNegative(int index) {
    final prompt =
        metadata.characterNegativePrompts.elementAtOrNull(index) ?? '';
    if (prompt.trim().isNotEmpty) return prompt;
    return metadata.characterInfos.elementAtOrNull(index)?.negativePrompt ??
        prompt;
  }

  bool get needsSeparateTransparencyTag =>
      hasRecordedTransparentBackgroundTag &&
      !metadata.qualityTags.any(
        (tag) =>
            tag.trim().toLowerCase() ==
            QualityTags.transparentBackgroundTag.toLowerCase(),
      );

  bool get hasSeparatedFields =>
      metadata.fixedPrefixTags.isNotEmpty ||
      metadata.fixedSuffixTags.isNotEmpty ||
      metadata.fixedNegativePrefixTags.isNotEmpty ||
      metadata.fixedNegativeSuffixTags.isNotEmpty ||
      metadata.qualityTags.isNotEmpty ||
      metadata.transparentBackground == true ||
      metadata.characterInfos.isNotEmpty ||
      metadata.preciseReferenceImages.isNotEmpty;

  String get mainPrompt {
    if (!hasSeparatedFields) return metadata.prompt;

    final mainTags = _splitPromptSegments(metadata.prompt);
    _removeLeadingSegments(
      mainTags,
      _splitPromptEntries(metadata.fixedPrefixTags),
    );
    _removeTrailingSegments(
      mainTags,
      _splitPromptEntries(metadata.qualityTags),
    );
    if (needsSeparateTransparencyTag) {
      _removeTrailingSegments(mainTags, const [
        QualityTags.transparentBackgroundTag,
      ]);
    }
    _removeTrailingSegments(
      mainTags,
      _splitPromptEntries(metadata.fixedSuffixTags),
    );
    return mainTags.join(', ');
  }

  String get promptWithoutFixedTags => buildPositivePromptSelection(
    includeMainPrompt: true,
    includeCharacterPrompts: false,
    includeQualityTags: true,
    includeFixedTags: false,
  );

  /// 发送时 UC 预设拼在最外层：`[预设][固定前缀][主负面][固定后缀]`，
  /// 识别负向固定词前必须先拆掉预设。
  UcPresetSplit get negativePresetSplit {
    final ucPreset = metadata.ucPreset;
    if (ucPreset == null) {
      // 别的渠道生成的图可能不记录预设档位：按开头文字反推，否则负向固定词对不齐开头。
      return UcPresets.splitLeadingPreset(metadata.negativePrompt);
    }
    return UcPresets.splitPresetByInt(
      metadata.negativePrompt,
      metadata.importableModel,
      ucPreset,
    );
  }

  /// 不含 UC 预设与负向固定词的负面，与正面的 [mainPrompt] 对应。
  String get mainNegativePrompt {
    final body = negativePresetSplit.body;
    final prefix = _splitPromptEntries(metadata.fixedNegativePrefixTags);
    final suffix = _splitPromptEntries(metadata.fixedNegativeSuffixTags);
    if (prefix.isEmpty && suffix.isEmpty) return body;

    final tags = _splitPromptSegments(body);
    _removeLeadingSegments(tags, prefix);
    _removeTrailingSegments(tags, suffix);
    return tags.join(', ');
  }

  String get fullPrompt => _appendCharacterPrompts(metadata.prompt);

  String get fullPromptWithoutFixedTags => buildPositivePromptSelection(
    includeMainPrompt: true,
    includeCharacterPrompts: true,
    includeQualityTags: true,
    includeFixedTags: false,
  );

  String buildPositivePromptSelection({
    required bool includeMainPrompt,
    required bool includeCharacterPrompts,
    required bool includeQualityTags,
    required bool includeFixedTags,
  }) {
    final tags = <String>[];
    if (includeFixedTags) tags.addAll(metadata.fixedPrefixTags);

    final body = hasSeparatedFields ? mainPrompt : metadata.prompt.trim();
    if (includeMainPrompt && body.isNotEmpty) tags.add(body);

    if (includeFixedTags) tags.addAll(metadata.fixedSuffixTags);
    if (includeQualityTags) {
      if (needsSeparateTransparencyTag) {
        tags.add(QualityTags.transparentBackgroundTag);
      }
      tags.addAll(metadata.qualityTags);
    }

    var result = tags
        .map((tag) => tag.trim())
        .where((tag) => tag.isNotEmpty)
        .join(', ');
    if (includeCharacterPrompts) {
      result = _appendCharacterPrompts(result);
    }
    return result;
  }

  String _appendCharacterPrompts(String basePrompt) {
    final buffer = StringBuffer(basePrompt);
    for (var index = 0; index < characterCount; index++) {
      final characterPrompt = characterPositive(index).trim();
      if (characterPrompt.isEmpty) continue;
      if (buffer.isNotEmpty) {
        buffer
          ..writeln()
          ..writeln();
      }
      buffer
        ..write('| ')
        ..write(characterPrompt);
    }
    return buffer.toString();
  }

  String get displayNegativePrompt => metadata.negativePrompt;

  String get sizeString {
    if (metadata.width != null && metadata.height != null) {
      return '${metadata.width} x ${metadata.height}';
    }
    return '';
  }

  String get displaySampler {
    final sampler = metadata.sampler;
    if (sampler == null) return '';
    return sampler
        .replaceAll('k_', '')
        .replaceAll('_', ' ')
        .split(' ')
        .where((word) => word.isNotEmpty)
        .map((word) => '${word[0].toUpperCase()}${word.substring(1)}')
        .join(' ');
  }

  static List<String> _splitPromptSegments(String text) =>
      NaiPromptParser.splitSegments(text);

  static List<String> _splitPromptEntries(List<String> entries) =>
      entries.expand(_splitPromptSegments).toList();

  static void _removeLeadingSegments(
    List<String> source,
    List<String> expected,
  ) {
    if (!promptSegmentsMatchAt(source, expected, 0)) return;
    source.removeRange(0, expected.length);
  }

  static void _removeTrailingSegments(
    List<String> source,
    List<String> expected,
  ) {
    final offset = source.length - expected.length;
    if (!promptSegmentsMatchAt(source, expected, offset)) return;
    source.removeRange(offset, source.length);
  }
}
