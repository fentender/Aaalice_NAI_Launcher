import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import '../../gallery/providers/gallery_album_provider.dart';
import '../../gallery/widgets/gallery/album_select_dialog.dart';
import 'package:dio/dio.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior, PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/utils/decoded_image_size.dart';
import '../../../l10n/app_localizations.dart';
import '../../../shared/adaptive/adaptive_form_footer.dart';
import '../../../shared/adaptive/adaptive_presenter.dart';
import '../../../shared/adaptive/content_sized_adaptive_form.dart';
import '../../../shared/adaptive/window_size_class.dart';
import '../../../shared/themes/core/layered_surface_style.dart';
import '../../../shared/database/database_providers.dart';
import '../../../shared/widgets/common/app_toast.dart';
import '../../../shared/widgets/common/themed_confirm_dialog.dart';
import '../../../shared/widgets/common/image_detail/file_image_detail_data.dart';
import '../../../shared/widgets/common/image_detail/image_detail_viewer.dart';
import '../../gallery/data/services/gallery/gallery_path_utils.dart';
import '../../gallery/data/services/image_metadata_service.dart';
import '../../gallery/data/services/metadata/local_generation_metadata.dart';
import '../../gallery/database/datasources/gallery_records.dart';
import '../../gallery/services/local_gallery_deletion.dart';
import '../../generation/screens/generation/services/generated_image_file_link.dart';
import '../../generation/screens/generation/services/generation_image_deletion.dart';
import '../../generation/utils/asset_protection_guard.dart';
import '../../prompt/schemes/prompt_scheme_sheet.dart';
import '../../../shared/themes/creation_theme.dart';
import '../../../shared/utils/localization_extension.dart';
import '../../../shared/widgets/common/image_viewport_surface.dart';
import '../../generation/data/datasources/remote/local_image_api.dart';
import '../../generation/providers/generation/local_generation_controller.dart';
import '../../generation/providers/generation/local_workflow_draft.dart';
import '../../generation/providers/image_generation_provider.dart';
import '../../generation/providers/generation/preview_selection_provider.dart';
import '../model_catalog.dart';
import '../model_selection.dart';
import 'showroom_sample.dart';
import 'model_registry.dart';

part 'showroom_detail.dart';
part 'showroom_display.dart';

class ModelThumbnail extends ConsumerWidget {
  const ModelThumbnail({super.key, required this.id, this.size = 38});
  final String id;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pc = ref.watch(localGenerationProvider);
    final card = pc.showcase(id);
    final sample =
        (card?['featured'] as List?)?.firstOrNull ??
        (card?['samples'] as List?)?.firstOrNull;
    if (sample == null) {
      return Icon(
        Icons.layers_outlined,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      );
    }
    return SizedBox.square(
      dimension: size,
      child: ShowroomSample.thumbnail(sample as Map),
    );
  }
}

class ModelSwitcher extends ConsumerWidget {
  const ModelSwitcher({
    super.key,
    required this.openChat,
    this.compact = false,
  });
  final bool compact;
  final VoidCallback openChat;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pc = ref.watch(localGenerationProvider);
    final locked = pc.canvasLocks.contains('model');
    final selected = pc.selection ?? '';
    final name = pc.showcase(selected)?['profile']?['name'] as String? ??
        pc.canvasChoices[selected] ??
        selected;
    return InkWell(
      onLongPress: pc.toggleModelLock,
      onTap: () => openModelShowroom(
        context,
        current: selected,
        openChat: openChat,
        apply: (page, id, {recipe}) => selectCanvasModel(
          ref,
          id,
          recipe: recipe,
          context: page,
          current: () =>
              context.mounted &&
              page.mounted &&
              (pc.selection ?? '') == selected,
        ),
      ),
      borderRadius: BorderRadius.circular(18),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ModelThumbnail(id: selected),
          const SizedBox(width: 7),
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                if (!compact || !pc.connected)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.circle,
                        size: 8,
                        color: pc.connected ? Colors.greenAccent : Colors.grey,
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          pc.connected
                              ? context.l10n.studio_connected
                              : context.l10n.studio_offline,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
          if (compact && pc.connected)
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: Icon(
                Icons.circle,
                size: 8,
                color: Colors.greenAccent,
                semanticLabel: context.l10n.studio_connected,
              ),
            ),
          if (locked)
            Icon(
              Icons.lock_outline_rounded,
              size: 16,
              color: CreationTheme.of(context).colorScheme.primary,
              semanticLabel: context.l10n.studio_locked,
            ),
          const Icon(Icons.chevron_right, size: 18),
        ],
      ),
    );
  }
}

