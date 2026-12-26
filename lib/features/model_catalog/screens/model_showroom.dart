import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import '../../library/providers/gallery_album_provider.dart';
import '../../library/widgets/gallery/album_select_dialog.dart';
import 'package:dio/dio.dart';
import 'package:flutter/gestures.dart'
    show DragStartBehavior, PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../../../core/utils/decoded_image_size.dart';
import '../../../design_system/collection_controls.dart';
import '../../../design_system/page_top_bar.dart';
import '../../../l10n/app_localizations.dart';
import '../../../design_system/layouts/adaptive_form_footer.dart';
import '../../../design_system/layouts/adaptive_presenter.dart';
import '../../../design_system/layouts/content_sized_adaptive_form.dart';
import '../../../design_system/layouts/window_size_class.dart';
import '../../../design_system/theme/core/layered_surface_style.dart';
import '../../../app/composition/database/database_providers.dart';
import '../../../design_system/feedback/app_toast.dart';
import '../../../design_system/feedback/app_state_view.dart';
import '../../../design_system/components/compact_icon_button.dart';
import '../../../design_system/components/image_card_frame.dart';
import '../../../design_system/components/themed_slider.dart';
import '../../../design_system/components/local_menu_anchor.dart';
import '../../../design_system/components/horizontal_action_strip.dart';
import '../../../design_system/components/themed_confirm_dialog.dart';
import '../../library/widgets/image_detail/file_image_detail_data.dart';
import '../../library/widgets/image_detail/image_detail_viewer.dart';
import '../../library/database/datasources/gallery_records.dart';
import '../../library/services/gallery_generation_source.dart';
import '../../library/presentation/local_gallery_deletion.dart';
import '../../library/services/generated_image_file_link.dart';
import '../../library/presentation/generation_image_deletion.dart';
import '../../generation/utils/asset_protection_guard.dart';
import '../../prompt/schemes/prompt_scheme_sheet.dart';
import '../../../shared/utils/localization_extension.dart';
import '../../../design_system/components/image_viewport_surface.dart';
import '../../../infrastructure/gateway/local_image_api.dart';
import '../../../infrastructure/gateway/local_composition.dart';
import '../../../infrastructure/gateway/local_model_resource.dart';
import '../../../infrastructure/platform/image_file_picker.dart';
import '../../creation/application/canvas_model_operations.dart';
import '../../creation/presentation/condition_feedback.dart';
import '../../generation/providers/generation/local_generation_controller.dart';
import '../../generation/providers/generation/local_workflow_draft.dart';
import '../../generation/providers/image_generation_provider.dart';
import '../../generation/providers/generation/preview_selection_provider.dart';
import '../model_catalog.dart';
import '../lora_catalog.dart';
import '../model_selection.dart';
import '../showroom_display_material.dart';
import 'showroom_sample.dart';
import 'showroom_position.dart';
import 'model_registry.dart';
import 'lora_recommendations.dart';

part 'showroom_detail.dart';
part 'showroom_display.dart';
part 'lora_showroom.dart';
part 'lora_sample_editor.dart';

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
    final locked = pc.canvas.canvasLocks.contains('model');
    final selected = pc.canvas.selection ?? '';
    final name =
        pc.showcase(selected)?['profile']?['name'] as String? ??
        pc.canvasChoices[selected] ??
        selected;
    return InkWell(
      onLongPress: pc.canvas.toggleModelLock,
      onTap: () => openModelShowroom(
        context,
        current: selected,
        openChat: openChat,
        applyLora: (page, modelId, loraId) => _applyCanvasShowroomLora(
          page,
          ref.read(canvasModelOperationsProvider),
          modelId,
          loraId,
          current: () => context.mounted && page.mounted,
        ),
        apply: (page, id, {recipe}) => selectCanvasModel(
          ref,
          id,
          recipe: recipe,
          context: page,
          current: () =>
              context.mounted &&
              page.mounted &&
              (pc.canvas.selection ?? '') == selected,
        ),
      ),
      borderRadius: BorderRadius.circular(18),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (compact && selected.isEmpty)
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primaryContainer,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                Icons.layers_rounded,
                color: Theme.of(context).colorScheme.onPrimaryContainer,
              ),
            )
          else
            ModelThumbnail(id: selected),
          const SizedBox(width: 7),
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name.isEmpty ? context.l10n.studio_models : name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                if (!compact || pc.needsConnection)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.circle,
                        size: 8,
                        color: pc.needsConnection
                            ? Colors.grey
                            : Colors.greenAccent,
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          pc.needsConnection
                              ? context.l10n.studio_offline
                              : context.l10n.studio_connected,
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
          if (compact && !pc.needsConnection)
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
              color: Theme.of(context).colorScheme.primary,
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
  return receipt != null && galleryReceiptModelId(receipt) == id;
}

typedef ApplyModel =
    Future<bool> Function(
      BuildContext context,
      String id, {
      DisplayRecipe? recipe,
    });

