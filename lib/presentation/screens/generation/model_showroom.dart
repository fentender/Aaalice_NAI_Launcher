import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/utils/localization_extension.dart';
import '../../../data/datasources/remote/local_image_api.dart';
import '../../providers/generation/local_generation_controller.dart';
import '../../providers/image_generation_provider.dart';
import '../../providers/generation/preview_selection_provider.dart';
import 'widgets/local_generation_panel.dart';
import 'studio_button.dart';
import '../../agent_chat/providers/agent_chat_notifier.dart';

part 'showroom_detail.dart';

class ModelSwitcher extends ConsumerWidget {
  const ModelSwitcher({super.key, required this.openChat});
  final VoidCallback openChat;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pc = ref.watch(localGenerationProvider);
    final selected = pc.selection ?? '';
    final samples = pc.showcase(selected)?['samples'] as List?;
    return InkWell(
      onTap: () async {
        final request = await Navigator.push(
          context,
          MaterialPageRoute<String>(builder: (_) => const _Showroom()),
        );
        if (request == null || !context.mounted) return;
        final chat = ref.read(agentChatNotifierProvider.notifier);
        await chat.ensureInitialized();
        if (!context.mounted) return;
        final prior = ref.read(agentChatNotifierProvider).composerText;
        chat.setComposerText([if (prior.isNotEmpty) prior, request].join('\n'));
        openChat();
      },
      borderRadius: BorderRadius.circular(18),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (samples != null && samples.isNotEmpty)
            SizedBox.square(
              dimension: 38,
              child: _Sample(samples.first['thumbnail'] as String),
            )
          else
            const Icon(Icons.layers_outlined, color: Color(0xffffd893)),
          const SizedBox(width: 7),
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  pc.usesComputer
                      ? pc.showcase(selected)?['profile']?['name'] as String? ??
                            pc.canvasChoices[selected] ??
                            selected
                      : 'NovelAI',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                  ),
                ),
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
          const Icon(Icons.expand_more, size: 18),
        ],
      ),
    );
  }
}

class _Sample extends ConsumerWidget {
  const _Sample(this.keyId, {this.fit = BoxFit.cover});
  final String keyId;
  final BoxFit fit;
  @override
  Widget build(BuildContext context, WidgetRef ref) => ClipRRect(
    borderRadius: BorderRadius.circular(12),
    child: FutureBuilder<Uint8List>(
      future: ref.watch(localGenerationProvider).sample(keyId),
      builder: (context, state) =>
          state.connectionState == ConnectionState.done && state.hasData
          ? Image.memory(state.requireData, fit: fit)
          : Icon(
              state.hasError
                  ? Icons.broken_image_outlined
                  : Icons.image_outlined,
            ),
    ),
  );
}

const _gold = Color(0xffffd697);
const _muted = Color(0xffc4beb5);
const _panel = Color(0xff222327);
const _black = Color(0xff131417);

/// 电脑记录只按回执中的画布身份归属。缺少来源的导入图不归入云端。
bool showroomMatches(GeneratedImage image, String id, String cloudModel) {
  if (image.kind != GeneratedImageKind.completed) return false;
  final receipt = image.computerReceipt;
  if (receipt != null) {
    final canvas = receipt.canvas;
    return canvas == null ? id == '#${receipt.workflow}' : canvas.model == id;
  }
  final metadata = image.metadata;
  return id.isEmpty &&
      metadata?.software == 'NovelAI' &&
      metadata?.importableModel == cloudModel;
}

class _Showroom extends ConsumerStatefulWidget {
  const _Showroom();
  @override
  ConsumerState<_Showroom> createState() => _ShowroomState();
}

class _ShowroomState extends ConsumerState<_Showroom> {
  String label(String id) {
    if (id == '3d') return '3D';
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
    return i < 0 ? id : context.l10n.studio_labels.split(',')[i];
  }

  final compared = <String>{};
  final search = TextEditingController();
  String baseFilter = '', useFilter = '';
  bool other = false;
  String query = '', filter = '', theme = '', category = '';
  bool compact = false;
  SharedPreferences? prefs;
  List<String> favorites = [], recent = [];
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

