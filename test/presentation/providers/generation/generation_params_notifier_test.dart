import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce_flutter/hive_ce_flutter.dart';
import 'package:nai_launcher/core/constants/api_constants.dart';
import 'package:nai_launcher/core/constants/storage_keys.dart';
import 'package:nai_launcher/core/enums/generation_effort.dart';
import 'package:nai_launcher/core/enums/image_model_mode.dart';
import 'package:nai_launcher/infrastructure/storage/local_storage_service.dart';
import 'package:nai_launcher/features/generation/data/models/image/image_params.dart';
import 'package:nai_launcher/features/generation/providers/generation/generation_params_notifier.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory hiveTempDir;

  setUpAll(() async {
    hiveTempDir = await Directory.systemTemp.createTemp(
      'generation_params_notifier_test_',
    );
    Hive.init(hiveTempDir.path);
    await Hive.openBox(StorageKeys.settingsBox);
    await Hive.openLazyBox<dynamic>(StorageKeys.historyBox);
  });

  tearDownAll(() async {
    await Hive.close();
    if (await hiveTempDir.exists()) {
      await hiveTempDir.delete(recursive: true);
    }
  });

  tearDown(() async {
    await Hive.box(StorageKeys.settingsBox).clear();
    await Hive.lazyBox<dynamic>(StorageKeys.historyBox).clear();
  });

  test('build should use the V5 generation defaults on first use', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final params = container.read(generationParamsNotifierProvider);

    expect(params.model, ImageModels.animeDiffusionV5Full);
    expect(params.steps, 28);
    expect(params.scale, 4.0);
    expect(params.sampler, Samplers.kEulerAncestral);
  });

  test('prompt updates apply synchronously outside the build phase', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(generationParamsNotifierProvider.notifier);

    notifier
      ..updatePrompt('first')
      ..updatePrompt('second')
      ..updateNegativePrompt('negative');

    final params = container.read(generationParamsNotifierProvider);
    expect(params.prompt, 'second');
    expect(params.negativePrompt, 'negative');
  });

  test('build should preserve stored generation preferences', () async {
    final storage = LocalStorageService();
    await storage.setDefaultModel(ImageModels.animeDiffusionV45Curated);
    await storage.setDefaultSteps(31);
    await storage.setDefaultScale(6.5);
    await storage.setDefaultSampler(Samplers.kDpmpp2sAncestral);

    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(generationParamsNotifierProvider.notifier);
    var params = container.read(generationParamsNotifierProvider);

    expect(params.model, ImageModels.animeDiffusionV45Curated);
    expect(params.steps, 31);
    expect(params.scale, 6.5);
    expect(params.sampler, Samplers.kDpmpp2sAncestral);

    notifier.updateModel(
      ImageModels.animeDiffusionV5Full,
      persist: false,
      followDefaults: false,
    );
    notifier.reset();
    params = container.read(generationParamsNotifierProvider);

    expect(params.model, ImageModels.animeDiffusionV45Curated);
    expect(params.steps, 31);
    expect(params.scale, 6.5);
    expect(params.sampler, Samplers.kDpmpp2sAncestral);
  });

  test('build should restore persisted variety plus state', () async {
    final storage = LocalStorageService();
    await storage.setDefaultModel(ImageModels.animeDiffusionV45Full);
    await storage.setLastVarietyPlus(true);

    final container = ProviderContainer();
    addTearDown(container.dispose);

    final params = container.read(generationParamsNotifierProvider);

    expect(params.varietyPlus, isTrue);
  });

  test('updateVarietyPlus should persist new value', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    container
        .read(generationParamsNotifierProvider.notifier)
        .updateVarietyPlus(true);

    final storage = LocalStorageService();
    expect(storage.getLastVarietyPlus(), isTrue);
  });

  test('effort round trip keeps every setting Medium locks', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(generationParamsNotifierProvider.notifier);
    notifier.updateSteps(35);
    notifier.updateSampler(Samplers.kDpmpp2m);
    notifier.updateCfgRescale(0.3);
    notifier.updateNegativePrompt('bad hands');
    notifier.updateVarietyPlus(true);
    expect(
      container.read(generationParamsNotifierProvider).negativePrompt,
      'bad hands',
    );

    notifier.updateEffort(GenerationEffort.medium);
    var params = container.read(generationParamsNotifierProvider);
    expect(params.model, ImageModels.animeDiffusionV5FullMedium);
    expect(params.steps, 35);
    expect(params.effectiveSteps, 14);
    expect(LocalStorageService().getDefaultModel(), params.model);

    notifier.updateEffort(GenerationEffort.high);
    params = container.read(generationParamsNotifierProvider);
    expect(params.model, ImageModels.animeDiffusionV5Full);
    expect(params.steps, 35);
    expect(params.sampler, Samplers.kDpmpp2m);
    expect(params.cfgRescale, 0.3);
    expect(params.negativePrompt, 'bad hands');
    expect(params.varietyPlus, isTrue);
  });

  test('effort is ignored on models without effort levels', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(generationParamsNotifierProvider.notifier);
    notifier.updateModel(ImageModels.animeDiffusionV45Full);

    notifier.updateEffort(GenerationEffort.medium);

    expect(
      container.read(generationParamsNotifierProvider).model,
      ImageModels.animeDiffusionV45Full,
    );
  });

  test('model mode persists and survives restart and reset', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container
        .read(generationParamsNotifierProvider.notifier)
        .updateModelMode(ImageModelMode.furry);
    await Future<void>.delayed(Duration.zero);

    expect(LocalStorageService().getImageModelMode(), ImageModelMode.furry);

    final restarted = ProviderContainer();
    addTearDown(restarted.dispose);
    expect(
      restarted.read(generationParamsNotifierProvider).modelMode,
      ImageModelMode.furry,
    );
    restarted.read(generationParamsNotifierProvider.notifier).reset();
    expect(
      restarted.read(generationParamsNotifierProvider).modelMode,
      ImageModelMode.furry,
    );
  });

  test('alpha mode should default to straight and persist changes', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    expect(
      container.read(generationParamsNotifierProvider).straightAlpha,
      isTrue,
    );

    container
        .read(generationParamsNotifierProvider.notifier)
        .updateStraightAlpha(false);

    expect(
      container.read(generationParamsNotifierProvider).straightAlpha,
      isFalse,
    );
    expect(LocalStorageService().getImageStraightAlpha(), isFalse);
  });

  group('updateModel default follow-up', () {
    for (final (source, target, original, expected) in [
      (
        ImageModels.animeDiffusionV4Full,
        ImageModels.animeDiffusionV45Full,
        5.5,
        5.0,
      ),
      (ImageModels.animeDiffusionV45Full, ImageModels.v5StagingKey, 5.0, 4.0),
    ]) {
      for (final (action, scale, follow, result) in [
        ('跟随默认值', original, true, expected),
        ('保留手调值', 7.5, true, 7.5),
        ('导入时保留原值', original, false, original),
      ]) {
        test('$source → $target $action', () {
          final container = ProviderContainer();
          addTearDown(container.dispose);
          final notifier = container.read(
            generationParamsNotifierProvider.notifier,
          );
          notifier.updateModel(source);
          notifier.updateScale(scale);
          notifier.updateModel(target, followDefaults: follow);

          final params = container.read(generationParamsNotifierProvider);
          expect(params.model, target);
          expect(params.scale, result);
          if (target == ImageModels.v5StagingKey &&
              follow &&
              scale == original) {
            expect(params.steps, 28);
          }
        });
      }
    }

    test('V4 到 V4.5 保留 Variety+，切到 V5 Curated 时关闭', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(
        generationParamsNotifierProvider.notifier,
      );
      notifier.updateModel(ImageModels.animeDiffusionV4Full);
      notifier.updateVarietyPlus(true);
      notifier.updateModel(ImageModels.animeDiffusionV45Full);
      expect(
        container.read(generationParamsNotifierProvider).varietyPlus,
        isTrue,
      );

      notifier.updateModel(ImageModels.animeDiffusionV5Curated);
      expect(
        container.read(generationParamsNotifierProvider).varietyPlus,
        isFalse,
      );
    });

    test('should drop a stored Variety+ when restoring a V5 session', () async {
      // 恢复走的是 build 而不是 updateModel，存档里可能留着别的模型开的开关。
      final seed = ProviderContainer();
      final storage = seed.read(localStorageServiceProvider);
      final previousModel = storage.getDefaultModel();
      final previousVarietyPlus = storage.getLastVarietyPlus();
      addTearDown(() async {
        await storage.setDefaultModel(previousModel);
        await storage.setLastVarietyPlus(previousVarietyPlus);
        seed.dispose();
      });

      await storage.setDefaultModel(ImageModels.animeDiffusionV5Curated);
      await storage.setLastVarietyPlus(true);

      final restored = ProviderContainer();
      addTearDown(restored.dispose);

      final params = restored.read(generationParamsNotifierProvider);
      expect(params.model, ImageModels.animeDiffusionV5Curated);
      expect(params.varietyPlus, isFalse);
    });
  });

  group('updateModel per-model sampling memory', () {
    // 调过的值恰好等于另一模型的出厂值时，切回不能当成未调整。
    test('switching back keeps values that equal the other model defaults', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(
        generationParamsNotifierProvider.notifier,
      );
      notifier.updateModel(ImageModels.animeDiffusionV45Full);
      notifier.updateSteps(28);
      notifier.updateScale(4.0);

      notifier.updateModel(ImageModels.animeDiffusionV5Full);
      notifier.updateModel(ImageModels.animeDiffusionV45Full);

      final params = container.read(generationParamsNotifierProvider);
      expect(params.steps, 28);
      expect(params.scale, 4.0);
    });

    test('each model restores its own sampling params', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(
        generationParamsNotifierProvider.notifier,
      );
      notifier
        ..updateSteps(35)
        ..updateScale(3.5)
        ..updateCfgRescale(0.2)
        ..updateSampler(Samplers.kDpmpp2m)
        ..updateNoiseSchedule(NoiseSchedules.exponential);

      notifier.updateModel(ImageModels.animeDiffusionV45Full);
      notifier
        ..updateSteps(30)
        ..updateScale(6.0)
        ..updateCfgRescale(0.0)
        ..updateSampler(Samplers.kEuler)
        ..updateNoiseSchedule(NoiseSchedules.karras);

      notifier.updateModel(ImageModels.animeDiffusionV5Full);
      var params = container.read(generationParamsNotifierProvider);
      expect(params.steps, 35);
      expect(params.scale, 3.5);
      expect(params.cfgRescale, 0.2);
      expect(params.sampler, Samplers.kDpmpp2m);
      expect(params.noiseSchedule, NoiseSchedules.exponential);
      final storage = LocalStorageService();
      expect(storage.getDefaultSteps(), 35);
      expect(storage.getDefaultScale(), 3.5);
      expect(storage.getLastCfgRescale(), 0.2);
      expect(storage.getDefaultSampler(), Samplers.kDpmpp2m);
      expect(storage.getLastNoiseSchedule(), NoiseSchedules.exponential);

      notifier.updateModel(ImageModels.animeDiffusionV45Full);
      params = container.read(generationParamsNotifierProvider);
      expect(params.steps, 30);
      expect(params.scale, 6.0);
      expect(params.cfgRescale, 0.0);
      expect(params.sampler, Samplers.kEuler);
      expect(params.noiseSchedule, NoiseSchedules.karras);
    });

    test('restores the V4.5 archive after reopening settings', () async {
      final first = ProviderContainer();
      try {
        first.read(generationParamsNotifierProvider.notifier)
          ..updateModel(ImageModels.animeDiffusionV45Full)
          ..updateSteps(31)
          ..updateModel(ImageModels.animeDiffusionV5Full)
          ..updateSteps(34);
      } finally {
        first.dispose();
      }

      await Hive.box(StorageKeys.settingsBox).close();
      await Hive.openBox(StorageKeys.settingsBox);

      final restarted = ProviderContainer();
      addTearDown(restarted.dispose);
      final params = restarted.read(generationParamsNotifierProvider);
      expect(params.model, ImageModels.animeDiffusionV5Full);
      expect(params.steps, 34);

      restarted
          .read(generationParamsNotifierProvider.notifier)
          .updateModel(ImageModels.animeDiffusionV45Full);

      expect(restarted.read(generationParamsNotifierProvider).steps, 31);
    });

    test('Variety+ comes back after a round trip through V5', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(
        generationParamsNotifierProvider.notifier,
      );
      notifier.updateModel(ImageModels.animeDiffusionV45Full);
      notifier.updateVarietyPlus(true);

      notifier.updateModel(ImageModels.animeDiffusionV5Full);
      expect(
        container.read(generationParamsNotifierProvider).varietyPlus,
        isFalse,
      );

      notifier.updateModel(ImageModels.animeDiffusionV45Full);
      expect(
        container.read(generationParamsNotifierProvider).varietyPlus,
        isTrue,
      );
    });

    test('metadata imports archive the old model but do not restore', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(
        generationParamsNotifierProvider.notifier,
      );
      notifier.updateModel(ImageModels.animeDiffusionV45Full);
      notifier.updateSteps(30);

      notifier.updateModel(
        ImageModels.animeDiffusionV5Full,
        followDefaults: false,
      );
      expect(container.read(generationParamsNotifierProvider).steps, 30);
      notifier.updateSteps(40);

      notifier.updateModel(ImageModels.animeDiffusionV45Full);
      expect(container.read(generationParamsNotifierProvider).steps, 30);
      notifier.updateModel(ImageModels.animeDiffusionV5Full);
      expect(container.read(generationParamsNotifierProvider).steps, 40);
    });

    test('effort switches stay inside one memory slot', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(
        generationParamsNotifierProvider.notifier,
      );

      notifier.updateEffort(GenerationEffort.medium);
      notifier.updateEffort(GenerationEffort.high);

      expect(
        LocalStorageService().getSetting<Object?>(
          StorageKeys.modelSamplingParams,
        ),
        isNull,
      );
    });

    test('a corrupt archive falls back to default follow-up', () async {
      await LocalStorageService().setSetting(
        StorageKeys.modelSamplingParams,
        '{not json',
      );
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(
        generationParamsNotifierProvider.notifier,
      );

      notifier.updateModel(ImageModels.animeDiffusionV45Full);

      final params = container.read(generationParamsNotifierProvider);
      expect(params.steps, 23);
      expect(params.scale, 5.0);
    });
  });
}
