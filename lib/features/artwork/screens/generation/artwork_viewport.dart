import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../design_system/components/image_viewport_surface.dart';
import '../../../../design_system/components/transparency_background.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../../settings/providers/preview_transparency_provider.dart';

/// 视口留白使用中性背景，用户选择的透明底色仅铺在原图范围内。
class ArtworkViewport extends ConsumerWidget {
  const ArtworkViewport(this.image, {super.key, this.gaplessPlayback = false});

  final GeneratedImage image;
  final bool gaplessPlayback;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ImageViewportSurface(
      child: Center(
        child: AspectRatio(
          aspectRatio: image.aspectRatio,
          child: Stack(
            fit: StackFit.expand,
            children: [
              TransparencyBackgroundLayer(
                style: ref.watch(previewTransparencyNotifierProvider),
              ),
              Image.memory(
                image.bytes,
                fit: BoxFit.contain,
                gaplessPlayback: gaplessPlayback,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
