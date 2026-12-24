import 'package:collection/collection.dart';

import '../../generation/providers/generation/generation_models.dart';
import '../../prompt/domain/studio_draft.dart';
import '../data/models/gallery/nai_image_metadata.dart';

bool isPartialInpaint(GeneratedImage image) =>
    image.computerReceipt?.canvas?.operation == 'inpaint' &&
    (image.computerReceipt?.origin?.partial ?? true);

StudioDraft recordedStudioDraft(
  GeneratedImage? image,
  NaiImageMetadata? record,
) {
  final receipt = image?.computerReceipt;
  final bindings = receipt?.canvas?.bindings;
  final origin = receipt?.origin;
  final positive =
      receipt?.inputs[bindings?['prompt']] as String? ?? record?.prompt ?? '';
  final negative =
      receipt?.inputs[bindings?['negative_prompt']] as String? ??
      record?.negativePrompt ??
      '';
  if (origin != null && receipt?.canvas?.operation == 'inpaint') {
    return StudioDraft([
      {
        ...[origin.positive, positive].where((s) => s.isNotEmpty),
      }.join(', '),
      {
        ...[origin.negative, negative].where((s) => s.isNotEmpty),
      }.join(', '),
    ]);
  }
  final fields = [positive, negative];
  if (record != null && receipt == null) {
    for (
      var i = 0;
      i < record.characterInfos.length ||
          i < record.characterPrompts.length ||
          i < record.characterNegativePrompts.length;
      i++
    ) {
      final info = record.characterInfos.elementAtOrNull(i);
      fields.add(
        record.characterPrompts.elementAtOrNull(i) ?? info?.prompt ?? '',
      );
      fields.add(
        record.characterNegativePrompts.elementAtOrNull(i) ??
            info?.negativePrompt ??
            '',
      );
    }
  }
  return StudioDraft(fields);
}
