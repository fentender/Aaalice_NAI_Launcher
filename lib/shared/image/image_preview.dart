import 'dart:typed_data';

/// Placement data for compositing an Inpaint stream preview over its source.
///
/// Focused Inpaint uses crop percentages; ordinary Inpaint uses the full-frame
/// `0, 0, 1, 1` placement. [maskImage] is the shared request-size soft alpha
/// mask used by both transient GPU previews and persisted failure snapshots.
class FocusedStreamPreviewPlacement {
  const FocusedStreamPreviewPlacement({
    required this.sourceImage,
    required this.xPercent,
    required this.yPercent,
    required this.widthPercent,
    required this.heightPercent,
    this.maskImage,
  });

  final Uint8List sourceImage;
  final Uint8List? maskImage;
  final double xPercent;
  final double yPercent;
  final double widthPercent;
  final double heightPercent;

  bool get isValid =>
      sourceImage.isNotEmpty &&
      xPercent.isFinite &&
      yPercent.isFinite &&
      widthPercent.isFinite &&
      heightPercent.isFinite &&
      widthPercent > 0 &&
      heightPercent > 0;

  bool get hasMask => maskImage != null && maskImage!.isNotEmpty;

  FocusedStreamPreviewPlacement copyWith({
    Uint8List? sourceImage,
    Uint8List? maskImage,
    double? xPercent,
    double? yPercent,
    double? widthPercent,
    double? heightPercent,
  }) {
    return FocusedStreamPreviewPlacement(
      sourceImage: sourceImage ?? this.sourceImage,
      maskImage: maskImage ?? this.maskImage,
      xPercent: xPercent ?? this.xPercent,
      yPercent: yPercent ?? this.yPercent,
      widthPercent: widthPercent ?? this.widthPercent,
      heightPercent: heightPercent ?? this.heightPercent,
    );
  }
}

/// 生成中卡片的最后一帧：预览字节及其合成位置。
class StreamPreviewFrame {
  const StreamPreviewFrame({required this.bytes, this.placement});

  final Uint8List bytes;
  final FocusedStreamPreviewPlacement? placement;
}

enum ImagePostprocessPhase { preparing, enhancing, finalizing }
