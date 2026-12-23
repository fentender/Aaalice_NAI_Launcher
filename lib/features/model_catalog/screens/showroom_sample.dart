import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../shared/utils/localization_extension.dart';
import '../../../shared/widgets/common/image_viewport_surface.dart';
import '../../generation/providers/generation/local_generation_controller.dart';

class ShowroomSample extends ConsumerWidget {
  const ShowroomSample(
    this.resource, {
    super.key,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
  });

  factory ShowroomSample.thumbnail(Map slot) => ShowroomSample(
    slot['thumbnail'] as String,
    alignment: slotAlignment(slot),
  );

  static Alignment slotAlignment(Map slot) => Alignment(
    (slot['x'] as num?)?.toDouble() ?? 0,
    (slot['y'] as num?)?.toDouble() ?? 0,
  );

  final Alignment alignment;
  final String resource;
  final BoxFit fit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pc = ref.watch(localGenerationProvider);
    Widget missing() => Icon(
      Icons.broken_image_outlined,
      semanticLabel: context.l10n.localGallery_progressiveLoadError,
    );
    final cached = pc.sampleSync(resource);
    Widget buildImage(Uint8List bytes) => Image.memory(
      bytes,
      fit: fit,
      alignment: alignment,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => missing(),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: ImageViewportSurface(
        child: cached != null
            ? buildImage(cached)
            : FutureBuilder<Uint8List>(
                future: pc.sample(resource),
                builder: (context, snapshot) {
                  if (snapshot.hasError) return missing();
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Icon(Icons.image_outlined);
                  }
                  return buildImage(snapshot.requireData);
                },
              ),
      ),
    );
  }
}

/// 以被点选的资源为起点，翻页范围固定在该模型。
class SampleViewer extends StatefulWidget {
  const SampleViewer({
    super.key,
    required this.resources,
    required this.titles,
    required this.initial,
    this.controls,
  });
  final List<String> resources;
  final List<String> titles;
  final int initial;
  final Widget? Function(BuildContext, int)? controls;
  @override
  State<SampleViewer> createState() => _SampleViewerState();
}

class _SampleViewerState extends State<SampleViewer> {
  late int index = widget.initial;
  late final pages = PageController(initialPage: index);
  final zoom = TransformationController();
  bool enlarged = false;

  @override
  void dispose() {
    pages.dispose();
    zoom.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = MaterialLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(widget.titles[index]),
        ),
        actions: [
          IconButton(
            tooltip: l.previousPageTooltip,
            onPressed: index == 0 ? null : () => pages.jumpToPage(index - 1),
            icon: const Icon(Icons.chevron_left_rounded),
          ),
          MediaQuery.withClampedTextScaling(
            maxScaleFactor: 2,
            child: Text('${index + 1} / ${widget.resources.length}'),
          ),
          IconButton(
            tooltip: l.nextPageTooltip,
            onPressed: index + 1 == widget.resources.length
                ? null
                : () => pages.jumpToPage(index + 1),
            icon: const Icon(Icons.chevron_right_rounded),
          ),
        ],
      ),
      bottomNavigationBar: widget.controls?.call(context, index),
      body: SafeArea(
        child: InteractiveViewer(
          transformationController: zoom,
          onInteractionEnd: (_) {
            final scaled = zoom.value.getMaxScaleOnAxis() > 1;
            if (scaled != enlarged) setState(() => enlarged = scaled);
          },
          child: Dismissible(
            key: const ValueKey('showroom.viewer'),
            direction: enlarged ? DismissDirection.none : DismissDirection.down,
            dismissThresholds: const {DismissDirection.down: 0.16},
            confirmDismiss: (_) async {
              Navigator.pop(context);
              return false;
            },
            child: PageView.builder(
              controller: pages,
              itemCount: widget.resources.length,
              physics: enlarged ? const NeverScrollableScrollPhysics() : null,
              onPageChanged: (v) => setState(() {
                index = v;
                zoom.value = Matrix4.identity();
              }),
              itemBuilder: (_, i) =>
                  ShowroomSample(widget.resources[i], fit: BoxFit.contain),
            ),
          ),
        ),
      ),
    );
  }
}
