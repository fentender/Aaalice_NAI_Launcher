import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/scheduler.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../../core/constants/api_constants.dart';
import '../../../../core/constants/model_capabilities.dart';
import '../../../../core/enums/generation_effort.dart';
import '../../../../core/enums/image_model_mode.dart';
import '../../../../infrastructure/storage/local_storage_service.dart';
import '../../../creation/application/canvas_prompt_state.dart';
import '../../data/models/image/image_params.dart';
import '../../../prompt/providers/uc_preset_provider.dart';
import 'generation_params_persistence_service.dart';
import 'model_sampling_memory.dart';

part 'generation_params_notifier.g.dart';

/// 图像生成参数 Notifier
@Riverpod(keepAlive: true)
class GenerationParamsNotifier extends _$GenerationParamsNotifier {
  LocalStorageService get _storage => ref.read(localStorageServiceProvider);

  late final GenerationParamsPersistenceService _persistence;
  bool _isDisposed = false;

  @override
  ImageParams build() {
    _persistence = GenerationParamsPersistenceService(
      localStorage: ref.read(localStorageServiceProvider),
    );
    ref.onDispose(() {
      _isDisposed = true;
      _persistence.dispose();
    });

    final initialState = _persistence.buildDefaults();
    return initialState;
  }

  // ==================== 种子锁定 ====================

  /// 获取种子是否锁定
  bool get isSeedLocked => _storage.getSeedLocked();

  /// 切换种子锁定状态
  void toggleSeedLock() {
    final wasLocked = _storage.getSeedLocked();
    final newLocked = !wasLocked;

    if (newLocked) {
      // 锁定：保存当前种子值（如果是-1则生成新种子）
      final currentSeed = state.seed;
      final seedToLock = currentSeed == -1
          ? Random().nextInt(4294967295)
          : currentSeed;
      _storage.setLockedSeedValue(seedToLock);
      _storage.setSeedLocked(true);
      if (seedToLock != currentSeed) {
        state = state.copyWith(seed: seedToLock);
      } else {
        ref.notifyListeners();
      }
    } else {
      // 解锁：保留当前种子值，只取消锁定状态
      _storage.setSeedLocked(false);
      _storage.setLockedSeedValue(null);
      // 触发 state 变化以刷新 UI（保持种子值不变）
      ref.notifyListeners();
    }
  }

  /// 更新提示词
  ///
  /// 用户输入路径同步写入状态。若一律用 `Future.microtask` 延后，同一事件内
  /// 连续两次文本更新（输入法组合串、快速连删）会留下两个过期写入，与
  /// prompt_input 的 state→controller 回写监听形成新旧值永久振荡：微任务队列
  /// 永不排空，应用整体卡死。只在构建/布局阶段延后到帧尾，以免在构建期间
  /// 修改 provider。
  void updatePrompt(String prompt) {
    _applyPromptUpdate(() => _editCanvasPrompts(positive: prompt));
  }

  /// 更新负向提示词
  ///
  /// 写入时机同 [updatePrompt]。
  void updateNegativePrompt(String negativePrompt) {
    _applyPromptUpdate(() => _editCanvasPrompts(negative: negativePrompt));
  }

  void _editCanvasPrompts({String? positive, String? negative}) {
    if (_isDisposed) return;
    ref
        .read(canvasPromptProvider.notifier)
        .editText(positive: positive, negative: negative);
  }

  /// 结构化文档提交后更新用于生成参数读取的文本投影。
  void publishCanvasPrompts({ImageParams? parameters, bool persist = true}) {
    final document = ref.read(canvasPromptProvider.notifier).document;
    final texts = document.presetFields;
    final previous = state;
    final next = (parameters ?? previous).copyWith(
      prompt: texts[0],
      negativePrompt: texts[1],
    );
    if (previous != next) state = next;
    if (persist && previous.prompt != next.prompt) {
      _storage.setLastPrompt(next.prompt);
    }
    if (persist && previous.negativePrompt != next.negativePrompt) {
      _storage.setLastNegativePrompt(next.negativePrompt);
    }
  }

