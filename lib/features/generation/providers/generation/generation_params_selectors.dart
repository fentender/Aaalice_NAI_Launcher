import 'dart:typed_data';

import '../../data/models/image/image_params.dart';

typedef Img2ImgPanelViewData = ({
  Uint8List? sourceImage,
  Uint8List? maskImage,
  double strength,
  double noise,
  double inpaintStrength,
});

Img2ImgPanelViewData selectImg2ImgPanelViewData(ImageParams params) => (
      sourceImage: params.sourceImage,
      maskImage: params.maskImage,
      strength: params.strength,
      noise: params.noise,
      inpaintStrength: params.inpaintStrength,
    );

typedef PreviewDimensionsViewData = ({
  int width,
  int height,
});

PreviewDimensionsViewData selectPreviewDimensionsViewData(ImageParams params) =>
    (
      width: params.width,
      height: params.height,
    );
