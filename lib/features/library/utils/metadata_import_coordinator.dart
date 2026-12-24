import '../../prompt/data/models/fixed_tag/fixed_tag_entry.dart';
import '../../prompt/data/models/fixed_tag/fixed_tag_prompt_type.dart';
import '../../prompt/data/models/fixed_tag/fixed_tag_usage_snapshot.dart';
import '../data/models/gallery/nai_image_metadata.dart';
import '../data/models/metadata/metadata_import_options.dart';
import '../../../l10n/app_localizations.dart';
import '../../prompt/providers/fixed_tags_provider.dart';
import '../../generation/providers/image_generation_provider.dart';
import '../../prompt/providers/quality_preset_provider.dart';
import 'metadata_import_applier.dart';
import '../../prompt/utils/fixed_tag_import_resolution.dart';
import '../../prompt/utils/prompt_preset_import_utils.dart';

typedef CharacterAppendCounts = ({int added, int skipped, int limit});

class MetadataImportOutcome {
  const MetadataImportOutcome(this.appliedCount, {this.characterAppend})
    : characterConflictLimit = null,
      existingCharacterCount = null;

  const MetadataImportOutcome.characterConflict(
    int limit, {
    this.existingCharacterCount,
  }) : appliedCount = 0,
       characterAppend = null,
       characterConflictLimit = limit;

  final int appliedCount;
  final CharacterAppendCounts? characterAppend;
  final int? characterConflictLimit;
  final int? existingCharacterCount;
}

class MetadataImportCoordinator {
  const MetadataImportCoordinator._();

  static Future<MetadataImportOutcome> apply({
    required ProviderReader read,
    required NaiImageMetadata metadata,
    required MetadataImportOptions options,
    required AppLocalizations l10n,
    FixedTagImportResolution? fixedTagResolution,
  }) async {
    final resolution =
        fixedTagResolution ??
        resolveFixedTagImport(
          metadata: metadata,
          entries: read(fixedTagsNotifierProvider).entries,
        );
    final resolvedMetadata = resolution.metadata;
    var appliedCount = _applyGenerationParams(read, resolvedMetadata, options);
    appliedCount += _applyReferenceParams(read, resolvedMetadata, options);
    appliedCount += await _applyFixedTags(
      read,
      resolvedMetadata,
      options,
      l10n,
      resolution,
    );
    return MetadataImportOutcome(appliedCount);
  }

  static int _applyGenerationParams(
    ProviderReader read,
    NaiImageMetadata metadata,
    MetadataImportOptions options,
  ) {
    final notifier = read(generationParamsNotifierProvider.notifier);
    return MetadataImportApplier.applyPromptAndGenerationParams(
      metadata: metadata,
      options: options,
      target: MetadataImportTarget(
        updatePrompt: notifier.updatePrompt,
        updateNegativePrompt: notifier.updateNegativePrompt,
        updateSeed: notifier.updateSeed,
        updateSteps: notifier.updateSteps,
        updateScale: notifier.updateScale,
        updateSize: notifier.updateSize,
        updateSampler: notifier.updateSampler,
        updateModel: (value) =>
            notifier.updateModel(value, followDefaults: false),
        updateSmea: notifier.updateSmea,
        updateSmeaDyn: notifier.updateSmeaDyn,
        updateVarietyPlus: notifier.updateVarietyPlus,
        updateNoiseSchedule: notifier.updateNoiseSchedule,
        updateCfgRescale: notifier.updateCfgRescale,
        updateQualityToggle: (value) {
          applyQualityToggle(read, value);
        },
        updateQualityTier: (value) {
          read(qualityPresetNotifierProvider.notifier).setNaiTier(value);
        },
        updateUcPreset: (value) {
          notifier.updateUcPreset(value);
          applyImportedUcPreset(read, value);
        },
        updateTransparentBackground: notifier.updateTransparentBackground,
        updateModelMode: notifier.updateModelMode,
      ),
    );
  }

  static Future<int> _applyFixedTags(
    ProviderReader read,
    NaiImageMetadata metadata,
    MetadataImportOptions options,
    AppLocalizations l10n,
    FixedTagImportResolution resolution,
  ) async {
    if (!options.importFixedTags) {
      return 0;
    }

    final scopes = <FixedTagScope>{};
    void addSelectedScopes(FixedTagPromptType promptType) {
      final isPositive = promptType == FixedTagPromptType.positive;
      if (isPositive
          ? options.importFixedPrefix
          : options.importFixedNegativePrefix) {
        scopes.add(FixedTagScope(promptType, FixedTagPosition.prefix));
      }
      if (isPositive
          ? options.importFixedSuffix
          : options.importFixedNegativeSuffix) {
        scopes.add(FixedTagScope(promptType, FixedTagPosition.suffix));
      }
    }

    FixedTagUsageSnapshot snapshot;
    if (resolution.isUnknown) {
      if (options.unknownFixedTagPolicy == UnknownFixedTagPolicy.keepCurrent) {
        return 0;
      }
      if (options.importPrompt && metadata.prompt.isNotEmpty) {
        addSelectedScopes(FixedTagPromptType.positive);
      }
      if (options.importNegativePrompt && metadata.negativePrompt.isNotEmpty) {
        addSelectedScopes(FixedTagPromptType.negative);
      }
      snapshot = const FixedTagUsageSnapshot();
    } else {
      addSelectedScopes(FixedTagPromptType.positive);
      addSelectedScopes(FixedTagPromptType.negative);
      snapshot = resolution.snapshot ?? const FixedTagUsageSnapshot();
    }
    if (scopes.isEmpty) return 0;

    await read(fixedTagsNotifierProvider.notifier).restoreUsageSnapshot(
      snapshot: snapshot,
      scopes: scopes,
      buildImageVersionName: l10n.metadataImport_imageVersionName,
    );
    return 1;
  }

  static int _applyReferenceParams(
    ProviderReader read,
    NaiImageMetadata metadata,
    MetadataImportOptions options,
  ) {
    return 0;
  }
}
