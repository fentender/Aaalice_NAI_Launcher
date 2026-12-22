import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/features/generation/data/models/image/image_params.dart';
import 'package:nai_launcher/features/prompt/data/models/fixed_tag/fixed_tag_usage_snapshot.dart';
import 'package:nai_launcher/features/generation/providers/generation/generation_request_preparation_service.dart';

void main() {
  test(
    'disabled aliases never reach expansion and request snapshots retain only active content',
    () async {
      final expanded = <String>[];
      final service = GenerationRequestPreparationService(
        GenerationPreparationDependencies(
          prompt: GenerationPromptPreparation(
            randomModeEnabled: false,
            generateAndApplyRandomPrompt: (_) async => '',
            resolveAliases: (source) {
              expanded.add(source);
              return source;
            },
            applyFixedPositiveTags: (source) => '$source, /*disabled:fixed*/',
            applyFixedNegativeTags: (source) => source,
            fixedTagUsageSnapshot: const FixedTagUsageSnapshot(),
          ),
          characters: GenerationCharacterPreparation(
            read: (_) => const CharacterPreparationSnapshot(
              characters: [
                CharacterPrompt(
                  prompt: 'girl, /*disabled:hat*/',
                  negativePrompt: '/*disabled:bad*/',
                ),
              ],
              useCoords: false,
            ),
          ),
          vibes: GenerationVibePreparation(prepare: (params) async => params),
          focused: GenerationFocusedPreparation(
            read: () => const GenerationFocusedSnapshot(
              enabled: false,
              minimumContextMegaPixels: 0,
            ),
          ),
        ),
      );
      const original = ImageParams(
        transparentBackground: true,
        qualityToggle: true,
        ucPreset: 1,
        prompt: 'cat, /*disabled:<random:secret1,secret2>*/',
        negativePrompt: 'bad, /*disabled:noise*/',
      );
      final prepared = await service.prepareInitial(original);
      expect(expanded, ['cat', 'bad']);
      expect(prepared.params.prompt, 'cat');
      expect(prepared.params.negativePrompt, 'bad');
      expect(prepared.params.characters.single.prompt, 'girl');
      expect(prepared.params.characters.single.negativePrompt, '');
      expect(original.prompt, contains('/*disabled:'));
      expect(original.transparentBackground, isTrue);
      for (final request in [
        prepared.params,
        await service.prepareSubsequentBatch(original),
      ]) {
        expect(request.qualityToggle, isFalse);
        expect(request.transparentBackground, isFalse);
        expect(request.ucPreset, 3);
        expect(request.omitQualityTagHint, isTrue);
        expect(request.omitUcPresetTagHint, isTrue);
      }
    },
  );
  test(
    'ordinary library alias insertion submits only its positive portion',
    () async {
      final service = GenerationRequestPreparationService(
        GenerationPreparationDependencies(
          prompt: GenerationPromptPreparation(
            randomModeEnabled: false,
            generateAndApplyRandomPrompt: (_) async => '',
            resolveAliases: (prompt) => prompt == '<alice>'
                ? 'girl, blue eyes, negative(red hair, glasses)'
                : prompt,
            applyFixedPositiveTags: (prompt) =>
                '$prompt, negative(fixed literal)',
            applyFixedNegativeTags: (prompt) => prompt,
            fixedTagUsageSnapshot: const FixedTagUsageSnapshot(),
          ),
          characters: GenerationCharacterPreparation(
            read: (_) => const CharacterPreparationSnapshot(
              characters: [],
              useCoords: false,
            ),
          ),
          vibes: GenerationVibePreparation(prepare: (params) async => params),
          focused: GenerationFocusedPreparation(
            read: () => const GenerationFocusedSnapshot(
              enabled: false,
              minimumContextMegaPixels: 0,
            ),
          ),
        ),
      );

      final result = await service.prepareInitial(
        const ImageParams(prompt: '<alice>', negativePrompt: 'global uc'),
      );

      expect(result.params.prompt, 'girl, blue eyes, negative(fixed literal)');
      expect(result.params.negativePrompt, 'global uc');
      expect(result.params.prompt, isNot(contains('red hair')));
      expect(result.params.prompt, isNot(contains('glasses')));
    },
  );
}
