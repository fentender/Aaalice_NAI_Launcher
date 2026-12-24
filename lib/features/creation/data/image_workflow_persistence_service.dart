import 'dart:async';

import '../../../core/constants/api_constants.dart';
import '../../../core/constants/storage_keys.dart';
import '../../../infrastructure/storage/local_storage_service.dart';
import '../domain/image_workflow_models.dart';

final class ImageWorkflowPersistenceService {
  const ImageWorkflowPersistenceService(this._storage);

  final LocalStorageService _storage;

  EnhanceWorkflowSettings readEnhanceSettings() {
    final rawLevel = _storage.getSetting(StorageKeys.workflowEnhanceLevel);
    final rawLegacyMagnitude = _storage.getSetting(
      StorageKeys.workflowEnhanceMagnitude,
    );
    final rawShowIndividual = _storage.getSetting<bool>(
      StorageKeys.workflowEnhanceShowIndividualSettings,
      defaultValue: const EnhanceWorkflowSettings().showIndividualSettings,
    );
    final rawUpscaleFactor = _storage.getSetting(
      StorageKeys.workflowEnhanceUpscaleFactor,
    );
    final rawMaxScale = _storage.getSetting<bool>(
      StorageKeys.workflowEnhanceMaxScale,
      defaultValue: const EnhanceWorkflowSettings().maxScale,
    );
    final rawStrength = _storage.getSetting(
      StorageKeys.workflowEnhanceStrength,
    );
    final rawNoise = _storage.getSetting(StorageKeys.workflowEnhanceNoise);

    double asDouble(dynamic value, double fallback) {
      if (value is int) return value.toDouble();
      if (value is double) return value;
      return fallback;
    }

    // 档位化之前存的是 0-1 的连续 magnitude，用独立的新键避免两种量纲混淆；
    // 新键缺失时按最接近的档位迁移旧值。
    final level = switch (rawLevel) {
      final int value => value,
      final double value => value.round(),
      _ =>
        rawLegacyMagnitude == null
            ? const EnhanceWorkflowSettings().level
            : EnhanceLevels.fromLegacyMagnitude(
                asDouble(rawLegacyMagnitude, 0.5),
              ),
    };

    return EnhanceWorkflowSettings(
      level: level.clamp(EnhanceLevels.minLevel, EnhanceLevels.maxLevel),
      showIndividualSettings:
          rawShowIndividual ??
          const EnhanceWorkflowSettings().showIndividualSettings,
      upscaleFactor: asDouble(
        rawUpscaleFactor,
        const EnhanceWorkflowSettings().upscaleFactor,
      ).clamp(1.0, EnhanceScales.candidates.first),
      maxScale: rawMaxScale ?? const EnhanceWorkflowSettings().maxScale,
      strength: asDouble(
        rawStrength,
        const EnhanceWorkflowSettings().strength,
      ).clamp(0.0, 1.0),
      noise: asDouble(
        rawNoise,
        const EnhanceWorkflowSettings().noise,
      ).clamp(0.0, 1.0),
    );
  }

  void persistEnhanceSettings(EnhanceWorkflowSettings settings) {
    unawaited(
      _storage.setSetting(StorageKeys.workflowEnhanceLevel, settings.level),
    );
    unawaited(
      _storage.setSetting(
        StorageKeys.workflowEnhanceShowIndividualSettings,
        settings.showIndividualSettings,
      ),
    );
    unawaited(
      _storage.setSetting(
        StorageKeys.workflowEnhanceUpscaleFactor,
        settings.upscaleFactor,
      ),
    );
    unawaited(
      _storage.setSetting(
        StorageKeys.workflowEnhanceMaxScale,
        settings.maxScale,
      ),
    );
    unawaited(
      _storage.setSetting(
        StorageKeys.workflowEnhanceStrength,
        settings.strength,
      ),
    );
    unawaited(
      _storage.setSetting(StorageKeys.workflowEnhanceNoise, settings.noise),
    );
  }
}