  Future<void> choose(String id) async {
    await ref.read(localGenerationProvider).selectCanvas(id);
    recent = [id, ...recent.where((e) => e != id).take(19)];
    await prefs!.setStringList('studio.recent', recent);
    if (mounted) Navigator.pop(context);
  }

  String duration(num? ms) => ms == null
      ? context.l10n.studio_unknown
      : "${(ms / 1000).toStringAsFixed(1)} ${label('seconds')}";

  String evidence(Map item) {
    final l = context.l10n;
    return "${label(item['theme'] as String)} · ${l.studio_time} ${duration(item['elapsed_ms'] as num?)} · ${l.studio_load} ${duration(item['load_ms'] as num?)}";
  }

  void ask(Map<String, String> models, LocalGenerationController pc) {
    final l = context.l10n;
    final lines = [
      l.studio_advice,
      l.studio_duration,
      for (final id in models.keys) ...[
        models[id]!,
        if (profile(id).isNotEmpty)
          [
            family(profile(id)),
            profile(id)['style'],
            profile(id)['usage'],
          ].join(' · '),
        (pc.showcase(id)?['operations'] as List?)
                ?.cast<String>()
                .map(label)
                .join(' · ') ??
            l.studio_unknown,
        for (final item in samples(id))
          if (theme.isEmpty || item['theme'] == theme) evidence(item),
      ],
    ];
    Navigator.pop(context, lines.join('\n'));
  }

