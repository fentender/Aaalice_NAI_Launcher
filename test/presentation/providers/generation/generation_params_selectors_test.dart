import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/features/generation/data/models/image/image_params.dart';
import 'package:nai_launcher/features/generation/providers/generation/generation_params_selectors.dart';

void main() {
  group('generation_params_selectors', () {
    test('Img2ImgPanel 视图数据只在图生图字段变化时更新', () {
      final image = Uint8List.fromList([1, 2, 3]);
      final base = ImageParams(
        prompt: 'girl',
        sourceImage: image,
        strength: 0.55,
      );

      expect(
        selectImg2ImgPanelViewData(base.copyWith(prompt: 'girl, smile')),
        equals(selectImg2ImgPanelViewData(base)),
      );
      final replacement = Uint8List.fromList([1, 2, 3]);
      final mask = Uint8List.fromList([4, 5, 6]);
      final edited = selectImg2ImgPanelViewData(
        base.copyWith(
          sourceImage: replacement,
          maskImage: mask,
          noise: 0.12,
          inpaintStrength: 0.82,
        ),
      );
      expect(edited.sourceImage, same(replacement));
      expect(edited.maskImage, same(mask));
      expect(
        (edited.strength, edited.noise, edited.inpaintStrength),
        (0.55, 0.12, 0.82),
      );
    });

    test('预览尺寸视图数据只关心宽高', () {
      const base = ImageParams(width: 832, height: 1216);
      final heavy = base.copyWith(sourceImage: Uint8List.fromList([1, 2, 3]));

      expect(selectPreviewDimensionsViewData(base), (width: 832, height: 1216));
      expect(selectPreviewDimensionsViewData(heavy), (
        width: 832,
        height: 1216,
      ));
      expect(selectPreviewDimensionsViewData(heavy.copyWith(width: 1024)), (
        width: 1024,
        height: 1216,
      ));
    });
  });
}
