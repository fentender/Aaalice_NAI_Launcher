import 'dart:async';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/platform/platform_capabilities.dart';
import '../../../../core/utils/decoded_image_size.dart';
import '../../../../shared/adaptive/adaptive_layout.dart';
import '../../../../shared/adaptive/adaptive_presenter.dart';
import '../../../../shared/router/app_routes.dart';
import '../../../../shared/themes/core/layered_surface_style.dart';
import '../../../../shared/themes/creation_theme.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../shared/widgets/common/app_toast.dart';
import '../../../../shared/widgets/common/image_picker_card/_internal/picker_handler.dart';
import '../../../agent/agent_chat/widgets/workspace_assistant.dart';
import '../../../generation/providers/generation/local_generation_controller.dart';
import '../../../generation/providers/generation/preview_selection_provider.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../artwork_repository.dart';
import '../../creation_material.dart';
import '../../creation_store.dart';
import 'creation_actions.dart';
import 'creation_card.dart';
import 'material_picker.dart';
import 'studio_editor.dart';

Future<GeneratedImage?> importedArtwork(
  WidgetRef ref,
  Uint8List bytes,
  String? path,
) async {
  final context = ref.context;
  final known = ref.read(imageGenerationNotifierProvider).mergedPanelImages;
  final size = await DecodedImageSize.tryRead(bytes);
  if (!context.mounted) return null;
  if (size == null) {
    AppToast.error(context, context.l10n.imagePicker_fileDataUnavailable);
    return null;
  }
  final existing = known
      .where(
        (item) =>
            path != null &&
            item.filePath == path &&
            listEquals(item.bytes, bytes),
      )
      .firstOrNull;
  if (existing != null) return existing;
  return GeneratedImage(
    id: 'import-${sha256.convert(bytes)}',
    bytes: bytes,
    width: size.$1,
    height: size.$2,
    filePath: path,
  );
}

Future<void> openCreation(
  BuildContext context,
  WidgetRef ref,
  GeneratedImage image, {
  bool checking = false,
}) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  final repo = ref.read(artworkRepositoryProvider);
  final work = await repo.load(image);
  if (!context.mounted) return;
  final project = repo.store.find(image.id);
  if (project != null && project.current != image.id) {
    if (!await saveCreation(context, () => repo.store.select(image.id)) ||
        !context.mounted) {
      return;
    }
  }
  await navigator.push(
    MaterialPageRoute<void>(
      builder: (ctx) => StudioEditor(
        work: work,
        checking: checking,
        openChat: () => openCanvasChat(ctx),
      ),
    ),
  );
}

void openCreationHome(BuildContext context) => Navigator.of(
  context,
  rootNavigator: true,
).push(MaterialPageRoute<void>(builder: (_) => const CreationHome()));

class CreationLauncher extends ConsumerWidget {
  const CreationLauncher({super.key, this.imageActions = false});
  final bool imageActions;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    void open() => openCreationHome(context);
    const icon = Icon(Icons.collections_bookmark_outlined);
    if (imageActions) {
      final images = ref.watch(
        imageGenerationNotifierProvider.select((s) => s.panelImages),
      );
      final selected =
          images.findImageById(ref.watch(generationPreviewSelectionProvider)) ??
          images.displayImages.singleOrNull;
      if (selected != null) {
        return PopupMenuButton<bool>(
          tooltip: l.creation_home,
          icon: icon,
          onSelected: (edit) {
            if (edit) {
              openCreation(context, ref, selected);
            } else {
              open();
            }
          },
          itemBuilder: (_) => [
            PopupMenuItem(value: false, child: Text(l.creation_home)),
            PopupMenuItem(value: true, child: Text(l.common_edit)),
          ],
        );
      }
    }
    return IconButton(
      key: const ValueKey('creation-home'),
      tooltip: l.creation_home,
      icon: icon,
      onPressed: open,
    );
  }
}

enum _Source { library, photos, recent, blank }

class CreationHome extends StatelessWidget {
  const CreationHome({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = CreationTheme.of(context);
    return Theme(
      data: theme,
      child: ColoredBox(
        color: theme.scaffoldBackgroundColor,
        child: const AdaptiveContentBounds(
          maxWidth: 1040,
          child: _CreationPage(),
        ),
      ),
    );
  }
}

class _CreationPage extends ConsumerStatefulWidget {
  const _CreationPage();

  @override
  ConsumerState<_CreationPage> createState() => _CreationHomeState();
}

class _CreationHomeState extends ConsumerState<_CreationPage> {
  late final store = ref.read(artworkRepositoryProvider).store;
  late Future<void> ready = store.initialize();
  Timer? _minuteTimer;
  bool get desktop => PlatformCapabilities.current.isDesktop;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 分支保持挂载，重新可见时重算相对时间，隐藏时暂停刷新。
    if (TickerMode.valuesOf(context).enabled) {
      _minuteTimer ??= Timer.periodic(const Duration(minutes: 1), (_) {
        setState(() {});
      });
    } else {
      _minuteTimer?.cancel();
      _minuteTimer = null;
    }
  }