  Future<void> refine(Iterable<String> ids) async {
    final l = context.l10n;
    final families = {
      for (final id in ids)
        if (profile(id)['family'] case final String text) text,
    };
    final usages = {
      for (final id in ids)
        if (profile(id)['usage'] case final String text) text,
    };
    final styles = {
      for (final id in ids)
        for (final s in samples(id))
          if (s['category'] case final String text) text,
    };
    final hasOther = ids.any((id) => id.startsWith('#'));
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: _panel,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (sheet) => StatefulBuilder(
        builder: (sheet, redraw) {
          Widget group(
            String title,
            Iterable<String> values,
            String selected,
            ValueChanged<String> change, {
            bool translate = false,
          }) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              section(title),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final v in values)
                    ChoiceChip(
                      label: Text(translate ? label(v) : v),
                      showCheckmark: false,
                      labelStyle: TextStyle(
                        color: selected == v ? _black : _muted,
                      ),
                      selectedColor: _gold,
                      selected: selected == v,
                      onSelected: (on) {
                        setState(() => change(on ? v : ''));
                        redraw(() {});
                      },
                    ),
                ],
              ),
            ],
          );
          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (families.isNotEmpty)
                    group(
                      l.showroom_family,
                      families,
                      baseFilter,
                      (v) => baseFilter = v,
                    ),
                  if (styles.isNotEmpty)
                    group(
                      l.showroom_style,
                      styles,
                      category,
                      (v) => category = v,
                      translate: true,
                    ),
                  if (usages.isNotEmpty)
                    group(
                      l.showroom_use,
                      usages,
                      useFilter,
                      (v) => useFilter = v,
                    ),
                  if (hasOther)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      activeThumbColor: _gold,
                      title: Text(l.showroom_other),
                      value: other,
                      onChanged: (v) {
                        setState(() => other = v);
                        redraw(() {});
                      },
                    ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      TextButton(
                        onPressed: () {
                          setState(() {
                            baseFilter = category = useFilter = '';
                            other = false;
                          });
                          redraw(() {});
                        },
                        child: Text(l.showroom_all),
                      ),
                      const Spacer(),
                      FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: _gold,
                          foregroundColor: _black,
                        ),
                        onPressed: () => Navigator.pop(sheet),
                        child: Text(
                          MaterialLocalizations.of(sheet).okButtonLabel,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final pc = ref.watch(localGenerationProvider);
    final all = {
      '': 'NovelAI',
      for (final e in pc.canvasChoices.entries)
        e.key: profile(e.key)['name'] as String? ?? e.value,
    };
    final history = ref
        .watch(imageGenerationNotifierProvider)
        .mergedPanelImages;
    final cloudModel = ref.watch(
      generationParamsNotifierProvider.select((p) => p.model),
    );
    final ids =
        (switch (filter) {
              'fav' => favorites,
              'recent' => recent,
              'compare' => compared,
              _ => all.keys,
            })
            .where(
              (id) =>
                  all.containsKey(id) &&
                  (filter.isNotEmpty ||
                      query.isNotEmpty ||
                      id.startsWith('#') == other) &&
                  (baseFilter.isEmpty || profile(id)['family'] == baseFilter) &&
                  (useFilter.isEmpty || profile(id)['usage'] == useFilter) &&
                  [all[id], ...profile(id).values]
                      .whereType<String>()
                      .join(' ')
                      .toLowerCase()
                      .contains(query) &&
                  (category.isEmpty ||
                      samples(id).any((e) => e['category'] == category)),
            )
            .toList();
    final active = [
      baseFilter,
      useFilter,
      if (category.isNotEmpty) label(category),
      if (other) l.showroom_other,
    ].where((s) => s.isNotEmpty);
    return Scaffold(
      backgroundColor: _black,
      appBar: AppBar(
        titleSpacing: 0,
        backgroundColor: _black,
        title: FittedBox(fit: BoxFit.scaleDown, child: Text(l.studio_models)),
        actions: [
          const LocalGenerationButton(),
          IconButton(
            onPressed: pc.connected && !pc.busy && !pc.hasJob
                ? pc.refresh
                : null,
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: l.showroom_compact,
            onPressed: () => setState(() => compact = !compact),
            icon: Icon(compact ? Icons.view_agenda_outlined : Icons.view_list),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(14),
          children: [
            TextField(
              controller: search,
              onChanged: (s) => setState(() => query = s.trim().toLowerCase()),
              decoration: InputDecoration(
                filled: true,
                fillColor: _panel,
                isDense: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide.none,
                ),
                prefixIcon: const Icon(Icons.search),
                suffixIcon: query.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () {
                          search.clear();
                          setState(() => query = '');
                        },
                      ),
                hintText: l.showroom_search,
              ),
            ),
            if (active.isNotEmpty)
              Wrap(
                spacing: 6,
                children: [
                  for (final value in active)
                    InputChip(
                      label: Text(value),
                      onDeleted: () => setState(() {
                        if (value == baseFilter) {
                          baseFilter = '';
                        } else if (value == useFilter) {
                          useFilter = '';
                        } else if (value == l.showroom_other) {
                          other = false;
                        } else {
                          category = '';
                        }
                      }),
                    ),
                ],
              ),
            Row(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final e in {
                          'fav': l.studio_favorite,
                          'recent': l.studio_recent,
                          'compare': '${l.studio_compare} · ${compared.length}',
                        }.entries)
                          FilterChip(
                            showCheckmark: false,
                            selectedColor: _gold,
                            labelStyle: TextStyle(
                              color: filter == e.key ? _black : _muted,
                            ),
                            label: Text(e.value),
                            selected: filter == e.key,
                            onSelected: (on) =>
                                setState(() => filter = on ? e.key : ''),
                          ),
                      ],
                    ),
                  ),
                ),
                if (pc.connected)
                  IconButton(
                    tooltip: l.showroom_family,
                    icon: Icon(
                      Icons.tune,
                      color: active.isNotEmpty ? _gold : _muted,
                    ),
                    onPressed: () => refine(all.keys),
                  ),
              ],
            ),
            if ((!compact || filter == 'compare') && pc.connected && !other)
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final t in {'', 'portrait', 'landscape', 'city'})
                      ChoiceChip(
                        showCheckmark: false,
                        selectedColor: const Color(0xff513c25),
                        labelStyle: TextStyle(
                          color: theme == t ? _gold : _muted,
                        ),
                        label: Text(t.isEmpty ? l.showroom_all : label(t)),
                        selected: theme == t,
                        onSelected: (on) => setState(() => theme = on ? t : ''),
                      ),
                  ],
                ),
              ),
            if (filter == 'compare' && ids.length >= 2 && !compact)
              comparison(ids, all),
            if (ids.isNotEmpty && filter == 'compare')
              StudioButton(
                finish: StudioFinish.orbit,
                onPressed: () => ask({for (final id in ids) id: all[id]!}, pc),
                child: Text('✦  ${l.studio_ask} · ${l.studio_compare}'),
              ),
            if (ids.isEmpty)
              Padding(
                padding: const EdgeInsets.all(24),
                child: Center(child: Text(l.showroom_empty)),
              ),
            for (final id in ids)
              card(
                pc,
                id,
                all[id]!,
                works: history
                    .where((e) => showroomMatches(e, id, cloudModel))
                    .toList(),
                comparing: filter == 'compare' && ids.length >= 2,
              ),
          ],
        ),
      ),
    );
  }

  List<Map> samples(String id) =>
      (ref.read(localGenerationProvider).showcase(id)?['samples'] as List? ??
              const [])
          .cast<Map>();

  Widget comparison(List<String> ids, Map<String, String> names) {
    final l = context.l10n;
    final themes = {
      for (final id in ids)
        for (final sample in samples(id))
          if (theme.isEmpty || sample['theme'] == theme)
            sample['theme'] as String,
    };
    return LayoutBuilder(
      builder: (context, bounds) {
        final width = bounds.maxWidth / 2;
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final id in ids)
                SizedBox(
                  width: width,
                  child: Column(
                    children: [
                      Text(
                        names[id]!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      for (final t in themes) ...[
                        if (samples(
                              id,
                            ).where((s) => s['theme'] == t).firstOrNull
                            case final sample?) ...[
                          SizedBox.square(
                            dimension: width,
                            child: preview(sample, fit: BoxFit.contain),
                          ),
                          Text(
                            '${label(t)} · ${duration(sample['elapsed_ms'] as num?)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ] else ...[
                          SizedBox.square(
                            dimension: width,
                            child: Center(child: Text(l.studio_unknown)),
                          ),
                          Text(label(t), maxLines: 1),
                        ],
                        const SizedBox(height: 12),
                      ],
                    ],
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  List<LocalImageModel> workflows(String id) => ref
      .read(localGenerationProvider)
      .models
      .where((e) => e.canvas?.model == id || '#${e.id}' == id)
      .toList();

  Map profile(String id) =>
      ref.read(localGenerationProvider).showcase(id)?['profile'] as Map? ??
      const {};
  String family(Map info) =>
      [info['family'], info['series']].whereType<String>().join(' · ');

  Widget card(
    LocalGenerationController pc,
    String id,
    String name, {
    required bool comparing,
    required List<GeneratedImage> works,
  }) {
    final l = context.l10n;
    final info = profile(id);
    final values = samples(id);
    final items = values
        .where((s) => theme.isEmpty || s['theme'] == theme)
        .toList();
    final ms = items.firstOrNull?['elapsed_ms'] as num?;
    final operations =
        (pc.showcase(id)?['operations'] as List?)?.cast<String>() ?? const [];
    final ops = operations.isNotEmpty
        ? operations.map(label).join(' · ')
        : id.startsWith('#')
        ? l.showroom_other
        : '';
    final selected = (pc.selection ?? '') == id;
    final canChoose = prefs != null && !pc.busy && !pc.hasJob;
    final isCloud = id.isEmpty;
    final fav = favorites.contains(id);
    final base = family(info);
    final caption = [
      info['style'],
      info['usage'],
    ].whereType<String>().toSet().join(' · ');
    final wide = !compact && !comparing;
    final clock = ms == null
        ? l.showroom_unmeasured
        : '${l.showroom_time} ${duration(ms)}';
    return Container(
      key: ValueKey('model-$id'),
      margin: const EdgeInsets.only(top: 12),
      decoration: BoxDecoration(
        color: _panel,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: selected ? _gold : Colors.white10),
      ),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (wide && items.isNotEmpty) ...[
              AspectRatio(
                aspectRatio: items.length == 1 ? 1.45 : 1.6,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(flex: 2, child: preview(items.first)),
                    if (items.length > 1)
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final s in items.skip(1).take(2))
                              Expanded(child: preview(s)),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
            ],
            Row(
              children: [
                if (isCloud)
                  const Padding(
                    padding: EdgeInsets.only(right: 8),
                    child: Icon(Icons.cloud_outlined, color: _gold, size: 22),
                  ),
                if (compact && items.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: SizedBox.square(
                      dimension: 46,
                      child: preview(items.first),
                    ),
                  ),
                Expanded(
                  child: Text(
                    name,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 17,
                      color: Colors.white,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: l.studio_compare,
                  visualDensity: VisualDensity.compact,
                  onPressed: () => setState(() {
                    if (!compared.add(id)) compared.remove(id);
                  }),
                  icon: Icon(
                    compared.contains(id)
                        ? Icons.check_box
                        : Icons.compare_outlined,
                    size: 21,
                    color: compared.contains(id) ? _gold : _muted,
                  ),
                ),
                IconButton(
                  tooltip: l.studio_favorite,
                  visualDensity: VisualDensity.compact,
                  onPressed: prefs == null
                      ? null
                      : () async {
                          setState(() {
                            if (!favorites.remove(id)) favorites.insert(0, id);
                          });
                          await prefs!.setStringList(
                            'studio.favorites',
                            favorites,
                          );
                        },
                  icon: Icon(
                    fav ? Icons.favorite : Icons.favorite_border,
                    size: 21,
                    color: fav ? _gold : _muted,
                  ),
                ),
              ],
            ),
            if (!isCloud) ...[
              if (base.isNotEmpty)
                Text(
                  '${l.showroom_family}  $base',
                  style: const TextStyle(
                    color: _gold,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              if (wide && caption.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    caption,
                    style: const TextStyle(color: Colors.white, fontSize: 14),
                  ),
                ),
              if (items.isEmpty && !id.startsWith('#'))
                Padding(
                  padding: const EdgeInsets.only(top: 5),
                  child: Text(
                    values.isEmpty ? l.showroom_noSamples : l.showroom_noTheme,
                    style: const TextStyle(color: _muted, fontSize: 13),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.only(top: 6, bottom: 4),
                child: Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  children: [
                    if (ops.isNotEmpty)
                      Text(
                        ops,
                        style: const TextStyle(color: _muted, fontSize: 12),
                      ),
                    if (!id.startsWith('#'))
                      Text(
                        '◷  $clock',
                        style: const TextStyle(color: _muted, fontSize: 12),
                      ),
                  ],
                ),
              ),
            ] else
              Text(
                l.showroom_cloud,
                style: const TextStyle(color: _muted, fontSize: 12),
              ),
            const SizedBox(height: 6),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                TextButton(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 5),
                  ),
                  onPressed: () => openDetails(id, name, pc),
                  child: Text(
                    l.showroom_details,
                    style: const TextStyle(color: _gold),
                  ),
                ),
                if (works.isNotEmpty)
                  TextButton(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                    ),
                    onPressed: () => openWorks(name, works),
                    child: Text(
                      l.showroom_mine,
                      style: const TextStyle(color: _gold),
                    ),
                  ),
                if (selected)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      '✓  ${l.showroom_using}',
                      style: const TextStyle(
                        color: _gold,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  )
                else
                  FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: _gold,
                      disabledBackgroundColor: _black,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                    ),
                    onPressed: canChoose ? () => choose(id) : null,
                    child: Text(
                      l.showroom_choose,
                      style: TextStyle(color: canChoose ? _black : _muted),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget preview(Map s, {BoxFit fit = BoxFit.cover}) => GestureDetector(
    onTap: () => showDialog<void>(
      context: context,
      builder: (_) => Dialog(
        child: InteractiveViewer(
          child: _Sample(s['image'] as String, fit: BoxFit.contain),
        ),
      ),
    ),
    child: Padding(
      padding: const EdgeInsets.all(2),
      child: _Sample(s['thumbnail'] as String, fit: fit),
    ),
  );
}
