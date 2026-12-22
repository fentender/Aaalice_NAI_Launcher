import 'generation_models.dart';

typedef GenerationButtonViewData = ({
  bool isGenerating,
  bool isPreparing,
  int currentImage,
  int totalImages,
});

GenerationButtonViewData selectGenerationButtonViewData(
  ImageGenerationState state,
) => (
  isGenerating: state.isGenerating,
  isPreparing: state.isPreparing,
  currentImage: state.currentImage,
  totalImages: state.totalImages,
);

GenerationPanelImages selectGenerationPanelImages(ImageGenerationState state) =>
    state.panelImages;

List<GeneratedImage> selectDisplayImages(ImageGenerationState state) =>
    state.displayImages;

double selectGenerationProgress(ImageGenerationState state) => state.progress;

/// 中央画布当前承载的已完成图像 id，供附件引用使用。
String? selectCurrentCanvasImageId(
  ImageGenerationState state, [
  String? selectedId,
]) {
  final selected = state.findImageById(selectedId);
  if (selected != null) {
    return selected.kind == GeneratedImageKind.completed ? selected.id : null;
  }
  for (final image in state.displayImages) {
    if (image.kind == GeneratedImageKind.completed) return image.id;
  }
  return null;
}
