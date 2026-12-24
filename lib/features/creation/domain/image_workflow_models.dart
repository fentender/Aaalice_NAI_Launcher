import 'dart:ui';

import '../../../core/constants/api_constants.dart';
import '../../../core/constants/model_capabilities.dart';

enum ImageWorkflowMode { base, inpaint, enhance, upscale }

/// 聚焦重绘请求在准备时冻结所需的选区、裁切区和外扩尺寸。
class GenerationFocusedSnapshot {
  const GenerationFocusedSnapshot({
    required this.enabled,
    this.minimumContextMegaPixels = 0,
    this.selectionRect,
    this.contextCrop,
  });

  final bool enabled;
  final double minimumContextMegaPixels;
  final Rect? selectionRect;
  final Rect? contextCrop;
}

class EnhanceWorkflowSettings {
  const EnhanceWorkflowSettings({
    this.level = EnhanceLevels.defaultLevel,
    this.showIndividualSettings = false,
    this.upscaleFactor = 1.0,
    this.maxScale = false,
    this.strength = 0.5,
    this.noise = 0.0,
  });

  /// 官网口径的 1-5 档幅度。
  final int level;
  final bool showIndividualSettings;
  final double upscaleFactor;

  /// max 档：不按倍率放大，交给服务端放到 3.14MP 上限。
  final bool maxScale;
  final double strength;
  final double noise;

  EnhanceWorkflowSettings copyWith({
    int? level,
    bool? showIndividualSettings,
    double? upscaleFactor,
    bool? maxScale,
    double? strength,
    double? noise,
  }) {
    return EnhanceWorkflowSettings(
      level: level ?? this.level,
      showIndividualSettings:
          showIndividualSettings ?? this.showIndividualSettings,
      upscaleFactor: upscaleFactor ?? this.upscaleFactor,
      maxScale: maxScale ?? this.maxScale,
      strength: strength ?? this.strength,
      noise: noise ?? this.noise,
    );
  }

  EnhanceWorkflowSettings withLevel(int nextLevel) {
    final clamped = nextLevel.clamp(
      EnhanceLevels.minLevel,
      EnhanceLevels.maxLevel,
    );
    final resolved = EnhanceLevels.resolve(clamped);
    return copyWith(
      level: clamped,
      strength: showIndividualSettings ? strength : resolved.strength,
      noise: showIndividualSettings ? noise : resolved.noise,
    );
  }

  EnhanceWorkflowSettings withShowIndividualSettings(bool value) {
    final resolved = EnhanceLevels.resolve(level);
    return copyWith(
      showIndividualSettings: value,
      strength: value ? strength : resolved.strength,
      noise: value ? noise : resolved.noise,
    );
  }

  EnhanceWorkflowSettings withUpscaleFactor(
    double factor, {
    required int? sourceWidth,
    required int? sourceHeight,
  }) {
    return copyWith(
      upscaleFactor: EnhanceScales.resolveFactor(
        factor,
        sourceWidth: sourceWidth,
        sourceHeight: sourceHeight,
      ),
      maxScale: false,
    );
  }

  EnhanceWorkflowSettings withIndividualValues({
    double? strength,
    double? noise,
  }) {
    return copyWith(
      showIndividualSettings: true,
      strength: strength ?? this.strength,
      noise: noise ?? this.noise,
    );
  }
}

class ImageWorkflowState {
  const ImageWorkflowState({
    this.mode = ImageWorkflowMode.base,
    this.sourceSuspended = false,
    this.sourceWidth,
    this.sourceHeight,
    this.sourceImageWidth,
    this.sourceImageHeight,
    this.baseWidth,
    this.baseHeight,
    this.enhanceEntryStrength,
    this.enhanceEntryNoise,
    this.enhance = const EnhanceWorkflowSettings(),
    this.isPanelExpanded = false,
    this.isOutpaint = false,
    this.focusedInpaintEnabled = false,
    this.minimumContextMegaPixels = 88.0,
    this.focusedSelectionRect,
    this.focusedContextCrop,
  });

  final ImageWorkflowMode mode;

  /// 文生图仍可保留原图；只有重新激活引用才把它送入生成。
  final bool sourceSuspended;
  final int? sourceWidth;
  final int? sourceHeight;
  final int? sourceImageWidth;
  final int? sourceImageHeight;
  final int? baseWidth;
  final int? baseHeight;

  // 只在进入增强时拍照：增强是唯一覆盖 strength/noise 的模式，提前拍会回写用户之后改的值
  final double? enhanceEntryStrength;
  final double? enhanceEntryNoise;
  final EnhanceWorkflowSettings enhance;
  final bool isPanelExpanded;
  final bool isOutpaint;
  final bool focusedInpaintEnabled;
  final double minimumContextMegaPixels;
  final Rect? focusedSelectionRect;