  @override
  void dispose() {
    _minuteTimer?.cancel();
    super.dispose();
  }

  Future<void> create() async {
    final l = context.l10n;
    final source = await AdaptivePresenter.showForm<_Source>(
      context: context,
      title: l.creation_newProject,
      builder: (ctx, scroll) => ListView(
        shrinkWrap: true,
        controller: scroll,
        children: [
          for (final (id, icon, label) in [
            (_Source.library, Icons.dashboard_outlined, l.creation_library),
            (
              _Source.photos,
              desktop ? Icons.folder_open : Icons.photo_camera_back_outlined,
              desktop ? l.creation_file : l.creation_device,
            ),
            (_Source.recent, Icons.history, l.creation_recent),
            (_Source.blank, Icons.auto_awesome_outlined, l.creation_blank),
          ])
            ListTile(
              leading: Icon(icon),
              title: Text(label),
              onTap: () => Navigator.pop(ctx, id),
            ),
        ],
      ),
    );
    if (!mounted || source == null) return;
    if (source == _Source.blank) {
      // 生成页弹出的独立首页可以直接返回，创作分支首屏则切回生成。
      if (Navigator.canPop(context)) {
        Navigator.pop(context);
      } else {
        context.go(AppRoutes.home);
      }
      return;
    }
    final CreationMaterial item;
    if (source == _Source.photos) {
      final result = await PickerHandler.pickImage(
        l10n: l,
        onError: (error) {
          if (mounted) AppToast.error(context, error);
        },
      );
      if (!mounted || result == null) return;
      item = CreationMaterial(result.bytes, path: result.path, device: true);
    } else {
      final result = await pickCreationMaterials(
        context,
        source: source == _Source.library
            ? MaterialSource.library
            : MaterialSource.recent,
      );
      if (!mounted || result == null) return;
      item = result.single;
    }
    final chosen =
        item.generated ??
        await importedArtwork(ref, item.bytes, item.device ? null : item.path);
    if (!mounted || chosen == null || !await rememberSelection(ref, [item])) {
      return;
    }
    if (mounted) await openCreation(context, ref, chosen);
  }

