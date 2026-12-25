import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_ce_flutter/hive_ce_flutter.dart';
import 'package:nai_launcher/core/constants/api_constants.dart' as api;
import 'package:nai_launcher/core/constants/storage_keys.dart';
import 'package:nai_launcher/core/enums/image_model_mode.dart';
import 'package:nai_launcher/features/prompt/services/prompt_token_counter_service.dart';
import 'package:nai_launcher/infrastructure/storage/local_storage_service.dart';
import 'package:nai_launcher/features/prompt/data/models/fixed_tag/fixed_tag_entry.dart';
import 'package:nai_launcher/features/prompt/data/models/fixed_tag/fixed_tag_link.dart';
import 'package:nai_launcher/features/prompt/data/models/fixed_tag/fixed_tag_prompt_type.dart';
import 'package:nai_launcher/features/prompt/data/models/prompt/prompt_preset_mode.dart';
import 'package:nai_launcher/features/prompt/providers/fixed_tags_provider.dart';
import 'package:nai_launcher/features/generation/providers/generation/generation_params_notifier.dart';
import 'package:nai_launcher/features/prompt/providers/prompt_token_counter_provider.dart';
import 'package:nai_launcher/features/prompt/providers/quality_preset_provider.dart';
import 'package:nai_launcher/features/prompt/providers/uc_preset_provider.dart';
import 'package:nai_launcher/features/prompt/utils/prompt_preset_import_utils.dart';

