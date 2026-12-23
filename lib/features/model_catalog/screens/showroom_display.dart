part of 'model_showroom.dart';
class _BrowseDisplay extends StatelessWidget {
  const _BrowseDisplay(this.images);
  final List<Widget> images;

  @override
  Widget build(BuildContext context) {
    if (images.length < 2) return _DisplayLayout(images);
    return AspectRatio(
      aspectRatio: 340 / 182,
      child: PageView.builder(
        scrollBehavior: ScrollConfiguration.of(context).copyWith(
          dragDevices: {
            PointerDeviceKind.touch,
            PointerDeviceKind.mouse,
            PointerDeviceKind.stylus,
            PointerDeviceKind.trackpad,
          },
        ),
        itemCount: images.length,
        itemBuilder: (context, index) => _DisplayLayout([
          for (var slot = 0; slot < math.min(3, images.length); slot++)
            images[(index + slot) % images.length],
        ]),
      ),
    );
  }
}

class _DisplayLayout extends StatelessWidget {
  const _DisplayLayout(this.images);
  final List<Widget> images;

  @override
  Widget build(BuildContext context) => AspectRatio(
    aspectRatio: 340 / 182,
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(flex: 2, child: images.first),
        if (images.length > 1) ...[
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 6,
              children: [
                for (final t in images.skip(1).take(2)) Expanded(child: t),
              ],
            ),
          ),
        ],
      ],
    ),
  );
}

String _positionName(AppLocalizations l, int i) =>
    i == 0 ? l.showroom_mainImage : l.showroom_sideImage(i);

/// 目标取自当前成图回执，和画布里准备下次生成的模型无关。
ShowroomModel? displayTarget(
  LocalGenerationController pc,
  GeneratedImage image,
) {
  final receipt = image.computerReceipt;
  final canvas = receipt?.canvas;
  if (receipt == null || canvas == null || !image.canUseAsGenerationInput) {
    return null;
  }
  final card = pc.showcase(canvas.model);
  if (card == null) return null;
  final model = ShowroomModel(canvas.model, canvas.name, card, pc.models);
  return model.editable && _belongsToDisplay(model, image) ? model : null;
}

bool _belongsToDisplay(ShowroomModel model, GeneratedImage image) {
  final receipt = image.computerReceipt;
  final canvas = receipt?.canvas;
  return image.canUseAsGenerationInput &&
      canvas != null &&
      canvas.model == model.id &&
      canvas.operation != 'upscale' &&
      model.workflows.any(
        (w) =>
            w.id == receipt!.workflow &&
            w.canvas?.operation == canvas.operation,
      );
}

Future<bool?> editModelDisplay(
  BuildContext context,
  ShowroomModel model, {
  GeneratedImage? image,
  List<GeneratedImage> works = const [],
}) {
  final filteredWorks = works
      .where((w) => _belongsToDisplay(model, w))
      .toList();
  if (context.adaptiveWindow.isCompact) {
    return showSchemeSheet<bool>(
      context,
      (_) => _DisplayEditor(
        model: model,
        image: image,
        works: filteredWorks,
        compactSheet: true,
      ),
    );
  }
  return AdaptivePresenter.showForm<bool>(
    context: context,
    dialogWidth: _contentWidth,
    showHeader: false,
    builder: (_, scroll) => _DisplayEditor(
      model: model,
      image: image,
      works: filteredWorks,
      scroll: scroll,
    ),
  );
}

class _DisplayEditor extends ConsumerStatefulWidget {
  const _DisplayEditor({
    required this.model,
    required this.image,
    required this.works,
    this.scroll,
    this.compactSheet = false,
  });
  final ShowroomModel model;
  final GeneratedImage? image;
  final List<GeneratedImage> works;
  final ScrollController? scroll;
  final bool compactSheet;
  @override
  ConsumerState<_DisplayEditor> createState() => _DisplayEditorState();
}

class _Position {
  _Position.existing(Map source)
    : sample = source,
      work = null,
      alignment = ShowroomSample.slotAlignment(source);
  _Position.local(GeneratedImage image)
    : work = image,
      sample = null,
      alignment = Alignment.center;
  final Map? sample;
  final GeneratedImage? work;
  Alignment alignment;

