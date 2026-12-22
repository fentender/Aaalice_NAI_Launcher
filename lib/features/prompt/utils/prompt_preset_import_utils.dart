import 'package:flutter_riverpod/misc.dart';

import '../../../core/constants/api_constants.dart';
import '../providers/quality_preset_provider.dart';
import '../../generation/providers/generation/generation_params_notifier.dart';
import '../providers/uc_preset_provider.dart';

typedef ProviderReader = T Function<T>(ProviderListenable<T> provider);

void applyQualityToggle(ProviderReader read, bool qualityToggle) {
  read(
    generationParamsNotifierProvider.notifier,
  ).updateQualityToggle(qualityToggle);
  final notifier = read(qualityPresetNotifierProvider.notifier);
  if (qualityToggle) {
    notifier.setNaiDefault();
  } else {
    notifier.setNone();
  }
}

void applyImportedUcPreset(ProviderReader read, int ucPreset) {
  read(
    ucPresetNotifierProvider.notifier,
  ).setPresetType(UcPresets.getPresetTypeFromInt(ucPreset));
}