  void _applyPromptUpdate(void Function() apply) {
    final binding = SchedulerBinding.instance;
    if (binding.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      // 构建/布局回调期间不允许修改 provider，延后到帧结束
      binding.addPostFrameCallback((_) => apply());
      return;
    }
    apply();
  }

  /// 更新模型
  ///
  /// 切走时为旧模型存档采样参数，切到有存档的模型时恢复，否则跟随出厂默认值。
  /// [followDefaults] 为 false 时只换模型，供元数据导入等还原历史参数的场景使用。
  void updateModel(
    String model, {
    bool persist = true,
    bool followDefaults = true,
  }) {
    final previous = state;
    final memory = ModelSamplingMemory(_storage);
    final switchesSlot =
        ModelSamplingMemory.slotOf(previous.model) !=
        ModelSamplingMemory.slotOf(model);
    if (persist && switchesSlot) memory.remember(previous);

    final remembered = followDefaults && switchesSlot
        ? memory.recall(model)
        : null;
    var next = previous.copyWith(model: model);
    if (followDefaults) {
      next =
          remembered?.applyTo(next) ??
          _applyModelSwitchFollowUps(next, from: previous.model);
    }
    state = next;

    if (persist) {
      _storage.setDefaultModel(model);
      _persistSamplingSettings(previous, next, restoreAll: remembered != null);
    }
  }

  ImageParams _applyModelSwitchFollowUps(
    ImageParams params, {
    required String from,
  }) {
    final followUps = resolveModelSwitchFollowUps(
      from: ModelCapabilityRegistry.of(from),
      to: params.capabilities,
      currentScale: params.scale,
      currentSteps: params.steps,
      currentNoiseSchedule: params.noiseSchedule,
      currentVarietyPlus: params.varietyPlus,
    );
    return params.copyWith(
      scale: followUps.scale ?? params.scale,
      steps: followUps.steps ?? params.steps,
      noiseSchedule: followUps.noiseSchedule ?? params.noiseSchedule,
      varietyPlus: followUps.varietyPlus ?? params.varietyPlus,
    );
  }

  /// 写回上次使用的设置，重启后与界面一致。
  void _persistSamplingSettings(
    ImageParams previous,
    ImageParams next, {
    required bool restoreAll,
  }) {
    if (restoreAll || next.steps != previous.steps) {
      _storage.setDefaultSteps(next.steps);
    }
    if (restoreAll || next.scale != previous.scale) {
      _storage.setDefaultScale(next.scale);
    }
    if (restoreAll || next.cfgRescale != previous.cfgRescale) {
      _storage.setLastCfgRescale(next.cfgRescale);
    }
    if (restoreAll || next.sampler != previous.sampler) {
      _storage.setDefaultSampler(next.sampler);
    }
    if (restoreAll || next.noiseSchedule != previous.noiseSchedule) {
      _storage.setLastNoiseSchedule(next.noiseSchedule);
    }
    if (restoreAll || next.varietyPlus != previous.varietyPlus) {
      _storage.setLastVarietyPlus(next.varietyPlus);
    }
  }

  /// 切换 Effort 档位；不跟随默认值，Medium 锁定的参数留在状态里供切回 High 使用。
  void updateEffort(GenerationEffort effort) {
    final target = ImageModels.withEffort(state.model, effort);
    if (target == state.model) return;
    updateModel(target, followDefaults: false);
  }

  /// 更新 Anime / Furry 模式
  void updateModelMode(ImageModelMode modelMode) {
    state = state.copyWith(modelMode: modelMode);
    _storage.setImageModelMode(modelMode);
  }

  /// 更新尺寸
  void updateSize(int width, int height, {bool persist = true}) {
    state = state.copyWith(width: width, height: height);
    if (persist) {
      _storage.setDefaultWidth(width);
      _storage.setDefaultHeight(height);
    }
  }

  /// 更新步数
  void updateSteps(int steps) {
    state = state.copyWith(steps: steps);
    _storage.setDefaultSteps(steps);
  }

  /// 更新 Scale
  void updateScale(double scale) {
    state = state.copyWith(scale: scale);
    _storage.setDefaultScale(scale);
  }

  /// 更新采样器
  void updateSampler(String sampler) {
    state = state.copyWith(sampler: sampler);
    _storage.setDefaultSampler(sampler);
  }