  /// 聚焦外扩的取景框（源图像素坐标）：只送这块去生成，结果贴回整张源图；与选区互斥
  final Rect? focusedContextCrop;

  bool get isEnhance => mode == ImageWorkflowMode.enhance;
  bool get isInpaint => mode == ImageWorkflowMode.inpaint;
  bool get isUpscale => mode == ImageWorkflowMode.upscale;

  GenerationFocusedSnapshot get focusedSnapshot => GenerationFocusedSnapshot(
    enabled: focusedInpaintEnabled,
    minimumContextMegaPixels: minimumContextMegaPixels,
    selectionRect: focusedSelectionRect,
    contextCrop: focusedContextCrop,
  );

  /// 聚焦重绘既没有选区也没有取景框，聚焦区域取蒙版外接矩形。
  bool get focusesOnMaskExtent =>
      focusedInpaintEnabled &&
      focusedSelectionRect == null &&
      focusedContextCrop == null;

  int? get effectiveEnhanceSourceWidth => sourceWidth ?? baseWidth;
  int? get effectiveEnhanceSourceHeight => sourceHeight ?? baseHeight;

  bool allowsMaxEnhance(ModelCapabilities capabilities) =>
      E2eUpscale.allowsMaxEnhance(
        capabilities,
        sourceWidth: effectiveEnhanceSourceWidth,
        sourceHeight: effectiveEnhanceSourceHeight,
      );

  List<double> get availableEnhanceFactors => EnhanceScales.availableFactors(
    sourceWidth: effectiveEnhanceSourceWidth,
    sourceHeight: effectiveEnhanceSourceHeight,
  );

  double get effectiveEnhanceFactor => EnhanceScales.resolveFactor(
    enhance.upscaleFactor,
    sourceWidth: effectiveEnhanceSourceWidth,
    sourceHeight: effectiveEnhanceSourceHeight,
  );

  ImageWorkflowState copyWith({
    ImageWorkflowMode? mode,
    bool? sourceSuspended,
    int? sourceWidth,
    int? sourceHeight,
    int? sourceImageWidth,
    int? sourceImageHeight,
    int? baseWidth,
    int? baseHeight,
    double? enhanceEntryStrength,
    double? enhanceEntryNoise,
    EnhanceWorkflowSettings? enhance,
    bool? isPanelExpanded,
    bool? isOutpaint,
    bool? focusedInpaintEnabled,
    double? minimumContextMegaPixels,
    Rect? focusedSelectionRect,
    Rect? focusedContextCrop,
    bool clearSourceSize = false,
    bool clearBaseSnapshot = false,
    bool clearEnhanceEntryParams = false,
    bool clearFocusedSelectionRect = false,
    bool clearFocusedContextCrop = false,
    // 聚焦重绘归属于当前这张源图：换图或退出重绘时开关和选区必须一起归零，
    // 只清选区会让下一次进重绘仍带着上一张图的聚焦状态。
    bool resetFocusedInpaint = false,
  }) {
    return ImageWorkflowState(
      mode: mode ?? this.mode,
      sourceSuspended: sourceSuspended ?? this.sourceSuspended,
      sourceWidth: clearSourceSize ? null : (sourceWidth ?? this.sourceWidth),
      sourceHeight: clearSourceSize
          ? null
          : (sourceHeight ?? this.sourceHeight),
      sourceImageWidth: clearSourceSize
          ? null
          : (sourceImageWidth ?? this.sourceImageWidth),
      sourceImageHeight: clearSourceSize
          ? null
          : (sourceImageHeight ?? this.sourceImageHeight),
      baseWidth: clearBaseSnapshot ? null : (baseWidth ?? this.baseWidth),
      baseHeight: clearBaseSnapshot ? null : (baseHeight ?? this.baseHeight),
      enhanceEntryStrength: clearBaseSnapshot || clearEnhanceEntryParams
          ? null
          : (enhanceEntryStrength ?? this.enhanceEntryStrength),
      enhanceEntryNoise: clearBaseSnapshot || clearEnhanceEntryParams
          ? null
          : (enhanceEntryNoise ?? this.enhanceEntryNoise),
      enhance: enhance ?? this.enhance,
      isPanelExpanded: isPanelExpanded ?? this.isPanelExpanded,
      isOutpaint: isOutpaint ?? this.isOutpaint,
      focusedInpaintEnabled: resetFocusedInpaint
          ? false
          : (focusedInpaintEnabled ?? this.focusedInpaintEnabled),
      minimumContextMegaPixels:
          minimumContextMegaPixels ?? this.minimumContextMegaPixels,
      focusedSelectionRect: clearFocusedSelectionRect || resetFocusedInpaint
          ? null
          : (focusedSelectionRect ?? this.focusedSelectionRect),
      focusedContextCrop: clearFocusedContextCrop || resetFocusedInpaint
          ? null
          : (focusedContextCrop ?? this.focusedContextCrop),
    );
  }
}