import '../../helpers/memory_local_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory hiveTempDir;

  setUpAll(() async {
    hiveTempDir = await Directory.systemTemp.createTemp(
      'prompt_token_counter_provider_test_',
    );
    Hive.init(hiveTempDir.path);
    await Hive.openBox(StorageKeys.settingsBox);
    await Hive.openBox(StorageKeys.fixedTagsBox);
  });

  tearDownAll(() async {
    await Hive.close();
    if (await hiveTempDir.exists()) {
      await hiveTempDir.delete(recursive: true);
    }
  });

  tearDown(() async {
    await Hive.box(StorageKeys.settingsBox).clear();
    await Hive.box(StorageKeys.fixedTagsBox).clear();
  });

  group('buildPromptTokenCountPayload', () {
    test(
      'positive payload should count explicit words, pinned tags and enabled characters',
      () {
        final payload = buildPromptTokenCountPayload(
          target: PromptTokenCountTarget.positive,
          prompt: '<hero>',
          negativePrompt: '<bad>',
          model: 'nai-diffusion-4-5-full',
          fixedTagsState: FixedTagsState(
            entries: [
              FixedTagEntry.create(
                name: 'prefix',
                content: 'year 2025',
                position: FixedTagPosition.prefix,
                sortOrder: 0,
              ),
              FixedTagEntry.create(
                name: 'suffix',
                content: 'cinematic lighting',
                position: FixedTagPosition.suffix,
                sortOrder: 1,
              ),
            ],
          ),
          resolveAliases: _resolveAliases,
        );

        expect(
          payload.mainText,
          equals('year 2025, 1girl, cinematic lighting'),
        );
        expect(payload.extraTexts, isEmpty);
        expect(
          payload.breakdown.map((item) => item.label).toList(),
          equals(['提示词', '固定词']),
        );
      },
    );

    test(
      'negative payload should count explicit negatives and pinned tags',
      () {
        final payload = buildPromptTokenCountPayload(
          target: PromptTokenCountTarget.negative,
          prompt: '<hero>',
          negativePrompt: '<bad>',
          model: 'nai-diffusion-4-5-full',
          fixedTagsState: FixedTagsState(
            entries: [
              FixedTagEntry.create(
                name: 'negative-prefix',
                content: 'bad anatomy',
                position: FixedTagPosition.prefix,
                promptType: FixedTagPromptType.negative,
                sortOrder: 0,
              ),
              FixedTagEntry.create(
                name: 'negative-suffix',
                content: 'text',
                position: FixedTagPosition.suffix,
                promptType: FixedTagPromptType.negative,
                sortOrder: 1,
              ),
            ],
          ),
          resolveAliases: _resolveAliases,
        );

        expect(payload.mainText, equals('bad anatomy, bad hands, text'));
        expect(payload.extraTexts, isEmpty);
        expect(
          payload.breakdown.map((item) => item.label).toList(),
          equals(['负面提示词', '负面固定词']),
        );
      },
    );

    test('positive V5 payload should count the generated text block', () {
      final payload = buildPromptTokenCountPayload(
        target: PromptTokenCountTarget.positive,
        prompt: 'chinese text, "圣女"',
        negativePrompt: '',
        model: api.ImageModels.animeDiffusionV5Curated,
        fixedTagsState: const FixedTagsState(),
        characters: const [],
        resolveAliases: _resolveAliases,
      );

      expect(payload.mainText, 'chinese text, "圣女", teXt: 圣女');
      expect(payload.breakdown.map((item) => item.label), contains('文字转录'));
    });

    test('positive payload should include the effective enhance prompt', () {
      final payload = buildPromptTokenCountPayload(
        target: PromptTokenCountTarget.positive,
        prompt: '1girl',
        negativePrompt: '',
        model: api.ImageModels.animeDiffusionV45Full,
        fixedTagsState: const FixedTagsState(),
        isEnhanceRequest: true,
        characters: const [],
        resolveAliases: _resolveAliases,
      );

      expect(
        payload.mainText,
        equals(
          '1girl'
          ', -2::upscaled, blurry::,',
        ),
      );
    });
  });

  group('metadata prompt preset import', () {
    test('should apply imported preset fields to the new providers', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      applyQualityToggle(container.read, false);
      applyImportedUcPreset(
        container.read,
        api.UcPresets.toApiValue(api.UcPresetType.humanFocus),
      );

      expect(
        container.read(qualityPresetNotifierProvider).mode,
        PromptPresetMode.none,
      );
      expect(
        container.read(ucPresetNotifierProvider).presetType,
        api.UcPresetType.humanFocus,
      );

      applyQualityToggle(container.read, true);
      applyImportedUcPreset(container.read, api.UCPresets.furryFocus);

      expect(
        container.read(qualityPresetNotifierProvider).mode,
        PromptPresetMode.naiDefault,
      );
      expect(
        container.read(ucPresetNotifierProvider).presetType,
        api.UcPresetType.furryFocus,
      );
    });

    test(
      'should preserve the Light tier across a custom preset round trip',
      () {
        final container = ProviderContainer();
        addTearDown(container.dispose);
        final notifier = container.read(qualityPresetNotifierProvider.notifier);

        notifier.setNaiTier(api.QualityTags.lightTier);
        notifier.setCustomEntry('custom-quality');

        expect(
          container.read(qualityPresetNotifierProvider).naiTierId,
          api.QualityTags.lightTier,
        );
        expect(
          container.read(qualityPresetNotifierProvider).mode,
          PromptPresetMode.custom,
        );

        notifier.removeCustomEntry('custom-quality');

        expect(
          container.read(qualityPresetNotifierProvider).mode,
          PromptPresetMode.naiDefault,
        );
        expect(
          container.read(qualityPresetNotifierProvider).naiTierId,
          api.QualityTags.lightTier,
        );
        expect(
          container.read(generationParamsNotifierProvider).qualityTier,
          api.QualityTags.lightTier,
        );
      },
    );
  });

  group('FixedTagsState link helpers', () {
    test('should resolve linked endpoints and mismatched enabled state', () {
      final positive = FixedTagEntry.create(
        name: 'character',
        content: '1girl',
      );
      final negative = FixedTagEntry.create(
        name: 'character-negative',
        content: 'bad anatomy',
        enabled: false,
        promptType: FixedTagPromptType.negative,
      );
      final link = FixedTagLink.create(
        positiveEntryId: positive.id,
        negativeEntryId: negative.id,
      );
      final state = FixedTagsState(
        entries: [positive, negative],
        links: [link],
      );

      expect(state.linkedNegativesOf(positive.id), equals([negative]));
      expect(state.linkedPositivesOf(negative.id), equals([positive]));
      expect(state.isMismatched(link), isTrue);
      expect(
        FixedTagLink.fromJson(link.toJson()).negativeEntryId,
        equals(negative.id),
      );
    });

    test('notifier should undo and redo link creation', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(fixedTagsNotifierProvider.notifier);

      final positive = await notifier.addEntry(
        name: 'character',
        content: '1girl',
      );
      final negative = await notifier.addEntry(
        name: 'character-negative',
        content: 'bad anatomy',
        promptType: FixedTagPromptType.negative,
      );

      await notifier.createLink(
        positiveEntryId: positive.id,
        negativeEntryId: negative.id,
      );
      expect(container.read(fixedTagsNotifierProvider).links, hasLength(1));

      await notifier.undo();
      expect(container.read(fixedTagsNotifierProvider).links, isEmpty);

      await notifier.redo();
      expect(container.read(fixedTagsNotifierProvider).links, hasLength(1));
    });
  });

  test('Enhance 请求状态变化会触发正面 token 重新计算', () async {
    final encoder = _FakePromptTokenEncoder();
    final service = PromptTokenCounterService(encoder: encoder);
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWith((ref) {
          return _TestLocalStorageService();
        }),
        promptTokenCounterServiceProvider.overrideWith((ref) async => service),
      ],
    );
    addTearDown(container.dispose);

    await container.read(
      promptTokenUsageProvider(PromptTokenCountTarget.positive).future,
    );
    final initialCallCount = encoder.inputs.length;

    container
        .read(generationParamsNotifierProvider.notifier)
        .updateIsEnhanceRequest(true);
    await container.read(
      promptTokenUsageProvider(PromptTokenCountTarget.positive).future,
    );

    expect(encoder.inputs.length, greaterThan(initialCallCount));
  });

  test('连续输入期间不重复计数，最后一次修改停顿 400ms 才计数', () {
    fakeAsync((time) {
      final encoder = _FakePromptTokenEncoder();
      final service = PromptTokenCounterService(encoder: encoder);
      final container = ProviderContainer(
        overrides: [
          localStorageServiceProvider.overrideWith((ref) {
            // 虚拟时钟只驱动输入和计数，提示词持久化也使用内存。
            return MemoryLocalStorage()
              ..values[StorageKeys.defaultModel] =
                  api.ImageModels.animeDiffusionV45Full
              ..values[StorageKeys.lastPrompt] = '1girl';
          }),
          promptTokenCounterServiceProvider.overrideWith(
            (ref) async => service,
          ),
        ],
      );
      try {
        final usage = promptTokenUsageProvider(PromptTokenCountTarget.positive);
        container.listen(usage, (_, _) {});
        final params = container.read(
          generationParamsNotifierProvider.notifier,
        );

        void type(String value) {
          params.updatePrompt(value);
          expect(
            container.read(generationParamsNotifierProvider).prompt,
            value,
          );
        }

        const debounce = Duration(milliseconds: 400);
        time.elapse(debounce);
        expect(container.read(usage).requireValue, isNotNull);
        final beforeSingle = encoder.inputs.length;
        type('1girl, solo');
        time.elapse(debounce);
        expect(container.read(usage).requireValue, isNotNull);
        final singleComputation = encoder.inputs.length - beforeSingle;
        expect(singleComputation, greaterThan(0));

        final beforeBurst = encoder.inputs.length;
        for (final prompt in const ['1boy', '1boy, s', '1boy, so']) {
          type(prompt);
          time.elapse(const Duration(milliseconds: 100));
        }
        time.elapse(const Duration(milliseconds: 299));
        expect(encoder.inputs.length, beforeBurst);
        time.elapse(const Duration(milliseconds: 1));
        expect(container.read(usage).requireValue, isNotNull);

        final counted = encoder.inputs.skip(beforeBurst);
        expect(counted, hasLength(singleComputation));
        expect(counted, contains(contains('1boy, so')));
      } finally {
        container.dispose();
      }
    });
  });

  group('buildPromptTokenCountPayload effort and furry mode', () {
    test('furry mode counts the dataset prefix as its own breakdown row', () {
      final payload = buildPromptTokenCountPayload(
        target: PromptTokenCountTarget.positive,
        prompt: 'wolf',
        negativePrompt: '',
        model: api.ImageModels.animeDiffusionV5Full,
        fixedTagsState: const FixedTagsState(),
        modelMode: ImageModelMode.furry,
        characters: const [],
        resolveAliases: (text) => text,
      );

      expect(payload.mainText, 'fur dataset, wolf');
      final row = payload.breakdown.singleWhere(
        (item) => item.label == '数据集标签',
      );
      expect(row.texts, ['fur dataset']);
    });

    test('a hand-written dataset tag is not counted twice', () {
      final payload = buildPromptTokenCountPayload(
        target: PromptTokenCountTarget.positive,
        prompt: 'fur dataset, wolf',
        negativePrompt: '',
        model: api.ImageModels.animeDiffusionV5Full,
        fixedTagsState: const FixedTagsState(),
        modelMode: ImageModelMode.furry,
        characters: const [],
        resolveAliases: (text) => text,
      );

      expect(payload.mainText, 'fur dataset, wolf');
      expect(
        payload.breakdown.map((item) => item.label),
        isNot(contains('数据集标签')),
      );
    });

    test('medium counts only the fixed UC preset as the negative prompt', () {
      final payload = buildPromptTokenCountPayload(
        target: PromptTokenCountTarget.negative,
        prompt: '1girl',
        negativePrompt: 'bad hands',
        model: api.ImageModels.animeDiffusionV5FullMedium,
        fixedTagsState: FixedTagsState(
          entries: [
            FixedTagEntry.create(
              name: 'negative-prefix',
              content: 'bad anatomy',
              position: FixedTagPosition.prefix,
              promptType: FixedTagPromptType.negative,
              sortOrder: 0,
            ),
          ],
        ),
        resolveAliases: (text) => text,
      );
      final heavy = api.UcPresets.v5Presets[api.UcPresetType.heavy];

      expect(payload.mainText, heavy);
      expect(payload.extraTexts, isEmpty);
      expect(payload.breakdown.single.label, '负面预设');
    });
  });
}