  Future<Map<String, Object>> encode(ShowroomModel model, String code) async {
    final offset = {'x': alignment.x, 'y': alignment.y};
    final image = work;
    if (image == null) {
      final slot = model.featured.indexOf(sample);
      if (slot >= 0) return {...offset, 'slot': slot};
      return {...offset, 'image': sample!['image'] as String};
    }
    final receipt = image.computerReceipt!;
    final workflow = model.workflows.firstWhere(
      (w) => w.id == receipt.workflow,
    );
    final recipe = DisplayRecipe.fromReceipt(receipt, workflow, code);
    // 先在设备上只导出缩放后的像素，避免把源 PNG 的提示词、工作流和路径带到电脑。
    final data = await _displayPng(image.bytes);
    return {
      ...offset,
      'workflow': workflow.id,
      'inputs': recipe.inputs,
      'data': base64Encode(data),
    };
  }
}

Future<Uint8List> _displayPng(Uint8List bytes) async {
  final size = DecodedImageSize.readHeader(bytes);
  if (size == null) throw const FormatException('Invalid image');
  final (width, height) = size;
  final codec = await ui.instantiateImageCodec(
    bytes,
    targetWidth: width >= height ? 960 : null,
    targetHeight: height > width ? 960 : null,
    allowUpscaling: false,
  );
  try {
    final frame = await codec.getNextFrame();
    try {
      final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) throw const FormatException('Invalid image');
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      frame.image.dispose();
    }
  } finally {
    codec.dispose();
  }
}

class _DisplayEditorState extends ConsumerState<_DisplayEditor> {
  bool get managing => widget.image == null;
  late final original = [
    for (final slot in widget.model.display)
      slot == null ? null : _Position.existing(slot),
  ];
  late final positions = [...original];
  late int? selected = managing ? 0 : null;
  bool changed = false;
  bool syncing = false;
  String? error;

  bool isDefault(int i) {
    final position = positions[i];
    if (position == null) return true;
    return position.work == null &&
        position.alignment == Alignment.center &&
        position.sample!['image'] ==
            widget.model.samples.elementAtOrNull(i)?['image'];
  }

  void select(int i) {
    setState(() {
      if (widget.image case final image?) {
        if (selected != null) positions[selected!] = original[selected!];
        positions[i] = _Position.local(image);
        changed = true;
      }
      selected = i;
    });
  }

  void restore(int i) {
    changed = true;
    final sample = widget.model.samples.elementAtOrNull(i);
    positions[i] = sample == null ? null : _Position.existing(sample);
  }

  void frame(int i, Size view, Size image, Offset delta) {
    final factor = math.max(
      view.width / image.width,
      view.height / image.height,
    );
    double shift(double value, double delta, double excess) => excess < 0.5
        ? value
        : (value - 2 * delta / excess).clamp(-1.0, 1.0).toDouble();
    final p = positions[i]!;
    setState(() {
      selected = i;
      changed = true;
      p.alignment = Alignment(
        shift(p.alignment.x, delta.dx, image.width * factor - view.width),
        shift(p.alignment.y, delta.dy, image.height * factor - view.height),
      );
    });
  }

  Future<void> sync() async {
    final l = context.l10n;
    setState(() {
      syncing = true;
      error = null;
    });
    try {
      final pc = ref.read(localGenerationProvider);
      final slots = <Map<String, Object>?>[
        for (var i = 0; i < 3; i++)
          isDefault(i)
              ? null
              : await positions[i]!.encode(widget.model, pc.code),
      ];
      if (!mounted) return;
      final saved = await pc.syncDisplay(widget.model.snapshot!, slots);
      if (!mounted) return;
      if (saved) {
        Navigator.pop(context, true);
      } else {
        error = l.showroom_displayChanged;
      }
    } on DioException catch (e) {
      error = switch (e.response?.statusCode) {
        409 => l.showroom_displayChanged,
        403 => l.networkError_forbidden,
        _ => l.showroom_syncFailed,
      };
    } on FormatException {
      error = l.showroom_syncFailed;
    } finally {
      if (mounted) setState(() => syncing = false);
    }
  }

  Widget picture(int i, _Position position, Uint8List data) {
    final size = DecodedImageSize.readHeader(data);
    if (size == null) return const Icon(Icons.broken_image_outlined);
    final canAdjust = managing || selected == i;
    return LayoutBuilder(
      builder: (context, box) {
        final imageSize = Size(size.$1.toDouble(), size.$2.toDouble());
        final view = box.biggest;
        void move(DragUpdateDetails details) => frame(i, view, imageSize, details.delta);
        // 仅占用 BoxFit.cover 实际裁切的轴，另一轴仍可滚动表单。
        return GestureDetector(
          dragStartBehavior: DragStartBehavior.down,
          onVerticalDragUpdate: canAdjust && imageSize.aspectRatio < view.aspectRatio ? move : null,
          onHorizontalDragUpdate: canAdjust && imageSize.aspectRatio > view.aspectRatio ? move : null,
          child: ImageViewportSurface(
            child: Image.memory(
              data,
              fit: BoxFit.cover,
              alignment: position.alignment,
              cacheWidth: size.$1 > 960 ? 960 : null,
            ),
          ),
        );
      },
    );
  }

