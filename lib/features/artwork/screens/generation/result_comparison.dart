import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/platform/platform_capabilities.dart';
import '../../../../shared/themes/creation_theme.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../shared/widgets/common/image_detail/image_detail_viewer.dart';
import '../../../../shared/widgets/common/image_viewport_surface.dart';
import '../../../gallery/data/services/image_metadata_service.dart';
import '../../../prompt/schemes/prompt_scheme_sheet.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../../generation/screens/generation/services/generation_detail_data.dart';
import '../../../generation/screens/generation/services/generation_save_service.dart';
import 'artwork_viewport.dart';
import 'creation_home.dart';

Future<void> compareResult(
  BuildContext context,
  GeneratedImage source,
  GeneratedImage result,
) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (routeContext) => Theme(
      data: CreationTheme.of(routeContext),
      child: _Comparison(source: source, result: result),
    ),
  ),
);

enum _ResultAction { details, share }

class _Comparison extends ConsumerStatefulWidget {
  const _Comparison({required this.source, required this.result});
  final GeneratedImage source;
  final GeneratedImage result;
  @override
  ConsumerState<_Comparison> createState() => _ComparisonState();
}

class _ComparisonState extends ConsumerState<_Comparison> {
  int mode = 0;
  double divider = .5;
  double zoom = 1;
  double startZoom = 1;
  Offset center = const Offset(.5, .5);
  Offset startCenter = Offset.zero;
  Offset startFocal = Offset.zero;
  bool original = false;

  Size fitted(Size box) => applyBoxFit(
    BoxFit.contain,
    Size(widget.result.width.toDouble(), widget.result.height.toDouble()),
    box,
  ).destination;

  void resize(double value) => setState(() {
    zoom = value;
    if (zoom == 1) center = const Offset(.5, .5);
  });