const _contentWidth = 620.0;

/// 根据电脑回执中的画布模型或独立工作流归档作品。
bool showroomMatches(GeneratedImage image, String id) {
  if (image.kind != GeneratedImageKind.completed) return false;
  final receipt = image.computerReceipt;
  return receipt != null && _receiptModelId(receipt) == id;
}

String _receiptModelId(LocalGenerationReceipt receipt) =>
    receipt.canvas?.model ?? '#${receipt.workflow}';

typedef ApplyModel =
    Future<bool> Function(
      BuildContext context,
      String id, {
      DisplayRecipe? recipe,
    });

MaterialPageRoute<T> _showroomRoute<T>({required WidgetBuilder builder}) =>
    MaterialPageRoute<T>(
      builder: (context) => Theme(
        data: CreationTheme.of(context),
        child: Builder(builder: builder),
      ),
    );

Future<void> openModelShowroom(
  BuildContext context, {
  required String? current,
  required ApplyModel apply,
  VoidCallback? openChat,
}) async {
  final chat = await Navigator.push<bool>(
    context,
    _showroomRoute(
      builder: (_) => _Showroom(current, apply, openChat != null),
    ),
  );
  if (chat == true && context.mounted) openChat!();
}

class _Showroom extends ConsumerStatefulWidget {
  const _Showroom(this.current, this.apply, this.canChat);
  final String? current;
  final ApplyModel apply;
  final bool canChat;
  @override
  ConsumerState<_Showroom> createState() => _ShowroomState();
}

enum _Order { original, recent, speed }

enum _Group { all, recent, favorites }

extension ShowroomLabels on AppLocalizations {
  String showroomLabel(String id) {
    if (id == '3d') return '3D';
    if (id == 'img2video') return registry_imageToVideo;
    const keys = [
      'txt2img',
      'img2img',
      'inpaint',
      'upscale',
      'portrait',
      'landscape',
      'city',
      'anime',
      'photo',
      'art',
      'seconds',
    ];
    final i = keys.indexOf(id);
    return i < 0 ? id : studio_labels.split(',')[i];
  }
}