  Widget preview(int i) {
    final colors = CreationTheme.of(context).colorScheme;
    final position = positions[i];
    if (position == null) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surfaceContainer,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Center(
          child: Icon(
            Icons.add_photo_alternate_outlined,
            size: 28,
            color: colors.onSurfaceVariant.withValues(alpha: 0.72),
          ),
        ),
      );
    }
    if (position.work case final work?) return picture(i, position, work.bytes);
    return FutureBuilder<Uint8List>(
      future: ref
          .read(localGenerationProvider)
          .sample(position.sample!['thumbnail'] as String),
      builder: (context, result) {
        if (result.hasError) {
          return DecoratedBox(
            decoration: BoxDecoration(
              color: colors.surfaceContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Center(
              child: Icon(
                Icons.broken_image_outlined,
                color: colors.onSurfaceVariant,
                semanticLabel: context.l10n.localGallery_progressiveLoadError,
              ),
            ),
          );
        }
        if (!result.hasData) {
          return DecoratedBox(
            decoration: BoxDecoration(
              color: colors.surfaceContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Center(
              child: Icon(
                Icons.image_outlined,
                color: colors.onSurfaceVariant.withValues(alpha: 0.65),
              ),
            ),
          );
        }
        return picture(i, position, result.requireData);
      },
    );
  }

  Widget slot(int i) {
    final name = _positionName(context.l10n, i);
    final colors = CreationTheme.of(context).colorScheme;
    final selectedHere = selected == i;
    final item = Semantics(
      label: name,
      selected: selectedHere,
      button: true,
      child: InkWell(
        key: ValueKey('display.slot.$i'),
        borderRadius: BorderRadius.circular(12),
        onTap: () => select(i),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Stack(
            fit: StackFit.expand,
            children: [
              preview(i),
              Positioned(
                left: 6,
                top: 6,
                right: 6,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.58),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 3,
                      ),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: ExcludeSemantics(
                          child: Text(
                            name,
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: ImageViewportSurface.foreground,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: selectedHere
                          ? colors.primary
                          : colors.onSurface.withValues(alpha: 0.08),
                      width: selectedHere ? 2 : 1,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (!managing) return item;
    return DragTarget<int>(
      onWillAcceptWithDetails: (d) => d.data != i,
      onAcceptWithDetails: (d) => setState(() {
        changed = true;
        final from = d.data;
        final previous = positions[i];
        positions[i] = positions[from];
        positions[from] = previous;
        selected = i;
      }),
      builder: (_, candidates, _) => LongPressDraggable<int>(
        data: i,
        maxSimultaneousDrags: positions[i] == null ? 0 : 1,
        feedback: Material(
          color: Colors.transparent,
          child: SizedBox.square(dimension: 84, child: preview(i)),
        ),
        child: Opacity(opacity: candidates.isEmpty ? 1 : .6, child: item),
      ),
    );
  }

  Widget _secondaryButton({
    required ColorScheme colors,
    required String label,
    required VoidCallback? onPressed,
    double minHeight = 45,
    double radius = 12,
    double horizontalPadding = 18,
  }) {
    final enabled = onPressed != null;
    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        minimumSize: Size(0, minHeight),
        padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
        backgroundColor: enabled
            ? colors.surfaceContainer
            : colors.surfaceContainer.withValues(alpha: 0.45),
        foregroundColor: colors.onSurface,
        disabledForegroundColor: colors.onSurfaceVariant.withValues(
          alpha: 0.45,
        ),
        side: BorderSide(
          color: enabled
              ? colors.onSurface.withValues(alpha: 0.14)
              : colors.onSurface.withValues(alpha: 0.06),
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
        ),
        textStyle: TextStyle(
          fontSize: minHeight >= 44 ? 15 : 13,
          fontWeight: FontWeight.w600,
        ),
      ),
      child: Text(label),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = CreationTheme.of(context);
    final colors = theme.colorScheme;
    final canSync = !syncing && changed;
    return PopScope(
      canPop: !syncing,
      child: Theme(
        data: theme,
        child: Material(
          color: schemePanelColor(colors),
          child: SafeArea(
            top: false,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.88,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      18,
                      widget.compactSheet ? 9 : 14,
                      10,
                      6,
                    ),
                    child: Column(
                      children: [
                        if (widget.compactSheet) ...[
                          Container(
                            width: 35,
                            height: 4,
                            decoration: BoxDecoration(
                              color: colors.onSurfaceVariant.withValues(
                                alpha: 0.50,
                              ),
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                          const SizedBox(height: 6),
                        ],
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                managing
                                    ? l.showroom_manageDisplay
                                    : l.showroom_displayTitle,
                                style: theme.textTheme.titleLarge?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: l.common_close,
                              icon: Icon(
                                Icons.close,
                                color: colors.onSurfaceVariant,
                              ),
                              onPressed: syncing
                                  ? null
                                  : () => Navigator.maybePop(context),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  Flexible(
                    child: SingleChildScrollView(
                      controller: widget.scroll,
                      padding: const EdgeInsets.fromLTRB(18, 4, 18, 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          AbsorbPointer(
                            absorbing: syncing,
                            child: _DisplayLayout([
                              for (var i = 0; i < 3; i++) slot(i),
                            ]),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            l.showroom_pickPosition,
                            style: TextStyle(
                              fontSize: 13,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                          if (managing) ...[
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                _secondaryButton(
                                  colors: colors,
                                  label: l.showroom_restoreSlot,
                                  minHeight: 36,
                                  radius: 10,
                                  horizontalPadding: 14,
                                  onPressed: syncing || isDefault(selected!)
                                      ? null
                                      : () => setState(
                                          () => restore(selected!),
                                        ),
                                ),
                                _secondaryButton(
                                  colors: colors,
                                  label: l.showroom_restoreAll,
                                  minHeight: 36,
                                  radius: 10,
                                  horizontalPadding: 14,
                                  onPressed:
                                      syncing ||
                                          List.generate(
                                            3,
                                            isDefault,
                                          ).every((v) => v)
                                      ? null
                                      : () => setState(() {
                                          for (var i = 0; i < 3; i++) {
                                            restore(i);
                                          }
                                        }),
                                ),
                              ],
                            ),
                            if (widget.works.isNotEmpty) ...[
                              const SizedBox(height: 16),
                              Text(
                                l.showroom_mine,
                                style: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 8),
                              SizedBox(
                                height: 96,
                                child: ListView.separated(
                                  scrollDirection: Axis.horizontal,
                                  itemCount: widget.works.length,
                                  separatorBuilder: (_, _) =>
                                      const SizedBox(width: 8),
                                  itemBuilder: (_, i) {
                                    final image = widget.works[i];
                                    return InkWell(
                                      key: ValueKey('display.work.${image.id}'),
                                      borderRadius: BorderRadius.circular(12),
                                      onTap: syncing
                                          ? null
                                          : () => setState(() {
                                              positions[selected!] =
                                                  _Position.local(image);
                                              changed = true;
                                            }),
                                      child: ClipRRect(
                                        borderRadius: BorderRadius.circular(12),
                                        child: ImageViewportSurface(
                                          child: Image.memory(
                                            image.bytes,
                                            width: 96,
                                            height: 96,
                                            fit: BoxFit.cover,
                                            cacheWidth: 256,
                                            semanticLabel:
                                                '${l.showroom_mine} ${i + 1}',
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ),
                            ],
                          ],
                          if (error != null) ...[
                            const SizedBox(height: 10),
                            Text(
                              error!,
                              style: TextStyle(color: colors.error),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      border: Border(
                        top: BorderSide(
                          color: colors.onSurface.withValues(alpha: 0.08),
                        ),
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(18, 12, 18, 14),
                      child: Row(
                        spacing: 12,
                        children: [
                          _secondaryButton(
                            colors: colors,
                            label: l.common_cancel,
                            onPressed: syncing
                                ? null
                                : () => Navigator.maybePop(context),
                          ),
                          Expanded(
                            child: FilledButton(
                              onPressed: canSync ? sync : null,
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(0, 45),
                                backgroundColor: colors.primary,
                                foregroundColor: colors.onPrimary,
                                disabledBackgroundColor: colors.onSurface
                                    .withValues(alpha: 0.08),
                                disabledForegroundColor: colors.onSurfaceVariant
                                    .withValues(alpha: 0.52),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                textStyle: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              child: syncing
                                  ? const SizedBox.square(
                                      dimension: 20,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : Text(l.showroom_syncDisplay),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
