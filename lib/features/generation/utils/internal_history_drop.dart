import '../../../shared/utils/dropped_file_reader.dart';
import '../../../shared/utils/internal_drag_protocol.dart';
import '../providers/generation/generation_models.dart';

DroppedFileData? resolveInternalHistoryDropPayload(
  Object? localData,
  ImageGenerationState state,
) {
  if (!isHistoryInternalDragLocalData(localData)) return null;
  final data = localData as Map;
  final imageId = data['imageId'];
  if (imageId is! String || imageId.trim().isEmpty) return null;

  final image = state.findImageById(imageId);
  if (image == null || !image.canDrag) return null;
  return DroppedFileData(
    fileName: 'history_${image.id}.png',
    bytes: image.bytes,
  );
}
