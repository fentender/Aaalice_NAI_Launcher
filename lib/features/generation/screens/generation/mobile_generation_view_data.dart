import '../../providers/generation/image_generation_selectors.dart';
import '../../providers/generation/local_generation_controller.dart';

class MobileGenerationViewData {
  const MobileGenerationViewData({
    required this.batchStatus,
    required this.cooldownRemainingSeconds,
    required this.isPromptMaximized,
    required this.isSelectionMode,
    required this.isFixedTagsOverlayVisible,
    required this.keyboardVisible,
    required this.isGenerating,
    required this.isLauncherGenerating,
    required this.requiresLogin,
    required this.showRandomTools,
    required this.isUpscaleMode,
  });

  final GenerationButtonViewData batchStatus;
  final int cooldownRemainingSeconds;
  final bool isPromptMaximized;
  final bool isSelectionMode;
  final bool isFixedTagsOverlayVisible;
  final bool keyboardVisible;
  final bool isGenerating;
  final bool isLauncherGenerating;
  final bool requiresLogin;
  final bool showRandomTools;
  final bool isUpscaleMode;

  bool showTaskBar(LocalGenerationController computer) =>
      isGenerating ||
      batchStatus.isPreparing ||
      computer.busy ||
      computer.trackingAgent ||
      computer.hasJob;
}