class _ShowroomState extends ConsumerState<_Showroom> {
  final search = TextEditingController();
  bool searching = false, compact = false, other = false, choosing = false;
  _Group group = _Group.all;
  _Order order = _Order.original;
  String base = '', usage = '', style = '', operation = '', theme = '';
  SharedPreferences? prefs;
  List<String> favorites = [], recent = [];
  ColorScheme get colors => Theme.of(context).colorScheme;
  bool get filtered =>
      other ||
      [base, usage, style, operation, theme].any((s) => s.isNotEmpty) ||
      order != _Order.original;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((value) {
      if (!mounted) return;
      setState(() {
        prefs = value;
        favorites = value.getStringList('studio.favorites') ?? [];
        recent = value.getStringList('studio.recent') ?? [];
      });
    });
  }

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  Future<void> choose(
    ShowroomModel model, {
    DisplayRecipe? recipe,
  }) async {
    final pc = ref.read(localGenerationProvider);
    if (choosing || pc.busy || pc.hasJob) return;
    setState(() => choosing = true);
    try {
      final id = model.id;
      final room = ModalRoute.of(context)!;
      final ok = await widget.apply(
        context,
        id,
        recipe: recipe,
      );
      if (!ok) return;
      await recordModelUse(id);
      if (!mounted || !room.isActive) return;
      final navigator = Navigator.of(context);
      if (recipe != null) navigator.popUntil((route) => route == room);
      if (room.isCurrent) navigator.pop();
    } finally {
      if (mounted) setState(() => choosing = false);
    }
  }

  Future<void> changeCover(String key, String? id) async {
    if (id == null) {
      await prefs!.remove(key);
    } else {
      await prefs!.setString(key, id);
    }
    if (mounted) setState(() {});
  }

  void favorite(String id) {
    setState(() {
      if (!favorites.remove(id)) favorites.insert(0, id);
    });
    prefs!.setStringList('studio.favorites', favorites);
  }

  List<ShowroomModel> results(List<ShowroomModel> all) {
    final models = all.where((m) {
      if (group == _Group.recent && !recent.contains(m.id)) return false;
      if (group == _Group.favorites && !favorites.contains(m.id)) return false;
      if (group == _Group.all &&
          search.text.isEmpty &&
          m.id.startsWith('#') != other) {
        return false;
      }
      return (base.isEmpty || base == m.architecture) &&
          (style.isEmpty || m.styles.contains(style)) &&
          (usage.isEmpty || usage == m.profile['usage']) &&
          (operation.isEmpty || m.operations.contains(operation)) &&
          m.matches(search.text);
    }).toList();
    int rank(String id) =>
        recent.contains(id) ? recent.indexOf(id) : recent.length;
    if (order != _Order.original || group == _Group.recent) {
      models.sort((a, b) {
        final diff = order == _Order.speed
            ? (a.averageMs ?? double.infinity).compareTo(
                b.averageMs ?? double.infinity,
              )
            : rank(a.id).compareTo(rank(b.id));
        return diff == 0 ? all.indexOf(a).compareTo(all.indexOf(b)) : diff;
      });
    }
    return models;
  }

  @override
  Widget build(BuildContext context) {
    final pc = ref.watch(localGenerationProvider);
    final all = [
      for (final entry in pc.canvasChoices.entries)
        ShowroomModel(
          entry.key,
          entry.value,
          pc.showcase(entry.key),
          pc.models,
        ),
    ];
    final models = results(all);
    final history = ref.watch(
      imageGenerationNotifierProvider.select((s) => s.mergedPanelImages),
    );
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _contentWidth),
            child: CustomScrollView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              slivers: [
                header(pc, all),
                if (!searching && pc.registry.isNotEmpty)
                  SliverToBoxAdapter(
                    child: ListTile(
                      leading: const Icon(Icons.storage_outlined),
                      title: Text(context.l10n.registry_title),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: openRegistry,
                    ),
                  ),
                if (!pc.connected && all.isNotEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                      child: Row(
                        spacing: 6,
                        children: [
                          Icon(
                            Icons.offline_bolt_outlined,
                            size: 15,
                            color: colors.onSurfaceVariant,
                          ),
                          Text(
                            context.l10n.showroom_cachedOffline,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (models.isEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Center(child: Text(context.l10n.showroom_empty)),
                    ),
                  ),
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
                  sliver: SliverList.builder(
                    itemCount: models.length,
                    itemBuilder: (context, i) {
                      final m = models[i];
                      final works = history
                          .where(
                            (item) =>
                                showroomMatches(item, m.id),
                          )
                          .toList();
                      return card(
                        m,
                        works,
                        enabled:
                            prefs != null &&
                            pc.connected &&
                            !choosing &&
                            !pc.busy &&
                            !pc.hasJob,
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget header(LocalGenerationController pc, List<ShowroomModel> all) {
    final l = context.l10n;
    final names = [l.showroom_all, l.studioPicker_recent, l.showroom_favorites];
    final rowHeight = (MediaQuery.textScalerOf(context).scale(14) * 1.6).clamp(
      48.0,
      double.infinity,
    );
    return SliverAppBar(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      surfaceTintColor: Colors.transparent,
      titleSpacing: 0,
      floating: true,
      pinned: true,
      title: searching
          ? TextField(
              controller: search,
              autofocus: true,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                isDense: true,
                hintText: l.showroom_search,
              ),
            )
          : FittedBox(fit: BoxFit.scaleDown, child: Text(l.studio_models)),
      actions: [
        IconButton(
          tooltip: searching
              ? MaterialLocalizations.of(context).closeButtonTooltip
              : l.common_search,
          icon: Icon(searching ? Icons.close_rounded : Icons.search_rounded),
          onPressed: () => setState(() {
            searching = !searching;
            if (!searching) search.clear();
          }),
        ),
        if (!searching) ...[
          IconButton(
            tooltip: l.common_refresh,
            onPressed: pc.connected && !pc.busy && !pc.hasJob
                ? pc.refresh
                : null,
            icon: const Icon(Icons.refresh_rounded),
          ),
          IconButton(
            tooltip: l.showroom_compact,
            onPressed: () => setState(() => compact = !compact),
            icon: Icon(
              compact ? Icons.view_agenda_outlined : Icons.view_list_outlined,
              color: compact ? colors.primary : null,
            ),
          ),
          IconButton(
            tooltip: l.common_filter,
            onPressed: () => refine(all),
            icon: Icon(
              Icons.tune_rounded,
              color: filtered ? colors.primary : null,
            ),
          ),
        ],
      ],
      bottom: PreferredSize(
        preferredSize: Size.fromHeight(rowHeight),
        child: LayoutBuilder(
          builder: (context, box) {
            final itemWidth = box.maxWidth / 4;
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final g in _Group.values)
                    TextButton(
                      style: TextButton.styleFrom(
                        minimumSize: Size(itemWidth, 48),
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        foregroundColor: group == g
                            ? colors.primary
                            : colors.onSurfaceVariant,
                      ),
                      onPressed: () => setState(() => group = g),
                      child: Semantics(
                        selected: g == group,
                        child: Text(
                          names[g.index],
                          style: TextStyle(
                            fontWeight: g == group
                                ? FontWeight.bold
                                : FontWeight.normal,
                          ),
                        ),
                      ),
                    ),
                  TextButton(
                    onPressed: () => refine(all),
                    style: TextButton.styleFrom(
                      minimumSize: Size(itemWidth, 48),
                      foregroundColor: filtered
                          ? colors.primary
                          : colors.onSurfaceVariant,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                    ),
                    child: Row(
                      children: [
                        Text(l.common_category),
                        const Icon(Icons.expand_more_rounded, size: 18),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> openRegistry() async {
    final id = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const ModelRegistryPage()),
    );
    if (!mounted || id == null) return;
    final pc = ref.read(localGenerationProvider);
    final title = pc.canvasChoices[id];
    if (title != null && pc.connected) {
      await choose(ShowroomModel(id, title, pc.showcase(id), pc.models));
    }
  }

  Future<void> refine(List<ShowroomModel> models) async {
    final l = context.l10n;
    final orders = [l.common_default, l.studioPicker_recent, l.showroom_speed];
    await showSchemeSheet<void>(
      context,
      (sheet) => StatefulBuilder(
        builder: (sheet, redraw) {
          final sheetColors = Theme.of(sheet).colorScheme;
          void update(VoidCallback fn) {
            setState(fn);
            redraw(() {});
          }

          Widget pillChip(
            String text,
            bool isSelected,
            ValueChanged<bool> onSelected,
          ) => ChoiceChip(
            showCheckmark: false,
            label: Text(text),
            selected: isSelected,
            shape: const StadiumBorder(),
            side: isSelected
                ? BorderSide(color: sheetColors.primary.withValues(alpha: 0.50))
                : BorderSide.none,
            backgroundColor: sheetColors.surfaceContainer,
            selectedColor: sheetColors.primary.withValues(alpha: 0.14),
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            labelStyle: TextStyle(
              color: isSelected
                  ? sheetColors.primary
                  : sheetColors.onSurfaceVariant,
              fontWeight: isSelected ? FontWeight.w700 : FontWeight.normal,
            ),
            onSelected: onSelected,
          );

          Widget options(
            String title,
            Set<String> values,
            String selected,
            ValueChanged<String> change,
          ) {
            if (values.isEmpty) return const SizedBox.shrink();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                section(title),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final v in values)
                      pillChip(
                        context.l10n.showroomLabel(v),
                        v == selected,
                        (yes) => update(() => change(yes ? v : '')),
                      ),
                  ],
                ),
              ],
            );
          }

          Set<String> values(String key) =>
              models.map((m) => m.profile[key]).whereType<String>().toSet();
          final hasOther = models.any((m) => m.id.startsWith('#'));
          final hitCount = results(models).length;
          return SafeArea(
            top: false,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(sheet).height * 0.86,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 9, 10, 4),
                    child: Column(
                      children: [
                        Container(
                          width: 35,
                          height: 4,
                          decoration: BoxDecoration(
                            color: sheetColors.onSurfaceVariant.withValues(
                              alpha: 0.50,
                            ),
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                l.common_filter,
                                style: Theme.of(sheet).textTheme.titleLarge
                                    ?.copyWith(fontWeight: FontWeight.w700),
                              ),
                            ),
                            IconButton(
                              tooltip: l.common_close,
                              onPressed: () => Navigator.pop(sheet),
                              icon: const Icon(Icons.close),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          options(
                            l.sidebarSort_title,
                            orders.toSet(),
                            orders[order.index],
                            (v) => order = v.isEmpty
                                ? _Order.original
                                : _Order.values[orders.indexOf(v)],
                          ),
                          options(
                            l.showroom_style,
                            {for (final m in models) ...m.styles},
                            style,
                            (v) => style = v,
                          ),
                          options(
                            l.showroom_use,
                            values('usage'),
                            usage,
                            (v) => usage = v,
                          ),
                          options(
                            l.showroom_family,
                            models
                                .map((model) => model.architecture)
                                .whereType<String>()
                                .toSet(),
                            base,
                            (v) => base = v,
                          ),
                          options(
                            l.showroom_operations,
                            {for (final m in models) ...m.operations},
                            operation,
                            (v) => operation = v,
                          ),
                          options(
                            l.showroom_theme,
                            {
                              for (final m in models)
                                for (final s in m.samples) s['theme'] as String,
                            },
                            theme,
                            (v) => theme = v,
                          ),
                          if (hasOther) ...[
                            section(l.showroom_scope),
                            Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: Text(
                                l.showroom_scopeOtherHint,
                                style: TextStyle(
                                  fontSize: 12,
                                  height: 1.4,
                                  color: sheetColors.onSurfaceVariant,
                                ),
                              ),
                            ),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                pillChip(
                                  l.showroom_scopeCommon,
                                  !other,
                                  (_) => update(() => other = false),
                                ),
                                pillChip(
                                  l.showroom_other,
                                  other,
                                  (_) => update(() => other = true),
                                ),
                              ],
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
                          color: sheetColors.onSurface.withValues(alpha: 0.08),
                        ),
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(18, 12, 18, 14),
                      child: Row(
                        spacing: 12,
                        children: [
                          OutlinedButton(
                            onPressed: filtered
                                ? () => update(() {
                                    base =
                                        usage = style = operation = theme = '';
                                    other = false;
                                    order = _Order.original;
                                  })
                                : null,
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(88, 45),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 18,
                              ),
                              backgroundColor: filtered
                                  ? sheetColors.surfaceContainer
                                  : sheetColors.surfaceContainer.withValues(
                                      alpha: 0.45,
                                    ),
                              foregroundColor: sheetColors.onSurface,
                              disabledForegroundColor: sheetColors
                                  .onSurfaceVariant
                                  .withValues(alpha: 0.45),
                              side: BorderSide(
                                color: filtered
                                    ? sheetColors.onSurface.withValues(
                                        alpha: 0.14,
                                      )
                                    : sheetColors.onSurface.withValues(
                                        alpha: 0.06,
                                      ),
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                              textStyle: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            child: Text(l.common_reset),
                          ),
                          Expanded(
                            child: schemePrimaryButton(
                              sheet,
                              l.showroom_viewResults(hitCount),
                              () => Navigator.pop(sheet),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget card(
    ShowroomModel m,
    List<GeneratedImage> works, {
    required bool enabled,
  }) {
    final current = widget.current == m.id;
    final l = context.l10n;
    final liked = favorites.contains(m.id);
    final timed = !m.id.startsWith('#');
    final largeText = MediaQuery.textScalerOf(context).scale(13) > 18;
    final inline =
        !timed && MediaQuery.sizeOf(context).width >= 390 && !largeText;
    final shortcuts = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: l.showroom_mine,
          iconSize: 22,
          icon: Icon(
            Icons.photo_library_outlined,
            color: colors.onSurfaceVariant,
          ),
          onPressed: () => openWorks(m, works),
        ),
        IconButton(
          isSelected: liked,
          tooltip: l.studio_favorite,
          iconSize: 22,
          icon: Icon(
            liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
            color: liked ? colors.primary : colors.onSurfaceVariant,
          ),
          onPressed: prefs == null ? null : () => favorite(m.id),
        ),
      ],
    );
    const buttonWidth = 88.0;
    final select = current
        ? SizedBox.square(
            dimension: kMinInteractiveDimension,
            child: Tooltip(
              message: l.showroom_using,
              child: Semantics(
                selected: true,
                child: Icon(Icons.check_circle_rounded, color: colors.primary),
              ),
            ),
          )
        : SizedBox(
            width: buttonWidth,
            child: OutlinedButton(
              onPressed: enabled ? () => choose(m) : null,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(buttonWidth, 36),
                tapTargetSize: MaterialTapTargetSize.padded,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                side: BorderSide(color: colors.primary.withValues(alpha: 0.4)),
                backgroundColor: colors.primary.withValues(alpha: 0.1),
                foregroundColor: colors.primary,
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  l.showroom_choose,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          );
    // 大字模式只在名称和耗时旁为操作留位，系列可以使用整行。
    final fullSeries = largeText && timed && !compact && m.family.isNotEmpty;
    Widget besideAction(double width, Widget child) {
      if (!fullSeries) return child;
      return Container(
        constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
        padding: EdgeInsetsDirectional.only(end: width),
        child: child,
      );
    }

    final info = Semantics(
      button: true,
      hint: l.showroom_details,
      child: InkWell(
        onTap: () => openDetails(m, works),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(3, 11, 6, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 5,
            children: [
              besideAction(
                kMinInteractiveDimension * 2,
                Text(
                  m.name,
                  maxLines: compact
                      ? 1
                      : largeText
                      ? 3
                      : 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.onSurface,
                    fontWeight: FontWeight.w700,
                    fontSize: compact ? 16 : 19,
                    height: 1.25,
                  ),
                ),
              ),
              if (m.family.isNotEmpty)
                Text(
                  m.family,
                  maxLines: largeText && !compact ? null : 1,
                  overflow: largeText && !compact
                      ? TextOverflow.visible
                      : TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.onSurfaceVariant,
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
              if (timed)
                besideAction(
                  current ? kMinInteractiveDimension : buttonWidth,
                  Wrap(
                    spacing: 12,
                    runSpacing: 3,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (m.profile['style'] case final String style)
                        Text(
                          style,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.onSurfaceVariant,
                            fontSize: 12,
                            height: 1.4,
                          ),
                        ),
                      FittedBox(fit: BoxFit.scaleDown, child: time(m)),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    final cover = personalCover(m);
    final recentCover = cover == null
        ? null
        : works
              .where((work) => work.id == cover || work.filePath == cover)
              .firstOrNull;
    final published = <Widget>[
      if (theme.isEmpty && m.hasFeatured)
        ...featuredImages(m)
      else
        for (final s in m.samples)
          if (theme.isEmpty || s['theme'] == theme) preview(m, s),
    ];
    final thumbnails = [
      if (theme.isEmpty && recentCover != null)
        personalImage(m, works, MemoryImage(recentCover.bytes))
      else if (theme.isEmpty && cover != null &&
          File(cover).isAbsolute && File(cover).existsSync())
        personalImage(m, works, FileImage(File(cover))),
      ...published,
    ];
    return Container(
      key: ValueKey(m.id),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: sectionSurfaceColor(colors),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: current ? colors.primary : Colors.transparent,
          width: 1.5,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!compact && thumbnails.isNotEmpty) _BrowseDisplay(thumbnails),
          if (!compact &&
              thumbnails.isEmpty &&
              !m.id.startsWith('#'))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 14),
              child: Text(
                m.samples.isEmpty ? l.showroom_noSamples : l.showroom_noTheme,
                style: TextStyle(color: colors.onSurfaceVariant),
                textAlign: TextAlign.center,
              ),
            ),
          if (fullSeries)
            Stack(
              children: [
                SizedBox(width: double.infinity, child: info),
                PositionedDirectional(top: 0, end: 0, child: shortcuts),
                PositionedDirectional(bottom: 0, end: 0, child: select),
              ],
            )
          else
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: inline
                    ? CrossAxisAlignment.center
                    : CrossAxisAlignment.stretch,
                children: [
                  if (compact && thumbnails.isNotEmpty) ...[
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: SizedBox.square(
                        dimension: 56,
                        child: thumbnails.first,
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(child: info),
                  if (inline) ...[
                    shortcuts,
                    select,
                  ] else
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [shortcuts, select],
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget useButton(VoidCallback? action) => FilledButton(
    onPressed: action,
    style: FilledButton.styleFrom(
      minimumSize: const Size(64, 48),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      backgroundColor: colors.primary,
      foregroundColor: colors.onPrimary,
    ),
    child: Text(
      context.l10n.showroom_choose,
      style: const TextStyle(fontWeight: FontWeight.bold),
    ),
  );

  Widget time(ShowroomModel model, {bool details = false}) {
    final l = context.l10n;
    final ms = model.averageMs;
    final seconds = ms == null
        ? null
        : (ms / 1000).toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');
    final value = seconds == null
        ? l.showroom_unmeasured
        : details
        ? l.showroom_mean(seconds)
        : l.showroom_average(seconds);
    final style = TextStyle(
      fontSize: details ? 13 : 12,
      height: 1.4,
      color: colors.onSurfaceVariant,
    );
    return Tooltip(
      message: l.studio_duration,
      child: Wrap(
        spacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Icon(
            Icons.schedule_rounded,
            size: details ? 16 : 14,
            color: colors.onSurfaceVariant,
          ),
          Text(value, style: style),
          if (details && seconds != null)
            Text('· ${l.showroom_count(model.measuredCount)}', style: style),
        ],
      ),
    );
  }
}