  /// 更新种子
  void updateSeed(int seed) {
    state = state.copyWith(seed: seed);
  }

  /// 随机种子
  void randomizeSeed() {
    state = state.copyWith(seed: -1);
  }

  /// 更新 SMEA Auto (V3 模型)
  void updateSmeaAuto(bool smeaAuto) {
    state = state.copyWith(smeaAuto: smeaAuto);
  }

  /// 更新 SMEA (V3 模型)
  void updateSmea(bool smea) {
    state = state.copyWith(smea: smea);
    _storage.setLastSmea(smea);
  }

  /// 更新 SMEA DYN (V3 模型)
  void updateSmeaDyn(bool smeaDyn) {
    state = state.copyWith(smeaDyn: smeaDyn);
    _storage.setLastSmeaDyn(smeaDyn);
  }

  /// 更新 CFG Rescale
  void updateCfgRescale(double cfgRescale) {
    state = state.copyWith(cfgRescale: cfgRescale);
    _storage.setLastCfgRescale(cfgRescale);
  }

  /// 更新噪声计划
  void updateNoiseSchedule(String noiseSchedule) {
    state = state.copyWith(noiseSchedule: noiseSchedule);
    _storage.setLastNoiseSchedule(noiseSchedule);
  }

  /// 重置为默认值
  void reset() {
    final storage = ref.read(localStorageServiceProvider);

    final defaults = ImageParams(
      // 测试期持久化的 custom 键迁移到正式 ID。
      model: ImageModels.migrateLegacyModel(storage.getDefaultModel()),
      sampler: storage.getDefaultSampler(),
      steps: storage.getDefaultSteps(),
      scale: storage.getDefaultScale(),
      width: storage.getDefaultWidth(),
      height: storage.getDefaultHeight(),
      modelMode: storage.getImageModelMode(),
    );
    ref
        .read(canvasPromptProvider.notifier)
        .editText(
          positive: '',
          negative: '',
          parameters: defaults,
          persist: false,
        );
  }

  // ==================== 生成动作 ====================

  /// 更新生成动作
  void updateAction(ImageGenerationAction action) {
    state = state.copyWith(action: action);
  }

  // ==================== img2img 参数 ====================

  /// 设置源图像
  void setSourceImage(Uint8List? image) {
    state = state.copyWith(sourceImage: image);
  }

  /// 更新强度 (img2img)
  void updateStrength(double strength) {
    state = state.copyWith(strength: strength);
  }

  /// 更新噪声 (img2img)
  void updateNoise(double noise) {
    state = state.copyWith(noise: noise);
  }

  /// 更新局部重绘强度
  void updateInpaintStrength(double strength) {
    state = state.copyWith(inpaintStrength: strength);
  }

  /// 更新当前 infill 请求是否为扩图请求。
  void updateIsOutpaint(bool isOutpaint) {
    if (state.isOutpaint == isOutpaint) {
      return;
    }
    state = state.copyWith(isOutpaint: isOutpaint);
  }

  /// 清除 img2img 设置
  void clearImg2Img() {
    state = state.copyWith(
      action: ImageGenerationAction.generate,
      sourceImage: null,
      strength: 0.7,
      noise: 0.0,
      inpaintStrength: 1.0,
      isOutpaint: false,
    );
  }

  // ==================== Inpainting 参数 ====================

  /// 设置蒙版图像
  void setMaskImage(Uint8List? mask) {
    state = state.copyWith(maskImage: mask);
  }

  /// 清除 Inpainting 设置
  void clearInpainting() {
    state = state.copyWith(
      action: ImageGenerationAction.generate,
      sourceImage: null,
      maskImage: null,
      inpaintStrength: 1.0,
      isOutpaint: false,
    );
  }

  Future<void> restoreGenerationState() async {}
  Future<void> saveGenerationState() async {}

  /// 更新生成数量
  void updateNSamples(int nSamples) {
    state = state.copyWith(nSamples: nSamples < 1 ? 1 : nSamples);
  }

  // ==================== 高级参数 ====================