  Widget viewport(Size box, GeneratedImage image) {
    final scaled = fitted(box) * zoom;
    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            left: box.width / 2 - scaled.width * center.dx,
            top: box.height / 2 - scaled.height * center.dy,
            width: scaled.width,
            height: scaled.height,
            child: ArtworkViewport(image, gaplessPlayback: true),
          ),
        ],
      ),
    );
  }

  Widget images(Size size) {
    final box = Size(mode == 1 ? size.width / 2 : size.width, size.height);
    final left = viewport(box, widget.source);
    final right = viewport(box, widget.result);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: mode == 2 ? () => setState(() => original = !original) : null,
      onScaleStart: (event) {
        startZoom = zoom;
        startCenter = center;
        startFocal = event.localFocalPoint;
      },
      onScaleUpdate: (event) {
        final scale = (startZoom * event.scale).clamp(1.0, 32.0);
        final delta = event.localFocalPoint - startFocal;
        final extent = fitted(box) * scale;
        setState(() {
          zoom = scale;
          center = Offset(
            (startCenter.dx - delta.dx / extent.width).clamp(0.0, 1.0),
            (startCenter.dy - delta.dy / extent.height).clamp(0.0, 1.0),
          );
        });
      },
      child: switch (mode) {
        1 => Row(
          children: [
            Expanded(child: left),
            Expanded(child: right),
          ],
        ),
        2 => original ? left : right,
        _ => Stack(
          fit: StackFit.expand,
          children: [
            right,
            ClipRect(clipper: _Reveal(divider), child: left),
            Positioned(
              left: size.width * divider - 22,
              top: 0,
              bottom: 0,
              width: 44,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onHorizontalDragUpdate: (d) => setState(() {
                  divider = (divider + d.delta.dx / size.width).clamp(0.0, 1.0);
                }),
                child: const Stack(
                  alignment: Alignment.center,
                  children: [
                    VerticalDivider(width: 1, color: Colors.white),
                    CircleAvatar(
                      radius: 15,
                      child: Icon(Icons.swap_horiz, size: 20),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      },
    );
  }

  Future<void> resultAction(_ResultAction action) async {
    final image = GenerationDetailData.forImage(
      widget.result,
      metadataService: ref.read(imageMetadataServiceProvider),
    );
    switch (action) {
      case _ResultAction.details:
        final selected = widget.result;
        final batch = ref
            .read(imageGenerationNotifierProvider)
            .batchFor(selected);
        await ImageDetailViewer.showSingle(
          context,
          image: image,
          callbacks: ImageDetailCallbacks(
            onSaveScheme: (panel, _) =>
                saveResultAsScheme(panel, selected, batch: batch),
          ),
        );
      case _ResultAction.share:
        await ImageDetailViewer.share(context, ref, image);
    }
  }

  Widget dimensions(String label, GeneratedImage image) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
    child: Row(
      children: [
        Expanded(child: Text(label)),
        Text('${image.width}×${image.height}'),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final labels = [l.workspace_slide, l.workspace_side, l.workspace_toggle];
    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        title: Text(l.workspace_compare),
        actions: [
          PopupMenuButton<_ResultAction>(
            icon: const Icon(Icons.more_horiz),
            tooltip: l.common_moreActions,
            onSelected: resultAction,
            itemBuilder: (_) => [
              PopupMenuItem(
                value: _ResultAction.details,
                child: Text(l.workspace_resultDetails),
              ),
              PopupMenuItem(
                value: _ResultAction.share,
                enabled: PlatformCapabilities.current.supportsNativeShare,
                child: Text(l.workspace_shareResult),
              ),
            ],
          ),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final area = Size(
              constraints.maxWidth,
              math.max(1, constraints.maxHeight * .55),
            );
            final box = Size(
              mode == 1 ? area.width / 2 : area.width,
              area.height,
            );
            final pixels =
                widget.result.width /
                fitted(box).width /
                MediaQuery.devicePixelRatioOf(context);
            return Column(
              children: [
                SizedBox.fromSize(
                  size: area,
                  child: ImageViewportSurface(child: images(area)),
                ),
                Expanded(
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 560),
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Wrap(
                              alignment: WrapAlignment.center,
                              spacing: 8,
                              children: [
                                for (var i = 0; i < labels.length; i++)
                                  ChoiceChip(
                                    label: Text(labels[i]),
                                    selected: mode == i,
                                    showCheckmark: false,
                                    onSelected: (_) => setState(() {
                                      if (mode == 2 && i == 2) {
                                        original = !original;
                                      }
                                      mode = i;
                                    }),
                                  ),
                              ],
                            ),
                            Wrap(
                              alignment: WrapAlignment.center,
                              spacing: 8,
                              children: [
                                ChoiceChip(
                                  selected: zoom == 1,
                                  showCheckmark: false,
                                  onSelected: (_) => resize(1),
                                  label: Text(l.workspace_fit),
                                ),
                                for (final scale in [1, 2])
                                  ChoiceChip(
                                    selected:
                                        zoom != 1 && zoom == pixels * scale,
                                    showCheckmark: false,
                                    onSelected: (_) => resize(pixels * scale),
                                    label: Text('${scale * 100}%'),
                                  ),
                              ],
                            ),
                            dimensions(l.editor_original, widget.source),
                            dimensions(l.img2img_directorResult, widget.result),
                            const Divider(height: 20),
                            Wrap(
                              alignment: WrapAlignment.spaceEvenly,
                              children: [
                                TextButton(
                                  onPressed: () =>
                                      GenerationSaveService.saveImages(
                                        context,
                                        ref,
                                        [widget.result],
                                      ),
                                  child: Text(l.creation_saveImage),
                                ),
                                TextButton(
                                  onPressed: () =>
                                      openCreation(context, ref, widget.result),
                                  child: Text(l.workspace_edit),
                                ),
                                FilledButton(
                                  onPressed: () => Navigator.pop(context),
                                  child: Text(l.editor_done),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _Reveal extends CustomClipper<Rect> {
  const _Reveal(this.fraction);
  final double fraction;
  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(0, 0, size.width * fraction, size.height);
  @override
  bool shouldReclip(_Reveal oldClipper) => fraction != oldClipper.fraction;
}