Future<void> openModelShowroom(
  BuildContext context, {
  required String? current,
  required ApplyModel apply,
  VoidCallback? openChat,
  ApplyShowroomLora? applyLora,
}) async {
  final chat = await Navigator.push<bool>(
    context,
    MaterialPageRoute<bool>(
      builder: (_) => _Showroom(current, apply, openChat != null, applyLora),
    ),
  );
  if (chat == true && context.mounted) openChat!();
}

class _Showroom extends ConsumerStatefulWidget {
  const _Showroom(this.current, this.apply, this.canChat, this.applyLora);
  final String? current;
  final ApplyModel apply;
  final bool canChat;
  final ApplyShowroomLora? applyLora;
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

class _ShowroomState extends ConsumerState<_Showroom> with _LoraShowroom {
  final search = TextEditingController();
  late ShowroomPosition _models;
  @override
  late ShowroomPosition _loras;
  late String _browseKey;
  late final AppLifecycleListener _lifecycle;
  ShowroomPosition get _active => showingLoras ? _loras : _models;
  bool compact = false, other = false, choosing = false;
  _Group group = _Group.all;
  _Order order = _Order.original;
  String base = '', usage = '', style = '', operation = '', theme = '';
  @override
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
    _lifecycle = AppLifecycleListener(onPause: _remember);
    SharedPreferences.getInstance().then((value) {
      if (!mounted) return;
      setState(() {
        prefs = value;
        favorites = value.getStringList('studio.favorites') ?? [];
        recent = value.getStringList('studio.recent') ?? [];
        _restore(ref.read(localGenerationProvider).pairingTarget);
      });
    });
  }

  void _restore(String? peer) {
    _browseKey = 'showroom.browse.v1.${peer ?? 'offline'}';
    Map<String, dynamic> data = const {};
    try {
      final raw = prefs!.get(_browseKey);
      if ((raw is String ? jsonDecode(raw) : null)
          case final Map<String, dynamic> saved) {
        data = saved;
      }
    } on FormatException {
      // 无效的浏览记录不影响选型。
    }
    String value(String key) => data[key] is String ? data[key] as String : '';
    Map<String, dynamic> position(String key) =>
        data[key] is Map<String, dynamic>
        ? data[key] as Map<String, dynamic>
        : const {};
    _models = ShowroomPosition(position('models'));
    _loras = ShowroomPosition(position('loras'), columns: 2);
    showingLoras = data['lora'] == true;
    compact = data['compact'] == true;
    other = data['other'] == true;
    group = _Group.values.asNameMap()[value('group')] ?? _Group.all;
    order = _Order.values.asNameMap()[value('order')] ?? _Order.original;
    search.text = value('query');
    base = value('base');
    usage = value('usage');
    style = value('style');
    operation = value('operation');
    theme = value('theme');
    loraSearch.text = value('loraQuery');
    loraGroup = _Group.values.asNameMap()[value('loraGroup')] ?? _Group.all;
    loraBase = value('loraBase').isEmpty ? null : value('loraBase');
    loraCategory = value('loraCategory').isEmpty ? null : value('loraCategory');
  }