  /// 更新 UC 预设
  void updateUcPreset(int ucPreset) {
    final presetType = UcPresets.getPresetTypeFromInt(ucPreset);
    state = state.copyWith(ucPreset: UcPresets.toApiValue(presetType));
    ref.read(ucPresetNotifierProvider.notifier).setPresetType(presetType);
  }

  /// 更新质量标签开关
  void updateQualityToggle(bool qualityToggle) {
    state = state.copyWith(qualityToggle: qualityToggle);
  }

  /// 更新多样性增强 (V4+)
  void updateVarietyPlus(bool varietyPlus) {
    state = state.copyWith(varietyPlus: varietyPlus);
    _storage.setLastVarietyPlus(varietyPlus);
  }

  /// 更新 Decrisp (V3 模型)
  void updateDecrisp(bool decrisp) {
    state = state.copyWith(decrisp: decrisp);
  }

  /// 更新官方质量词档位 (standard/light)
  ///
  /// 持久化由质量预设 Provider 负责，这里只同步请求构造使用的状态。
  void updateQualityTier(String qualityTier) {
    if (state.qualityTier == qualityTier) {
      return;
    }
    state = state.copyWith(qualityTier: qualityTier);
  }

  /// 更新透明背景开关 (仅 V5)
  ///
  /// 不支持的模型只是请求里不带这些参数，开关值照常保留，
  /// 用户在 V4.5 与 V5 之间来回切换时不会丢掉选择。
  void updateTransparentBackground(bool transparentBackground) {
    state = state.copyWith(transparentBackground: transparentBackground);
    _storage.setLastTransparentBackground(transparentBackground);
  }

  /// 更新透明图像 Alpha 模式（true=Straight，false=Premultiplied）。
  void updateStraightAlpha(bool straightAlpha) {
    state = state.copyWith(straightAlpha: straightAlpha);
    _storage.setImageStraightAlpha(straightAlpha);
  }

  /// 更新端到端 ×2 放大开关 (仅 V5)
  void updateE2eUpscale(bool e2eUpscale) {
    state = state.copyWith(e2eUpscale: e2eUpscale);
    _storage.setLastE2eUpscale(e2eUpscale);
  }

  /// 更新增强 max 档 (仅 V5)
  ///
  /// 由增强工作流按当前档位驱动，属于单次请求状态，不落盘。
  void updateUpscaledEnhance(bool upscaledEnhance) {
    if (state.upscaledEnhance == upscaledEnhance) {
      return;
    }
    state = state.copyWith(upscaledEnhance: upscaledEnhance);
  }

  /// 标记当前 img2img 请求来自增强面板
  ///
  /// 决定是否自动补 `-2::upscaled, blurry::`，同样只属于单次请求。
  void updateIsEnhanceRequest(bool isEnhanceRequest) {
    if (state.isEnhanceRequest == isEnhanceRequest) {
      return;
    }
    state = state.copyWith(isEnhanceRequest: isEnhanceRequest);
  }

  /// 更新使用坐标模式 (V4+ 多角色)
  void updateUseCoords(bool useCoords) {
    state = state.copyWith(useCoords: useCoords);
  }

  /// 更新添加原始图像
  void updateAddOriginalImage(bool addOriginalImage) {
    state = state.copyWith(addOriginalImage: addOriginalImage);
  }

  // ==================== 面板展开状态管理 ====================

  /// 加载面板展开状态
  Future<void> loadPanelStates() async {
    final expanded = await _persistence.loadAdvancedOptionsExpanded();
    if (expanded != null && !_isDisposed) {
      state = state.copyWith(advancedOptionsExpanded: expanded);
    }
  }

  /// 保存面板展开状态
  Future<void> savePanelStates() =>
      _persistence.saveAdvancedOptionsExpanded(state.advancedOptionsExpanded);

  /// 切换高级选项面板展开状态
  Future<void> toggleAdvancedOptionsExpanded() async {
    final newState = !state.advancedOptionsExpanded;
    state = state.copyWith(advancedOptionsExpanded: newState);
    await savePanelStates();
  }

  /// 设置高级选项面板展开状态
  Future<void> setAdvancedOptionsExpanded(bool expanded) async {
    state = state.copyWith(advancedOptionsExpanded: expanded);
    await savePanelStates();
  }
}
