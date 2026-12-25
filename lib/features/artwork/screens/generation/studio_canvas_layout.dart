import 'package:flutter/material.dart';

import '../../../library/widgets/raster_cache/raster_cache_boundary.dart';

/// 生成与创作共用图像区和底部操作区的尺寸规则。
class StudioCanvasLayout extends StatelessWidget {
  const StudioCanvasLayout({
    super.key,
    required this.preview,
    required this.composer,
    required this.minimumPreviewHeight,
  });

  final Widget preview;
  final Widget composer;
  final double Function(BuildContext, double) minimumPreviewHeight;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final scale = MediaQuery.textScalerOf(context).scale(1);
      // 预览的宽度不随字号增长，横向布局只给右侧编辑区增加余量。
      final minimumSplitWidth = 640 + 300 * (scale - 1).clamp(0.0, 2.0);
      final horizontal =
          bounds.maxWidth >= minimumSplitWidth &&
          MediaQuery.orientationOf(context) == Orientation.landscape &&
          bounds.maxHeight >= 320 &&
          bounds.maxWidth > bounds.maxHeight * 1.15;
      if (horizontal) {
        return Row(
          children: [
            Expanded(flex: 6, child: preview),
            const VerticalDivider(width: 1),
            Expanded(
              flex: 5,
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: composer,
              ),
            ),
          ],
        );
      }

      final minimum = minimumPreviewHeight(context, bounds.maxWidth);
      final bottom = bounds.maxHeight < minimum ? 0.0 : 12.0;
      return CustomScrollView(
        reverse: true,
        primary: false,
        slivers: [
          SliverToBoxAdapter(
            child: RasterCacheBoundary(
              child: Padding(
                padding: EdgeInsets.fromLTRB(12, 8, 12, bottom),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: (bounds.maxHeight - 8 - bottom)
                        .clamp(0.0, double.infinity)
                        .toDouble(),
                  ),
                  child: SingleChildScrollView(child: composer),
                ),
              ),
            ),
          ),
          SliverFillRemaining(
            hasScrollBody: false,
            child: SizedBox(height: minimum, child: preview),
          ),
        ],
      );
    },
  );
}