  Widget newCreation(BuildContext context, BoxConstraints bounds) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final wide = bounds.maxWidth >= 600;
    final label = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.add_rounded, color: colors.primary, size: 28),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            context.l10n.creation_newProject,
            style: theme.textTheme.titleMedium?.copyWith(
              color: colors.onSurface,
              fontSize: 18,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );

    return Semantics(
      button: true,
      child: Material(
        color: sectionSurfaceColor(colors),
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: create,
          child: Row(
            children: [
              // 先让标题按实际语言和字号排版，画幅只使用剩余空间。
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: bounds.maxWidth),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(wide ? 32 : 16, 16, 12, 16),
                  child: label,
                ),
              ),
              Expanded(
                child: CustomPaint(
                  size: Size.fromHeight(wide ? 116 : 96),
                  painter: _CreationIllustration(colors),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> section(
    String title,
    List<Creation> items,
    Map<String, String> tasks,
  ) {
    if (items.isEmpty) return [];
    final pending = items.first.pending;
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.only(top: 24, bottom: 12),
          child: Text(
            title,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              fontSize: 19,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
      SliverLayoutBuilder(
        builder: (ctx, box) {
          // 待编辑只展示缩略图。项目卡需要为名称、时间和任务留出可读宽度。
          const gap = 10.0;
          final minWidth = pending
              ? 80.0
              : MediaQuery.textScalerOf(ctx).scale(128);
          final columns = ((box.crossAxisExtent + gap) / (minWidth + gap))
              .floor()
              .clamp(1, pending ? 3 : 2);
          return SliverList.builder(
            itemCount: (items.length / columns).ceil(),
            itemBuilder: (ctx, row) {
              final start = row * columns;
              final cards = Row(
                spacing: gap,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final item in items.skip(start).take(columns))
                    Expanded(
                      child: CreationCard(
                        key: ValueKey(item.current),
                        item: item,
                        status: tasks[item.token],
                        onOpen: (image) => openCreation(context, ref, image),
                      ),
                    ),
                  for (int i = items.length - start; i < columns; i++)
                    const Spacer(),
                ],
              );
              return Padding(
                padding: EdgeInsets.only(top: row == 0 ? 0 : gap),
                child: cards,
              );
            },
          );
        },
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final pc = ref.watch(localGenerationProvider);
    final generating = ref.watch(
      imageGenerationNotifierProvider.select((state) => state.isBusy),
    );
    final cloud = ref
        .read(imageGenerationNotifierProvider.notifier)
        .creationTask;
    final local = pc.creationTask;
    final tasks = <String, String>{
      if (generating && cloud != null) cloud: l.generation_generating,
      if (pc.hasJob && local != null)
        local: switch (pc.phase) {
          LocalPhase.pending => l.comfyWorkflow_queued,
          LocalPhase.running => l.generation_generating,
          LocalPhase.saving => l.common_saving,
          LocalPhase.failed => l.localImage_failed,
          LocalPhase.offline => l.studio_offline,
          _ => l.queue_pending,
        },
    };
    return Scaffold(
      appBar: AppBar(
        centerTitle: false,
        title: Text(l.creation_home),
        actions: const [GeneralAssistant()],
      ),
      body: SafeArea(
        top: false,
        child: FutureBuilder(
          future: ready,
          builder: (ctx, snapshot) {
            if (snapshot.hasError) {
              return Center(
                child: TextButton(
                  onPressed: () => setState(() => ready = store.initialize()),
                  child: Text('${snapshot.error} · ${l.common_retry}'),
                ),
              );
            }
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            return ListenableBuilder(
              listenable: store,
              builder: (ctx, _) {
                final items = store.entries;
                return CustomScrollView(
                  slivers: [
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 32),
                      sliver: SliverMainAxisGroup(
                        slivers: [
                          if (store.hasUnsavedResults)
                            SliverToBoxAdapter(
                              child: TextButton.icon(
                                onPressed: () =>
                                    saveCreation(context, store.retryResults),
                                icon: const Icon(Icons.refresh),
                                label: Text(l.creation_failed),
                              ),
                            ),
                          SliverToBoxAdapter(
                            child: LayoutBuilder(builder: newCreation),
                          ),
                          ...section(
                            l.creation_resume,
                            items.where((e) => !e.pending).toList(),
                            tasks,
                          ),
                          ...section(
                            l.creation_pending,
                            items.where((e) => e.pending).toList(),
                            tasks,
                          ),
                        ],
                      ),
                    ),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }
}

/// 右侧的画幅和笔刷只作装饰，缩放时保留相纸与细线的比例。
class _CreationIllustration extends CustomPainter {
  const _CreationIllustration(this.colors);
  final ColorScheme colors;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 90) return;
    final scale = (size.width / 166).clamp(0.0, size.height / 96);
    final accent = colors.primary;
    final paper = colors.onSurface;
    final fill = Paint();
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1
      ..strokeCap = StrokeCap.round;

    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.translate(size.width - 83 * scale, size.height / 2);
    canvas.scale(scale);
    final halo = Paint()
      ..shader = RadialGradient(
        colors: [accent.withValues(alpha: .14), accent.withValues(alpha: 0)],
      ).createShader(const Rect.fromLTWH(-78, -78, 156, 156));
    canvas.drawCircle(Offset.zero, 78, halo);
    canvas.save();
    canvas.rotate(-.35);
    for (final radius in [72.0, 86.0]) {
      canvas.drawOval(
        Rect.fromCenter(center: Offset.zero, width: radius * 2, height: 50),
        line..color = accent.withValues(alpha: .28),
      );
    }
    canvas.restore();

    final sheet = RRect.fromRectAndRadius(
      const Rect.fromLTWH(-25, -30, 50, 60),
      const Radius.circular(4),
    );
    canvas.save();
    canvas.translate(-18, 1);
    canvas.rotate(-.23);
    canvas.drawRRect(sheet, fill..color = controlSurfaceColor(colors));
    canvas.drawRRect(sheet, line..color = paper.withValues(alpha: .42));
    canvas.restore();

    canvas.save();
    canvas.rotate(.12);
    canvas.drawRRect(sheet, fill..color = sectionSurfaceColor(colors));
    canvas.drawRRect(sheet, line..color = accent.withValues(alpha: .86));
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(-20, -25, 40, 42),
        const Radius.circular(2),
      ),
      fill..color = overlaySurfaceColor(colors),
    );
    canvas.drawCircle(const Offset(7, -14), 4, fill..color = accent);
    canvas.drawPath(
      Path()
        ..moveTo(-20, 9)
        ..lineTo(-7, -6)
        ..lineTo(6, 7)
        ..lineTo(13, 0)
        ..lineTo(20, 7)
        ..lineTo(20, 17)
        ..lineTo(-20, 17)
        ..close(),
      fill..color = paper.withValues(alpha: .36),
    );
    canvas.restore();

    canvas.translate(34, 2);
    canvas.rotate(.54);
    final brush = Path()
      ..moveTo(-4, 13)
      ..quadraticBezierTo(-3, -38, 0, -38)
      ..quadraticBezierTo(3, -38, 4, 13)
      ..close();
    canvas.drawPath(
      brush,
      line
        ..color = colors.surface
        ..strokeWidth = 3,
    );
    canvas.drawPath(brush, fill..color = accent);
    canvas.drawLine(
      const Offset(-4, 5),
      const Offset(4, 5),
      line..strokeWidth = 1.2,
    );
    canvas.drawPath(
      Path()
        ..moveTo(0, 15)
        ..cubicTo(11, 17, 6, 32, -6, 34)
        ..cubicTo(-2, 28, -10, 22, 0, 15),
      fill..color = paper,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CreationIllustration oldDelegate) =>
      oldDelegate.colors != colors;
}