  void _remember() {
    prefs?.setString(
      _browseKey,
      jsonEncode({
        'models': _models.snapshot,
        'loras': _loras.snapshot,
        'lora': showingLoras,
        'compact': compact,
        'other': other,
        'group': group.name,
        'order': order.name,
        'query': search.text,
        'base': base,
        'usage': usage,
        'style': style,
        'operation': operation,
        'theme': theme,
        'loraQuery': loraSearch.text,
        'loraGroup': loraGroup.name,
        'loraBase': loraBase,
        'loraCategory': loraCategory,
      }),
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    if (prefs != null) {
      _remember();
      _models.dispose();
      _loras.dispose();
    }
    search.dispose();
    super.dispose();
  }

  @override
  Future<void> openLoraModel(String id) async {
    final computer = ref.read(localGenerationProvider);
    final name = computer.canvasChoices[id];
    if (name == null || !mounted) return;
    final model = ShowroomModel(
      id,
      name,
      computer.showcase(id),
      computer.models,
    );
    final works = ref
        .read(imageGenerationNotifierProvider)
        .mergedPanelImages
        .where((work) => showroomMatches(work, id))
        .toList();
    await openDetails(model, works);
  }

  Future<void> choose(ShowroomModel model, {DisplayRecipe? recipe}) async {
    final pc = ref.read(localGenerationProvider);
    if (choosing || pc.busy || pc.hasJob) return;
    setState(() => choosing = true);
    try {
      final id = model.id;
      final room = ModalRoute.of(context)!;
      final ok = await widget.apply(context, id, recipe: recipe);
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
    if (prefs == null) return const Scaffold();
    ref.listen(localGenerationProvider.select((pc) => pc.pairingTarget), (
      _,
      peer,
    ) {
      _remember();
      final oldModels = _models, oldLoras = _loras;
      setState(() => _restore(peer));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        oldModels.dispose();
        oldLoras.dispose();
      });
    });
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
    if (!showingLoras) _models.bind([for (final model in models) model.id]);
    return DefaultTabController(
      key: ValueKey(_browseKey),
      initialIndex: showingLoras ? 1 : 0,
      length: 2,
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: _contentWidth),
              child: NotificationListener<ScrollEndNotification>(
                onNotification: (event) {
                  if (event.depth == 0) _active.capture();
                  return false;
                },
                child: CustomScrollView(
                  key: ObjectKey(_active),
                  controller: _active,
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  slivers: [
                    header(),
                    if (showingLoras)
                      ...loraSlivers(pc)
                    else ...[
                      SliverToBoxAdapter(child: controls(pc, all)),
                      if (search.text.isEmpty && pc.registry.isNotEmpty)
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
                                Flexible(
                                  child: Text(
                                    context.l10n.showroom_cachedOffline,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: colors.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      if (models.isEmpty)
                        SliverToBoxAdapter(
                          child: AppStateView.empty(
                            title: context.l10n.showroom_empty,
                            message: pc.connected
                                ? null
                                : context.l10n.studio_offline,
                            icon: pc.connected
                                ? Icons.layers_outlined
                                : Icons.cloud_off_outlined,
                          ),
                        ),
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
                        sliver: SliverList.builder(
                          key: _models.listKey,
                          itemCount: models.length,
                          itemBuilder: (context, i) {
                            final m = models[i];
                            final works = history
                                .where((item) => showroomMatches(item, m.id))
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
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget header() => SliverAppBar(
    backgroundColor: sectionSurfaceColor(colors),
    surfaceTintColor: Colors.transparent,
    scrolledUnderElevation: 0,
    titleSpacing: 0,
    pinned: true,
    toolbarHeight: PageTopBar.heightOf(context),
    title: PageTopBar.scaleTitle(
      context,
      PageTitle(context.l10n.resourceShowroom_title),
    ),
    bottom: TabBar(
      onTap: (index) {
        _active.capture();
        setState(() => showingLoras = index == 1);
      },
      tabs: [
        Tab(text: context.l10n.resourceShowroom_baseModels),
        Tab(text: context.l10n.resourceShowroom_lora),
      ],
    ),
  );

  Widget controls(LocalGenerationController pc, List<ShowroomModel> all) {
    final l = context.l10n;
    final names = [l.showroom_all, l.studioPicker_recent, l.showroom_favorites];
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Column(
        spacing: 4,
        children: [
          Row(
            spacing: 4,
            children: [
              Expanded(
                child: CollectionSearchField(
                  key: const ValueKey('showroom-model-search'),
                  controller: search,
                  hintText: l.showroom_search,
                  clearTooltip: l.common_clear,
                  onChanged: (_) => setState(() {}),
                ),
              ),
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
                  compact
                      ? Icons.view_agenda_outlined
                      : Icons.view_list_outlined,
                  color: compact ? colors.primary : null,
                ),
              ),
            ],
          ),
          Row(
            spacing: 8,
            children: [
              Expanded(
                child: HorizontalActionStrip(
                  child: Row(
                    spacing: 7,
                    children: [
                      for (final g in _Group.values)
                        CollectionFilterChip.choice(
                          label: Text(names[g.index]),
                          selected: group == g,
                          onSelected: (_) => setState(() => group = g),
                        ),
                    ],
                  ),
                ),
              ),
              CompactIconButton(
                icon: Icons.tune_rounded,
                label: l.common_category,
                tooltip: l.common_filter,
                isActive: filtered,
                onPressed: () => refine(all),
              ),
            ],
          ),
          const Divider(),
        ],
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
          ) => CollectionFilterChip.choice(
            label: Text(text),
            selected: isSelected,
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
                                    base = usage = style = operation = theme =
                                        '';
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
            child: FilledButton(
              onPressed: enabled ? () => choose(m) : null,
              style: FilledButton.styleFrom(
                minimumSize: const Size(buttonWidth, 36),
                tapTargetSize: MaterialTapTargetSize.padded,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: Text(
                l.showroom_choose,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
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
                      time(m),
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
      else if (theme.isEmpty &&
          cover != null &&
          File(cover).isAbsolute &&
          File(cover).existsSync())
        personalImage(m, works, FileImage(File(cover))),
      ...published,
    ];
    return Padding(
      key: ValueKey(m.id),
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: sectionSurfaceColor(colors),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: current
              ? BorderSide(color: colors.primary, width: 1.5)
              : BorderSide.none,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!compact && thumbnails.isNotEmpty) _BrowseDisplay(thumbnails),
            if (!compact && thumbnails.isEmpty && !m.id.startsWith('#'))
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 14, 12, 4),
                child: Text(
                  m.samples.isEmpty ? l.showroom_noSamples : l.showroom_noTheme,
                  style: TextStyle(color: colors.onSurfaceVariant),
                  textAlign: TextAlign.center,
                ),
              ),
            Padding(
              padding: const EdgeInsets.all(10),
              child: fullSeries
                  ? Stack(
                      children: [
                        SizedBox(width: double.infinity, child: info),
                        PositionedDirectional(top: 0, end: 0, child: shortcuts),
                        PositionedDirectional(bottom: 0, end: 0, child: select),
                      ],
                    )
                  : IntrinsicHeight(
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
            ),
          ],
        ),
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
