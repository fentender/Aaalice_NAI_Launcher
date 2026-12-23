part of 'model_showroom.dart';

/// 展厅卡片预览严格按每页 3 张翻页，不循环、不重复补位；多于 1 页时在底部显示克制指示器。
class _BrowseDisplay extends StatefulWidget {
  const _BrowseDisplay(this.images);
  final List<Widget> images;

  @override
  State<_BrowseDisplay> createState() => _BrowseDisplayState();
}

class _BrowseDisplayState extends State<_BrowseDisplay> {
  int _page = 0;

  @override
  void didUpdateWidget(covariant _BrowseDisplay oldWidget) {
    super.didUpdateWidget(oldWidget);
    final count = _pageCount;
    if (_page >= count && count > 0) {
      _page = count - 1;
    }
  }

  int get _pageCount =>
      widget.images.isEmpty ? 0 : (widget.images.length / 3).ceil();

  @override
  Widget build(BuildContext context) {
    final images = widget.images;
    if (images.isEmpty) return const SizedBox.shrink();
    final pageCount = _pageCount;
    if (pageCount <= 1) return _DisplayLayout(images);
    final colors = Theme.of(context).colorScheme;
    return AspectRatio(
      aspectRatio: 340 / 182,
      child: Stack(
        fit: StackFit.expand,
        children: [
          PageView.builder(
            scrollBehavior: ScrollConfiguration.of(context).copyWith(
              dragDevices: {
                PointerDeviceKind.touch,
                PointerDeviceKind.mouse,
                PointerDeviceKind.stylus,
                PointerDeviceKind.trackpad,
              },
            ),
            itemCount: pageCount,
            onPageChanged: (value) => setState(() => _page = value),
            itemBuilder: (_, page) =>
                _DisplayLayout(images.skip(page * 3).take(3).toList()),
          ),
          Positioned(
            bottom: 8,
            left: 0,
            right: 0,
            child: IgnorePointer(
              child: Center(
                child: DecoratedBox(
                  key: const ValueKey('showroom.pageIndicator'),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 5,
                      children: [
                        for (var i = 0; i < pageCount; i++)
                          AnimatedContainer(
                            duration: const Duration(milliseconds: 180),
                            width: i == _page ? 14 : 6,
                            height: 6,
                            decoration: BoxDecoration(
                              color: i == _page
                                  ? colors.primary
                                  : Colors.white.withValues(alpha: 0.55),
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DisplayLayout extends StatelessWidget {
  const _DisplayLayout(this.images);
  final List<Widget> images;

  @override
  Widget build(BuildContext context) {
    if (images.isEmpty) return const SizedBox.shrink();
    return AspectRatio(
      aspectRatio: 340 / 182,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(flex: images.length > 1 ? 2 : 1, child: images.first),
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
}

String _sceneLabel(AppLocalizations l, int i) => switch (i) {
  0 => l.showroom_scenePortrait,
  1 => l.showroom_sceneLandscape,
  2 => l.showroom_sceneCity,
  _ => '',
};

String _positionName(AppLocalizations l, int i) {
  if (i >= 0 && i < 3) return '${i + 1} · ${_sceneLabel(l, i)}';
  return l.showroom_displayNumber(i + 1);
}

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
  // 管理模式统一进入「展图与作品」一体化页面。
  if (image == null) {
    return openShowroomWorkspace(
      context,
      model: model,
      works: filteredWorks,
    );
  }
  if (context.adaptiveWindow.isCompact) {
    return showSchemeSheet<bool>(
      context,
      (_) => _QuickDisplaySetter(model: model, image: image, compactSheet: true),
    );
  }
  return AdaptivePresenter.showForm<bool>(
    context: context,
    dialogWidth: _contentWidth,
    showHeader: false,
    builder: (_, scroll) =>
        _QuickDisplaySetter(model: model, image: image, scroll: scroll),
  );
}

/// 展图与作品一体化页面：上半区为前 3 固定场景 + 自由展图队列，下半区为本模型作品网格。
Future<bool?> openShowroomWorkspace(
  BuildContext context, {
  required ShowroomModel model,
  required List<GeneratedImage> works,
  Future<List<GalleryImageRecord>>? archivedFuture,
  Future<GeneratedImage?> Function(BuildContext, GalleryImageRecord)?
  loadArchived,
  String? Function()? getPersonalCover,
  Future<void> Function(String?)? onSetPersonalCover,
  Future<void> Function(BuildContext, GeneratedImage?, String?)? onAddToAlbum,
  Future<void> Function(
    BuildContext, {
    required GeneratedImage? image,
    required GalleryImageRecord? entry,
    required String? path,
    required VoidCallback onRemoved,
  })?
  onDeleteWork,
  ValueChanged<String>? onOpenInCanvas,
  VoidCallback? onChanged,
}) {
  return Navigator.push<bool>(
    context,
    _showroomRoute(
      builder: (_) => _ShowroomWorkspacePage(
        model: model,
        works: works,
        archivedFuture: archivedFuture,
        loadArchived: loadArchived,
        getPersonalCover: getPersonalCover,
        onSetPersonalCover: onSetPersonalCover,
        onAddToAlbum: onAddToAlbum,
        onDeleteWork: onDeleteWork,
        onOpenInCanvas: onOpenInCanvas,
        onChanged: onChanged,
      ),
    ),
  );
}

class _Position {
  _Position.existing(Map source, {this.originSlot})
    : sample = source,
      work = null,
      workKey = null,
      alignment = ShowroomSample.slotAlignment(source);
  _Position.local(GeneratedImage image, {this.workKey})
    : work = image,
      sample = null,
      originSlot = null,
      alignment = Alignment.center;

  final Map? sample;
  final GeneratedImage? work;
  final String? workKey;
  final int? originSlot;
  Alignment alignment;

  String? get identityKey {
    if (workKey != null) return workKey;
    if (work != null) return work!.filePath ?? work!.id;
    return sample?['image'] as String?;
  }

  Future<Map<String, Object>> encode(ShowroomModel model, String code) async {
    final offset = {'x': alignment.x, 'y': alignment.y};
    final image = work;
    if (image == null) {
      final slot = originSlot ?? model.featured.indexOf(sample);
      if (slot >= 0 && slot < model.featured.length) {
        return {...offset, 'slot': slot};
      }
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

String _displaySyncError(
  BuildContext context,
  DioException error,
  int slotCount,
) {
  final l = context.l10n;
  return switch (error.response?.statusCode) {
    409 => l.showroom_displayChanged,
    403 => l.networkError_forbidden,
    400 when slotCount > 3 => l.showroom_legacyGatewayLimit,
    _ => l.showroom_syncFailed,
  };
}

Widget _positionPreviewImage(
  BuildContext context,
  WidgetRef ref,
  _Position? position, {
  BoxFit fit = BoxFit.cover,
  Alignment? alignment,
  Widget Function(Uint8List data)? builder,
}) {
  final colors = CreationTheme.of(context).colorScheme;
  Widget placeholder(IconData icon, {String? semanticLabel}) => DecoratedBox(
    decoration: BoxDecoration(
      color: colors.surfaceContainer,
      borderRadius: BorderRadius.circular(12),
    ),
    child: Center(
      child: Icon(
        icon,
        size: 26,
        color: colors.onSurfaceVariant.withValues(alpha: 0.65),
        semanticLabel: semanticLabel,
      ),
    ),
  );
  if (position == null) {
    return placeholder(Icons.add_photo_alternate_outlined);
  }
  Widget render(Uint8List data) =>
      builder?.call(data) ??
      ImageViewportSurface(
        child: Image.memory(
          data,
          fit: fit,
          alignment: alignment ?? position.alignment,
          gaplessPlayback: true,
          cacheWidth: 420,
        ),
      );
  if (position.work case final work?) return render(work.bytes);
  final resource = position.sample!['thumbnail'] as String;
  final pc = ref.read(localGenerationProvider);
  final sync = pc.sampleSync(resource);
  if (sync != null) return render(sync);
  return FutureBuilder<Uint8List>(
    future: pc.sample(resource),
    builder: (context, result) {
      if (result.hasError) {
        return placeholder(
          Icons.broken_image_outlined,
          semanticLabel: context.l10n.localGallery_progressiveLoadError,
        );
      }
      if (!result.hasData) return placeholder(Icons.image_outlined);
      return render(result.requireData);
    },
  );
}

Future<Alignment?> _showFocusCropSheet(
  BuildContext context,
  WidgetRef ref,
  _Position position,
  String title,
) {
  var alignment = position.alignment;
  return showSchemeSheet<Alignment>(
    context,
    (sheet) => StatefulBuilder(
      builder: (sheet, refresh) {
        final theme = CreationTheme.of(sheet);
        final colors = theme.colorScheme;
        final l = sheet.l10n;
        return Theme(
          data: theme,
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: l.common_close,
                        onPressed: () => Navigator.pop(sheet),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  Text(
                    l.showroom_focusHint,
                    style: TextStyle(
                      fontSize: 13,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                  AspectRatio(
                    aspectRatio: 16 / 10,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: _positionPreviewImage(
                        sheet,
                        ref,
                        position,
                        alignment: alignment,
                        builder: (data) {
                          final size = DecodedImageSize.readHeader(data);
                          if (size == null) {
                            return const Icon(Icons.broken_image_outlined);
                          }
                          return LayoutBuilder(
                            builder: (_, box) {
                              final imageSize = Size(
                                size.$1.toDouble(),
                                size.$2.toDouble(),
                              );
                              final view = box.biggest;
                              final factor = math.max(
                                view.width / imageSize.width,
                                view.height / imageSize.height,
                              );
                              double shift(
                                double value,
                                double delta,
                                double excess,
                              ) => excess < 0.5
                                  ? value
                                  : (value - 2 * delta / excess)
                                        .clamp(-1.0, 1.0)
                                        .toDouble();
                              void move(DragUpdateDetails d) => refresh(() {
                                alignment = Alignment(
                                  shift(
                                    alignment.x,
                                    d.delta.dx,
                                    imageSize.width * factor - view.width,
                                  ),
                                  shift(
                                    alignment.y,
                                    d.delta.dy,
                                    imageSize.height * factor - view.height,
                                  ),
                                );
                              });
                              return GestureDetector(
                                dragStartBehavior: DragStartBehavior.down,
                                onVerticalDragUpdate:
                                    imageSize.aspectRatio < view.aspectRatio
                                    ? move
                                    : null,
                                onHorizontalDragUpdate:
                                    imageSize.aspectRatio > view.aspectRatio
                                    ? move
                                    : null,
                                child: ImageViewportSurface(
                                  child: Image.memory(
                                    data,
                                    fit: BoxFit.cover,
                                    alignment: alignment,
                                    gaplessPlayback: true,
                                    cacheWidth: size.$1 > 960 ? 960 : null,
                                  ),
                                ),
                              );
                            },
                          );
                        },
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    spacing: 12,
                    children: [
                      OutlinedButton(
                        onPressed: () => refresh(() => alignment = Alignment.center),
                        child: Text(l.common_reset),
                      ),
                      Expanded(
                        child: FilledButton(
                          onPressed: () => Navigator.pop(sheet, alignment),
                          child: Text(l.common_confirm),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}

/// 一体化「展图与作品」页面。
class _ShowroomWorkspacePage extends ConsumerStatefulWidget {
  const _ShowroomWorkspacePage({
    required this.model,
    required this.works,
    this.archivedFuture,
    this.loadArchived,
    this.getPersonalCover,
    this.onSetPersonalCover,
    this.onAddToAlbum,
    this.onDeleteWork,
    this.onOpenInCanvas,
    this.onChanged,
  });

  final ShowroomModel model;
  final List<GeneratedImage> works;
  final Future<List<GalleryImageRecord>>? archivedFuture;
  final Future<GeneratedImage?> Function(BuildContext, GalleryImageRecord)?
  loadArchived;
  final String? Function()? getPersonalCover;
  final Future<void> Function(String?)? onSetPersonalCover;
  final Future<void> Function(BuildContext, GeneratedImage?, String?)?
  onAddToAlbum;
  final Future<void> Function(
    BuildContext, {
    required GeneratedImage? image,
    required GalleryImageRecord? entry,
    required String? path,
    required VoidCallback onRemoved,
  })?
  onDeleteWork;
  final ValueChanged<String>? onOpenInCanvas;
  final VoidCallback? onChanged;

  @override
  ConsumerState<_ShowroomWorkspacePage> createState() =>
      _ShowroomWorkspacePageState();
}

enum _WorkspaceWorkAction { album, cover, scene0, scene1, scene2, delete }

class _ShowroomWorkspacePageState
    extends ConsumerState<_ShowroomWorkspacePage> {
  late ShowroomModel _model = widget.model;
  late List<_Position?> _positions = _initPositions(widget.model);
  late final List<GeneratedImage> _visibleWorks = List.of(widget.works);
  final _removedPaths = <String>{};
  int? _selected;
  bool _dirty = false;
  bool _syncing = false;
  bool _savedOnce = false;
  String? _error;

  static List<_Position?> _initPositions(ShowroomModel model) {
    final result = <_Position?>[];
    for (var i = 0; i < 3; i++) {
      final explicit = model.featured.elementAtOrNull(i);
      if (explicit != null) {
        result.add(_Position.existing(explicit, originSlot: i));
      } else {
        final fallback = model.defaultSampleFor(i);
        result.add(fallback == null ? null : _Position.existing(fallback));
      }
    }
    for (var i = 3; i < model.featured.length; i++) {
      final slot = model.featured[i];
      if (slot != null) {
        result.add(_Position.existing(slot, originSlot: i));
      }
    }
    return result;
  }

  bool _isDefaultSlot(int i) {
    if (i < 0 || i >= 3) return false;
    final position = _positions[i];
    if (position == null) return true;
    final fallback = _model.defaultSampleFor(i);
    return position.work == null &&
        position.alignment == Alignment.center &&
        fallback != null &&
        position.sample?['image'] == fallback['image'];
  }

  bool get _hasAnyCustom =>
      _positions.length > 3 ||
      List.generate(3, (i) => !_isDefaultSlot(i)).any((v) => v);

  int _findWorkIndex(String workKey, {String? imageId}) =>
      _positions.indexWhere(
        (p) =>
            p != null &&
            (p.identityKey == workKey ||
                (imageId != null && p.work?.id == imageId)),
      );

  void _restoreSlot(int i) {
    if (i < 0 || i >= 3) return;
    final fallback = _model.defaultSampleFor(i);
    setState(() {
      _positions[i] = fallback == null ? null : _Position.existing(fallback);
      _dirty = true;
      _error = null;
    });
  }

  void _restoreAll() {
    setState(() {
      _positions = [
        for (var i = 0; i < 3; i++)
          _model.defaultSampleFor(i) == null
              ? null
              : _Position.existing(_model.defaultSampleFor(i)!),
      ];
      _selected = (_selected != null && _selected! < 3) ? _selected : 0;
      _dirty = true;
      _error = null;
    });
  }

  void _removeSlot(int i) {
    if (i < 3) {
      _restoreSlot(i);
      return;
    }
    setState(() {
      _positions.removeAt(i);
      if (_selected == i) {
        _selected = null;
      } else if (_selected != null && _selected! > i) {
        _selected = _selected! - 1;
      }
      _dirty = true;
      _error = null;
    });
  }

  void _moveCustom(int i, int delta) {
    final target = i + delta;
    if (i < 3 || target < 3 || target >= _positions.length) return;
    setState(() {
      final item = _positions.removeAt(i);
      _positions.insert(target, item);
      _selected = target;
      _dirty = true;
    });
  }

  void _moveToScene(int from, int scene) {
    if (from < 3 || scene < 0 || scene >= 3) return;
    setState(() {
      final item = _positions[from];
      final previous = _positions[scene];
      _positions[scene] = item;
      if (previous != null && !_isDefaultSnapshot(scene, previous)) {
        _positions[from] = previous;
      } else {
        _positions.removeAt(from);
      }
      _selected = scene;
      _dirty = true;
      _error = null;
    });
  }

  bool _isDefaultSnapshot(int scene, _Position pos) {
    final fallback = _model.defaultSampleFor(scene);
    return pos.work == null &&
        pos.alignment == Alignment.center &&
        fallback != null &&
        pos.sample?['image'] == fallback['image'];
  }

  void _placeWork(GeneratedImage work, String workKey, {int? targetSlot}) {
    setState(() {
      final existing = _findWorkIndex(workKey);
      if (targetSlot != null && targetSlot >= 0 && targetSlot < 3) {
        if (existing >= 3) {
          _positions.removeAt(existing);
        } else if (existing >= 0 && existing != targetSlot) {
          final fallback = _model.defaultSampleFor(existing);
          _positions[existing] = fallback == null
              ? null
              : _Position.existing(fallback);
        }
        _positions[targetSlot] = _Position.local(work, workKey: workKey);
        _selected = targetSlot;
      } else {
        if (existing >= 0) return;
        _positions.add(_Position.local(work, workKey: workKey));
        _selected = _positions.length - 1;
      }
      _dirty = true;
      _error = null;
    });
  }

  Future<void> _adjustFocus(int i) async {
    final position = _positions.elementAtOrNull(i);
    if (position == null) return;
    final next = await _showFocusCropSheet(
      context,
      ref,
      position,
      _positionName(context.l10n, i),
    );
    if (next == null || !mounted || next == position.alignment) return;
    setState(() {
      position.alignment = next;
      _dirty = true;
    });
  }

  Future<void> _sync() async {
    final l = context.l10n;
    final pc = ref.read(localGenerationProvider);
    final slotsCount = _positions.length;
    setState(() {
      _syncing = true;
      _error = null;
    });
    try {
      final slots = <Map<String, Object>?>[
        for (var i = 0; i < 3; i++)
          _isDefaultSlot(i) ? null : await _positions[i]!.encode(_model, pc.code),
        for (var i = 3; i < _positions.length; i++)
          if (_positions[i] case final pos?) await pos.encode(_model, pc.code),
      ];
      if (!mounted) return;
      final saved = await pc.syncDisplay(_model.snapshot!, slots);
      if (!mounted) return;
      if (saved) {
        final card = pc.showcase(_model.id);
        setState(() {
          if (card != null) {
            _model = ShowroomModel(_model.id, _model.name, card, pc.models);
            _positions = _initPositions(_model);
          }
          _dirty = false;
          _savedOnce = true;
        });
        widget.onChanged?.call();
      } else {
        setState(() => _error = l.showroom_displayChanged);
      }
    } on DioException catch (e) {
      if (mounted) {
        setState(() => _error = _displaySyncError(context, e, slotsCount));
      }
    } on FormatException {
      if (mounted) setState(() => _error = l.showroom_syncFailed);
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<bool> _confirmDiscardIfNeeded() async {
    if (!_dirty) return true;
    final l = context.l10n;
    final discard = await ThemedConfirmDialog.show(
      context: context,
      title: l.showroom_discardTitle,
      content: '',
      confirmText: l.showroom_discardConfirm,
      cancelText: l.showroom_discardKeep,
      type: ThemedConfirmDialogType.warning,
    );
    return discard;
  }

  Widget _queueCard(int i, ColorScheme colors) {
    final l = context.l10n;
    final position = _positions[i];
    final isScene = i < 3;
    final selectedHere = _selected == i;
    final isDefault = isScene && _isDefaultSlot(i);
    final badgeText = isScene ? _positionName(l, i) : '${i + 1}';

    return SizedBox(
      width: isScene ? 104 : 88,
      child: InkWell(
        key: ValueKey('display.slot.$i'),
        borderRadius: BorderRadius.circular(12),
        onTap: _syncing
            ? null
            : () => setState(() => _selected = selectedHere ? null : i),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: 1,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: _positionPreviewImage(context, ref, position),
                  ),
                  Positioned(
                    left: 5,
                    top: 5,
                    right: 5,
                    child: Row(
                      children: [
                        Flexible(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: isScene
                                  ? Colors.black.withValues(alpha: 0.68)
                                  : Colors.black.withValues(alpha: 0.56),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 2,
                              ),
                              child: Text(
                                badgeText,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (i == 0 || isDefault)
                    Positioned(
                      left: 5,
                      right: 5,
                      bottom: 5,
                      child: Row(
                        spacing: 4,
                        children: [
                          if (i == 0)
                            Flexible(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: colors.primary.withValues(alpha: 0.90),
                                  borderRadius: BorderRadius.circular(5),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 1.5,
                                  ),
                                  child: Text(
                                    l.showroom_sceneCoverBadge,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w600,
                                      color: colors.onPrimary,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          if (isDefault)
                            Flexible(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.60),
                                  borderRadius: BorderRadius.circular(5),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 1.5,
                                  ),
                                  child: Text(
                                    l.showroom_defaultBadge,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.white.withValues(
                                        alpha: 0.90,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: selectedHere
                              ? colors.primary
                              : Colors.transparent,
                          width: 2,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _actionChip({
    required ColorScheme colors,
    required IconData icon,
    required String label,
    required VoidCallback? onTap,
    bool danger = false,
  }) {
    final enabled = onTap != null;
    final fg = !enabled
        ? colors.onSurfaceVariant.withValues(alpha: 0.45)
        : danger
        ? colors.error
        : colors.onSurface;
    return Material(
      color: enabled
          ? colors.surfaceContainer
          : colors.surfaceContainer.withValues(alpha: 0.45),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 4,
            children: [
              Icon(icon, size: 15, color: fg),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _selectedActions(ColorScheme colors) {
    final l = context.l10n;
    final idx = _selected;
    if (idx == null || idx >= _positions.length) {
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Row(
          children: [
            Expanded(
              child: Text(
                l.showroom_fixedScenesHint,
                style: TextStyle(
                  fontSize: 12.5,
                  color: colors.onSurfaceVariant,
                ),
              ),
            ),
            if (_hasAnyCustom && _model.editable)
              TextButton(
                onPressed: _syncing ? null : _restoreAll,
                child: Text(l.showroom_restoreAll),
              ),
          ],
        ),
      );
    }
    final isScene = idx < 3;
    final hasImage = _positions[idx] != null;
    final isDefault = isScene && _isDefaultSlot(idx);
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          if (isScene && _model.editable)
            Text(
              l.showroom_pickReplaceHint(_positionName(l, idx)),
              style: TextStyle(fontSize: 12.5, color: colors.primary),
            ),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (hasImage)
                _actionChip(
                  colors: colors,
                  icon: Icons.center_focus_strong_outlined,
                  label: l.showroom_adjustFocus,
                  onTap: _syncing ? null : () => _adjustFocus(idx),
                ),
              if (isScene) ...[
                _actionChip(
                  colors: colors,
                  icon: Icons.restore_rounded,
                  label: l.showroom_restoreSlot,
                  onTap: _syncing || isDefault ? null : () => _restoreSlot(idx),
                ),
              ] else ...[
                _actionChip(
                  colors: colors,
                  icon: Icons.arrow_back_rounded,
                  label: l.showroom_moveLeft,
                  onTap: _syncing || idx <= 3 ? null : () => _moveCustom(idx, -1),
                ),
                _actionChip(
                  colors: colors,
                  icon: Icons.arrow_forward_rounded,
                  label: l.showroom_moveRight,
                  onTap: _syncing || idx >= _positions.length - 1
                      ? null
                      : () => _moveCustom(idx, 1),
                ),
                PopupMenuButton<int>(
                  tooltip: l.showroom_moveToScene,
                  color: schemePanelColor(colors),
                  onSelected: (scene) => _moveToScene(idx, scene),
                  itemBuilder: (_) => [
                    for (var s = 0; s < 3; s++)
                      PopupMenuItem(
                        value: s,
                        child: Text(_positionName(l, s)),
                      ),
                  ],
                  child: AbsorbPointer(
                    child: _actionChip(
                      colors: colors,
                      icon: Icons.swap_horiz_rounded,
                      label: l.showroom_moveToScene,
                      onTap: _syncing ? null : () {},
                    ),
                  ),
                ),
                _actionChip(
                  colors: colors,
                  icon: Icons.close_rounded,
                  label: l.showroom_removeDisplay,
                  danger: true,
                  onTap: _syncing ? null : () => _removeSlot(idx),
                ),
              ],
              if (_hasAnyCustom && _model.editable)
                _actionChip(
                  colors: colors,
                  icon: Icons.restart_alt_rounded,
                  label: l.showroom_restoreAll,
                  onTap: _syncing ? null : _restoreAll,
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _queueSection(ColorScheme colors, bool editable) {
    final customCount = math.max(0, _positions.length - 3);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.primary.withValues(alpha: 0.07),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: Row(
                      spacing: 6,
                      children: [
                        for (var i = 0; i < 3; i++) _queueCard(i, colors),
                      ],
                    ),
                  ),
                ),
                if (customCount > 0) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 14,
                    ),
                    child: Container(
                      width: 1,
                      height: 60,
                      color: colors.onSurface.withValues(alpha: 0.14),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Row(
                      spacing: 6,
                      children: [
                        for (var i = 3; i < _positions.length; i++)
                          _queueCard(i, colors),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (editable) _selectedActions(colors),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(
              _error!,
              style: TextStyle(fontSize: 13, color: colors.error),
            ),
          ],
        ],
      ),
    );
  }

  Widget _workGridTile(
    BuildContext context, {
    required GeneratedImage? image,
    required GalleryImageRecord? entry,
    required bool editable,
    required ColorScheme colors,
  }) {
    final l = context.l10n;
    final liveImage = image == null
        ? null
        : (ref.read(imageGenerationNotifierProvider).findImageById(image.id) ??
              image);
    final path = liveImage?.filePath ?? entry?.filePath;
    final workKey = image?.filePath ?? entry?.filePath ?? image!.id;
    final inQueueIdx = _findWorkIndex(workKey, imageId: image?.id);
    final isInQueue = inQueueIdx >= 0;
    final cover = widget.getPersonalCover?.call();
    final isPersonalCover =
        cover != null &&
        (cover == image?.id || (path != null && cover == path));
    final canReplaceScene =
        editable &&
        _selected != null &&
        _selected! < 3 &&
        inQueueIdx != _selected;

    Future<GeneratedImage?> load() async {
      if (image != null) return image;
      return widget.loadArchived?.call(context, entry!);
    }

    Future<void> onPrimaryTap() async {
      final loaded = await load();
      if (loaded == null || !mounted || !context.mounted) return;
      if (!_belongsToDisplay(_model, loaded)) {
        AppToast.warning(context, l.localImageUnsupportedOperation);
        return;
      }
      if (canReplaceScene) {
        _placeWork(loaded, workKey, targetSlot: _selected);
      } else if (isInQueue) {
        _removeSlot(inQueueIdx);
      } else {
        _placeWork(loaded, workKey);
      }
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        InkWell(
          key: ValueKey('display.work.${image?.id ?? entry!.id}'),
          borderRadius: BorderRadius.circular(14),
          onTap: () async {
            if (image != null && widget.onOpenInCanvas != null) {
              if (!await _confirmDiscardIfNeeded()) return;
              if (!mounted) return;
              widget.onOpenInCanvas!(image.id);
              return;
            }
            final loaded = await load();
            if (loaded == null || !context.mounted) return;
            await ImageDetailViewer.showSingle(
              context,
              image: FileImageDetailData(
                filePath: entry!.filePath,
                cachedBytes: loaded.bytes,
                initialMetadata: loaded.metadata,
              ),
              callbacks: ImageDetailCallbacks(
                onSaveScheme: (panel, _) => saveResultAsScheme(panel, loaded),
              ),
            );
          },
          child: ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: ImageViewportSurface(
              child: image != null
                  ? Image.memory(
                      image.bytes,
                      cacheWidth: 420,
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                    )
                  : Image.file(
                      File(path!),
                      cacheWidth: 420,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) =>
                          const Icon(Icons.broken_image_outlined),
                    ),
            ),
          ),
        ),
        if (isInQueue)
          PositionedDirectional(
            top: 6,
            start: 6,
            child: GestureDetector(
              onTap: () => setState(() => _selected = inQueueIdx),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: 0.94),
                  borderRadius: BorderRadius.circular(7),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2.5,
                  ),
                  child: Text(
                    inQueueIdx < 3
                        ? _positionName(l, inQueueIdx)
                        : l.showroom_displayNumber(inQueueIdx + 1),
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: colors.onPrimary,
                    ),
                  ),
                ),
              ),
            ),
          ),
        PositionedDirectional(
          top: 6,
          end: 6,
          child: PopupMenuButton<_WorkspaceWorkAction>(
            tooltip: l.common_moreActions,
            padding: EdgeInsets.zero,
            color: schemePanelColor(colors),
            surfaceTintColor: Colors.transparent,
            position: PopupMenuPosition.under,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
            onSelected: (action) async {
              switch (action) {
                case _WorkspaceWorkAction.album:
                  await widget.onAddToAlbum?.call(context, image, path);
                case _WorkspaceWorkAction.cover:
                  await widget.onSetPersonalCover?.call(
                    isPersonalCover ? null : path ?? image?.id,
                  );
                  if (mounted) setState(() {});
                case _WorkspaceWorkAction.scene0:
                case _WorkspaceWorkAction.scene1:
                case _WorkspaceWorkAction.scene2:
                  final loaded = await load();
                  if (loaded == null || !mounted || !context.mounted) return;
                  if (!_belongsToDisplay(_model, loaded)) {
                    AppToast.warning(context, l.localImageUnsupportedOperation);
                    return;
                  }
                  final slot = switch (action) {
                    _WorkspaceWorkAction.scene0 => 0,
                    _WorkspaceWorkAction.scene1 => 1,
                    _ => 2,
                  };
                  _placeWork(loaded, workKey, targetSlot: slot);
                case _WorkspaceWorkAction.delete:
                  await widget.onDeleteWork?.call(
                    context,
                    image: image,
                    entry: entry,
                    path: path,
                    onRemoved: () {
                      setState(() {
                        if (image != null) {
                          _visibleWorks.removeWhere((w) => w.id == image.id);
                        } else if (entry != null) {
                          _removedPaths.add(entry.filePath);
                        }
                        final removedQueue = _findWorkIndex(
                          workKey,
                          imageId: image?.id,
                        );
                        if (removedQueue >= 0) _removeSlot(removedQueue);
                      });
                    },
                  );
              }
            },
            itemBuilder: (_) => [
              if (widget.onAddToAlbum != null)
                PopupMenuItem(
                  value: _WorkspaceWorkAction.album,
                  child: Text(l.localGallery_addToAlbum),
                ),
              if (widget.onSetPersonalCover != null)
                PopupMenuItem(
                  value: _WorkspaceWorkAction.cover,
                  child: Text(
                    isPersonalCover ? l.showroom_restore : l.showroom_cover,
                  ),
                ),
              if (editable) ...[
                const PopupMenuDivider(),
                PopupMenuItem(
                  value: _WorkspaceWorkAction.scene0,
                  child: Text(_positionName(l, 0)),
                ),
                PopupMenuItem(
                  value: _WorkspaceWorkAction.scene1,
                  child: Text(_positionName(l, 1)),
                ),
                PopupMenuItem(
                  value: _WorkspaceWorkAction.scene2,
                  child: Text(_positionName(l, 2)),
                ),
              ],
              if (widget.onDeleteWork != null) ...[
                const PopupMenuDivider(),
                PopupMenuItem(
                  value: _WorkspaceWorkAction.delete,
                  child: Text(
                    l.common_delete,
                    style: TextStyle(color: colors.error),
                  ),
                ),
              ],
            ],
            child: Container(
              width: 30,
              height: 30,
              decoration: const BoxDecoration(
                color: Colors.black54,
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.more_vert_rounded,
                size: 18,
                color: ImageViewportSurface.foreground,
              ),
            ),
          ),
        ),
        if (editable)
          PositionedDirectional(
            bottom: 6,
            end: 6,
            child: Material(
              color: canReplaceScene
                  ? colors.primary
                  : isInQueue
                  ? Colors.black.withValues(alpha: 0.68)
                  : colors.primary,
              borderRadius: BorderRadius.circular(18),
              child: InkWell(
                borderRadius: BorderRadius.circular(18),
                onTap: _syncing ? null : onPrimaryTap,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 3,
                    children: [
                      Icon(
                        canReplaceScene
                            ? Icons.swap_horiz_rounded
                            : isInQueue
                            ? Icons.remove_rounded
                            : Icons.add_rounded,
                        size: 14,
                        color: canReplaceScene || !isInQueue
                            ? colors.onPrimary
                            : Colors.white,
                      ),
                      Text(
                        canReplaceScene
                            ? l.showroom_replaceSlot
                            : isInQueue
                            ? l.showroom_removeDisplay
                            : l.showroom_addDisplay,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: canReplaceScene || !isInQueue
                              ? colors.onPrimary
                              : Colors.white,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = CreationTheme.of(context);
    final colors = theme.colorScheme;
    final pc = ref.watch(localGenerationProvider);
    final editable = _model.editable && pc.connected;
    final showQueue = _model.editable || _positions.any((p) => p != null);
    final canSync = editable && _dirty && !_syncing;

    return PopScope(
      canPop: !_dirty && !_syncing,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || _syncing) return;
        if (await _confirmDiscardIfNeeded() && context.mounted) {
          Navigator.pop(context, _savedOnce);
        }
      },
      child: Theme(
        data: theme,
        child: Scaffold(
          appBar: AppBar(
            titleSpacing: 0,
            title: Text(l.showroom_displayAndWorks),
            actions: [
              if (editable)
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: FilledButton(
                    onPressed: canSync ? _sync : null,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 36),
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      backgroundColor: colors.primary,
                      foregroundColor: colors.onPrimary,
                      disabledBackgroundColor: colors.onSurface.withValues(
                        alpha: 0.08,
                      ),
                      disabledForegroundColor: colors.onSurfaceVariant
                          .withValues(alpha: 0.52),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      textStyle: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    child: _syncing
                        ? const SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Text(l.showroom_syncDisplay),
                  ),
                ),
            ],
          ),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: _contentWidth),
                child: FutureBuilder<List<GalleryImageRecord>>(
                  future:
                      widget.archivedFuture ??
                      Future.value(const <GalleryImageRecord>[]),
                  builder: (context, snapshot) {
                    final saved =
                        (snapshot.data ?? const <GalleryImageRecord>[])
                            .where((e) => !_removedPaths.contains(e.filePath))
                            .toList();
                    final loading =
                        widget.archivedFuture != null &&
                        snapshot.connectionState != ConnectionState.done;
                    final isEmpty =
                        !loading &&
                        !snapshot.hasError &&
                        _visibleWorks.isEmpty &&
                        saved.isEmpty;
                    return CustomScrollView(
                      slivers: [
                        if (showQueue)
                          SliverToBoxAdapter(
                            child: _queueSection(colors, editable),
                          ),
                        if (showQueue)
                          SliverToBoxAdapter(
                            child: Divider(
                              height: 1,
                              color: colors.onSurface.withValues(alpha: 0.08),
                            ),
                          ),
                        if (snapshot.hasError)
                          SliverToBoxAdapter(
                            child: ListTile(
                              title: Text(
                                l.localGallery_loadFailed('${snapshot.error}'),
                              ),
                            ),
                          )
                        else if (loading)
                          const SliverToBoxAdapter(
                            child: LinearProgressIndicator(),
                          )
                        else if (isEmpty)
                          SliverFillRemaining(
                            hasScrollBody: false,
                            child: Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  spacing: 10,
                                  children: [
                                    Icon(
                                      Icons.photo_library_outlined,
                                      size: 36,
                                      color: colors.onSurfaceVariant.withValues(
                                        alpha: 0.65,
                                      ),
                                    ),
                                    Text(
                                      l.localGallery_emptyScopeTitle,
                                      style: TextStyle(
                                        color: colors.onSurfaceVariant,
                                      ),
                                      textAlign: TextAlign.center,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        if (_visibleWorks.isNotEmpty || saved.isNotEmpty)
                          SliverPadding(
                            padding: const EdgeInsets.all(12),
                            sliver: SliverGrid.builder(
                              gridDelegate:
                                  const SliverGridDelegateWithMaxCrossAxisExtent(
                                    maxCrossAxisExtent: 210,
                                    crossAxisSpacing: 8,
                                    mainAxisSpacing: 8,
                                  ),
                              itemCount: _visibleWorks.length + saved.length,
                              itemBuilder: (_, index) {
                                final image = _visibleWorks.elementAtOrNull(
                                  index,
                                );
                                final entry = index < _visibleWorks.length
                                    ? null
                                    : saved[index - _visibleWorks.length];
                                return _workGridTile(
                                  context,
                                  image: image,
                                  entry: entry,
                                  editable: editable,
                                  colors: colors,
                                );
                              },
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 快捷「设为模型展图」弹层（用于历史图/画布单图直设）。
class _QuickDisplaySetter extends ConsumerStatefulWidget {
  const _QuickDisplaySetter({
    required this.model,
    required this.image,
    this.scroll,
    this.compactSheet = false,
  });
  final ShowroomModel model;
  final GeneratedImage image;
  final ScrollController? scroll;
  final bool compactSheet;

  @override
  ConsumerState<_QuickDisplaySetter> createState() =>
      _QuickDisplaySetterState();
}

class _QuickDisplaySetterState extends ConsumerState<_QuickDisplaySetter> {
  late final _original = <_Position?>[
    for (var i = 0; i < 3; i++)
      if ((widget.model.featured.elementAtOrNull(i) ??
              widget.model.defaultSampleFor(i))
          case final Map slot)
        _Position.existing(
          slot,
          originSlot: widget.model.featured.elementAtOrNull(i) != null
              ? i
              : null,
        )
      else
        null,
    for (var i = 3; i < widget.model.featured.length; i++)
      if (widget.model.featured[i] case final Map slot)
        _Position.existing(slot, originSlot: i),
  ];
  late List<_Position?> _positions = [..._original];
  int? _selected;
  bool _changed = false;
  bool _syncing = false;
  String? _error;

  bool _isDefault(int i) {
    if (i >= 3) return false;
    final position = _positions[i];
    if (position == null) return true;
    final fallback = widget.model.defaultSampleFor(i);
    return position.work == null &&
        position.alignment == Alignment.center &&
        fallback != null &&
        position.sample?['image'] == fallback['image'];
  }

  void _selectScene(int i) {
    setState(() {
      _positions = [..._original];
      _positions[i] = _Position.local(widget.image);
      _selected = i;
      _changed = true;
      _error = null;
    });
  }

  void _appendExtra() {
    setState(() {
      _positions = [..._original, _Position.local(widget.image)];
      _selected = _positions.length - 1;
      _changed = true;
      _error = null;
    });
  }

  Future<void> _sync() async {
    final l = context.l10n;
    final count = _positions.length;
    setState(() {
      _syncing = true;
      _error = null;
    });
    try {
      final pc = ref.read(localGenerationProvider);
      final slots = <Map<String, Object>?>[
        for (var i = 0; i < 3; i++)
          _isDefault(i)
              ? null
              : await _positions[i]!.encode(widget.model, pc.code),
        for (var i = 3; i < _positions.length; i++)
          if (_positions[i] case final pos?)
            await pos.encode(widget.model, pc.code),
      ];
      if (!mounted) return;
      final saved = await pc.syncDisplay(widget.model.snapshot!, slots);
      if (!mounted) return;
      if (saved) {
        Navigator.pop(context, true);
      } else {
        setState(() => _error = l.showroom_displayChanged);
      }
    } on DioException catch (e) {
      if (mounted) {
        setState(() => _error = _displaySyncError(context, e, count));
      }
    } on FormatException {
      if (mounted) setState(() => _error = l.showroom_syncFailed);
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Widget _slotCard(int i, ColorScheme colors) {
    final name = _positionName(context.l10n, i);
    final selectedHere = _selected == i;
    return Semantics(
      label: name,
      selected: selectedHere,
      button: true,
      child: InkWell(
        key: ValueKey('display.slot.$i'),
        borderRadius: BorderRadius.circular(12),
        onTap: _syncing ? null : () => _selectScene(i),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Stack(
            fit: StackFit.expand,
            children: [
              _positionPreviewImage(context, ref, _positions[i]),
              Positioned(
                left: 6,
                top: 6,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.60),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    child: Text(
                      name,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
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
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = CreationTheme.of(context);
    final colors = theme.colorScheme;
    final canSync = !_syncing && _changed;
    final appended = _selected != null && _selected! >= 3;
    return PopScope(
      canPop: !_syncing,
      child: Theme(
        data: theme,
        child: Material(
          color: schemePanelColor(colors),
          child: SafeArea(
            top: false,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.85,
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
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            l.showroom_displayTitle,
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
                          onPressed: _syncing
                              ? null
                              : () => Navigator.maybePop(context),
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
                          _DisplayLayout([
                            for (var i = 0; i < 3; i++) _slotCard(i, colors),
                          ]),
                          const SizedBox(height: 12),
                          OutlinedButton.icon(
                            key: const ValueKey('display.append'),
                            onPressed: _syncing ? null : _appendExtra,
                            icon: Icon(
                              appended
                                  ? Icons.check_rounded
                                  : Icons.add_photo_alternate_outlined,
                              size: 18,
                            ),
                            style: OutlinedButton.styleFrom(
                              side: BorderSide(
                                color: appended
                                    ? colors.primary
                                    : colors.onSurface.withValues(alpha: 0.16),
                              ),
                              foregroundColor: appended
                                  ? colors.primary
                                  : colors.onSurface,
                            ),
                            label: Text(
                              '+ ${l.showroom_displayNumber(_original.length + 1)}',
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            l.showroom_pickPosition,
                            style: TextStyle(
                              fontSize: 13,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                          if (_error != null) ...[
                            const SizedBox(height: 8),
                            Text(
                              _error!,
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
                          OutlinedButton(
                            onPressed: _syncing
                                ? null
                                : () => Navigator.maybePop(context),
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(0, 45),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 18,
                              ),
                              backgroundColor: colors.surfaceContainer,
                              foregroundColor: colors.onSurface,
                              side: BorderSide(
                                color: colors.onSurface.withValues(alpha: 0.14),
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            child: Text(l.common_cancel),
                          ),
                          Expanded(
                            child: FilledButton(
                              onPressed: canSync ? _sync : null,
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
                              child: _syncing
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
