import 'package:shared_preferences/shared_preferences.dart';

import '../../../../core/constants/api_constants.dart';
import '../../../../core/constants/model_capabilities.dart';
import '../../../../infrastructure/storage/local_storage_service.dart';
import '../../../../core/utils/app_logger.dart';
import '../../data/models/image/image_params.dart';

const _advancedOptionsExpandedKey = 'generation_advanced_options_expanded';

final class GenerationParamsPersistenceService {
  GenerationParamsPersistenceService({
    required LocalStorageService localStorage,
  }) : _localStorage = localStorage;

  final LocalStorageService _localStorage;

  ImageParams buildDefaults() {
    final model = ImageModels.migrateLegacyModel(
      _localStorage.getDefaultModel(),
    );
    final capabilities = ModelCapabilityRegistry.of(model);
    return ImageParams(
      prompt: _localStorage.getLastPrompt(),
      negativePrompt: _localStorage.getLastNegativePrompt(),
      model: model,
      sampler: _localStorage.getDefaultSampler(),
      steps: _localStorage.getDefaultSteps(),
      scale: _localStorage.getDefaultScale(),
      width: _localStorage.getDefaultWidth(),
      height: _localStorage.getDefaultHeight(),
      smea: _localStorage.getLastSmea(),
      smeaDyn: _localStorage.getLastSmeaDyn(),
      cfgRescale: _localStorage.getLastCfgRescale(),
      noiseSchedule: NoiseSchedules.resolve(
        _localStorage.getLastNoiseSchedule(),
        allowNative: capabilities.allowsNativeNoiseSchedule,
      ),
      varietyPlus:
          capabilities.retainsVarietyPlus && _localStorage.getLastVarietyPlus(),
      straightAlpha: _localStorage.getImageStraightAlpha(),
      transparentBackground: _localStorage.getLastTransparentBackground(),
      qualityTier: _localStorage.getQualityPresetNaiTier(),
      e2eUpscale: _localStorage.getLastE2eUpscale(),
      modelMode: _localStorage.getImageModelMode(),
      seed:
          _localStorage.getSeedLocked() &&
              _localStorage.getLockedSeedValue() != null
          ? _localStorage.getLockedSeedValue()!
          : -1,
    );
  }

  Future<bool?> loadAdvancedOptionsExpanded() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(_advancedOptionsExpandedKey);
    } catch (error, stackTrace) {
      AppLogger.e('Failed to load panel states', error, stackTrace);
      return null;
    }
  }

  Future<void> saveAdvancedOptionsExpanded(bool expanded) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_advancedOptionsExpandedKey, expanded);
    } catch (error, stackTrace) {
      AppLogger.e('Failed to save panel states', error, stackTrace);
    }
  }

  void dispose() {}
}