String _resolveAliases(String text) {
  return text
      .replaceAll('<hero>', '1girl')
      .replaceAll('<dress>', 'blue dress')
      .replaceAll('<cape>', 'red cape')
      .replaceAll('<bad>', 'bad hands')
      .replaceAll('<charBad>', 'extra fingers');
}

class _FakePromptTokenEncoder implements PromptTokenEncoder {
  final inputs = <String>[];

  @override
  Future<int> countTokens(String text) async {
    inputs.add(text);
    return text.isEmpty ? 0 : 1;
  }
}

class _TestLocalStorageService extends LocalStorageService {
  @override
  String getLastPrompt() => '1girl';

  @override
  String getLastNegativePrompt() => 'bad hands';

  @override
  String getDefaultModel() => 'nai-diffusion-4-5-full';

  @override
  String getDefaultSampler() => 'k_euler_ancestral';

  @override
  int getDefaultSteps() => 28;

  @override
  double getDefaultScale() => 5.0;

  @override
  int getDefaultWidth() => 832;

  @override
  int getDefaultHeight() => 1216;

  @override
  bool getLastSmea() => false;

  @override
  bool getLastSmeaDyn() => false;

  @override
  double getLastCfgRescale() => 0.0;

  @override
  String getLastNoiseSchedule() => 'native';

  @override
  bool getSeedLocked() => false;

  @override
  int? getLockedSeedValue() => null;
}
