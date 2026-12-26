import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../design_system/components/image_viewport_surface.dart';
import '../../../../design_system/components/transparency_background.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../../settings/providers/preview_transparency_provider.dart';

/// 两种画布使用同一块侧边操作区，短屏时允许上下滚动。
class _CanvasActionOverlay extends StatelessWidget {
  const _CanvasActionOverlay({required this.child, required this.top});

  final Widget child;
  final double top;

  @override
  Widget build(BuildContext context) => Positioned(
    right: 8,
    bottom: 6,
    top: top,
    child: Align(
      alignment: Alignment.bottomRight,
      child: SingleChildScrollView(reverse: true, primary: false, child: child),
    ),
  );
}

/// 每张图独立维护缩放和侧栏状态。使用同一组手势区分翻页与平移。
class CanvasImageViewport extends StatefulWidget {
  const CanvasImageViewport({
    required super.key,
    required this.child,
    required this.actions,
    required this.onStep,
    this.comparing = false,
    this.allowCardGestures = false,
    this.actionTopInset = 4,
  });

  final Widget child;
  final Widget? actions;
  final ValueChanged<int> onStep;
  final bool comparing;
  final bool allowCardGestures;
  final double actionTopInset;

  @override
  State<CanvasImageViewport> createState() => _CanvasImageViewportState();
}

class _CanvasImageViewportState extends State<CanvasImageViewport> {
  final _transform = TransformationController();
  bool _hidden = false;
  Offset? _start;
  Offset _travel = Offset.zero;

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  void _finish(ScaleEndDetails details) {
    final canStep = _start != null;
    _start = null;
    if (!canStep || _travel.dx.abs() <= _travel.dy.abs()) return;
    final speed = details.velocity.pixelsPerSecond.dx;
    if (_travel.dx.abs() < 44 && speed.abs() < 550) return;
    widget.onStep(_travel.dx < 0 ? 1 : -1);
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      if (widget.comparing)
        widget.child
      else
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _hidden = !_hidden),
          child: InteractiveViewer(
            transformationController: _transform,
            minScale: 1,
            onInteractionStart: (event) {
              _travel = Offset.zero;
              _start =
                  event.pointerCount == 1 &&
                      _transform.value.getMaxScaleOnAxis() <= 1.001
                  ? event.localFocalPoint
                  : null;
            },
            onInteractionUpdate: (event) {
              if (event.pointerCount != 1 || event.scale != 1) _start = null;
              if (_start case final start?) {
                _travel = event.localFocalPoint - start;
              }
            },
            onInteractionEnd: _finish,
            child: IgnorePointer(
              ignoring: !widget.allowCardGestures,
              child: widget.child,
            ),
          ),
        ),
      if ((!_hidden || widget.comparing) && widget.actions != null)
        _CanvasActionOverlay(
          top: widget.actionTopInset,
          child: widget.actions!,
        ),
    ],
  );
}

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
