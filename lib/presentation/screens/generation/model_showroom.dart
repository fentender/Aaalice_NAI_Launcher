import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/utils/localization_extension.dart';
import '../../providers/generation/local_generation_controller.dart';
import '../../providers/image_generation_provider.dart';
import '../../providers/generation/preview_selection_provider.dart';
import 'widgets/local_generation_panel.dart';
import 'studio_button.dart';
import '../../agent_chat/providers/agent_chat_notifier.dart';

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
                      ? pc.canvasChoices[selected] ?? selected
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

class _Showroom extends ConsumerStatefulWidget {
  const _Showroom();
  @override
  ConsumerState<_Showroom> createState() => _ShowroomState();
}

class _ShowroomState extends ConsumerState<_Showroom> {
  String label(String id) {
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

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final pc = ref.watch(localGenerationProvider);
    final all = {'': 'NovelAI', ...pc.canvasChoices};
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
                  all[id]!.toLowerCase().contains(query) &&
                  (category.isEmpty ||
                      samples(id).any((e) => e['category'] == category)),
            )
            .toList();
    final categories = {
      for (final id in all.keys)
        for (final item in samples(id))
          if (item['category'] != null) item['category'] as String,
    };
    return Scaffold(
      backgroundColor: const Color(0xff17181c),
      appBar: AppBar(
        title: Text(l.studio_models),
        actions: [
          const LocalGenerationButton(),
          IconButton(
            onPressed: pc.connected && !pc.busy && !pc.hasJob
                ? pc.refresh
                : null,
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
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
              onChanged: (s) => setState(() => query = s.trim().toLowerCase()),
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: MaterialLocalizations.of(context).searchFieldLabel,
              ),
            ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final e in {
                    'fav': l.studio_favorite,
                    'recent': l.studio_recent,
                    'compare': '${l.studio_compare} · ${compared.length}',
                  }.entries)
                    FilterChip(
                      label: Text(e.value),
                      selected: filter == e.key,
                      onSelected: (on) =>
                          setState(() => filter = on ? e.key : ''),
                    ),
                  for (final c in categories)
                    FilterChip(
                      label: Text(label(c)),
                      selected: category == c,
                      onSelected: (on) =>
                          setState(() => category = on ? c : ''),
                    ),
                ],
              ),
            ),
            if (!compact || filter == 'compare')
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final t in {'portrait', 'landscape', 'city'})
                      ChoiceChip(
                        label: Text(label(t)),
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
                child: Center(child: Text(l.studio_unknown)),
              ),
            for (final id in ids)
              card(
                pc,
                id,
                all[id]!,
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

  Widget card(
    LocalGenerationController pc,
    String id,
    String name, {
    required bool comparing,
  }) {
    final l = context.l10n;
    final items = samples(
      id,
    ).where((s) => theme.isEmpty || s['theme'] == theme).toList();
    final ms = items.firstOrNull?['elapsed_ms'];
    final ops =
        (pc.showcase(id)?['operations'] as List?)
            ?.cast<String>()
            .map(label)
            .join(' · ') ??
        '';
    final selected = (pc.selection ?? '') == id;
    return Card(
      color: selected ? const Color(0xff453625) : const Color(0xff242529),
      margin: const EdgeInsets.only(top: 12),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          if (!compact && items.isNotEmpty && !comparing)
            AspectRatio(
              aspectRatio: 1.65,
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
          ListTile(
            onTap: prefs == null || pc.busy ? null : () => choose(id),
            title: Text('${selected ? "✓ " : ""}$name'),
            subtitle: Text(
              [
                if (ops.isNotEmpty) ops,
                '${l.studio_time} · ${duration(ms as num?)}',
              ].join('\n'),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: l.studio_compare,
                  isSelected: compared.contains(id),
                  onPressed: () => setState(() {
                    if (!compared.add(id)) compared.remove(id);
                  }),
                  icon: const Icon(Icons.compare),
                  selectedIcon: const Icon(Icons.check_box),
                ),
                IconButton(
                  tooltip: l.studio_favorite,
                  onPressed: prefs == null
                      ? null
                      : () {
                          setState(() {
                            if (!favorites.remove(id)) favorites.add(id);
                          });
                          prefs!.setStringList('studio.favorites', favorites);
                        },
                  icon: Icon(
                    favorites.contains(id)
                        ? Icons.favorite
                        : Icons.favorite_outline,
                  ),
                ),
              ],
            ),
          ),
          if (!compact)
            ExpansionTile(
              title: Text('${l.studio_examples} · ${l.studio_art}'),
              children: [
                if (items.isNotEmpty) Text(l.studio_duration),
                for (final item in items)
                  ListTile(
                    leading: SizedBox.square(
                      dimension: 44,
                      child: preview(item),
                    ),
                    title: Text(evidence(item)),
                    subtitle: Text(
                      item['scope'] == 'general'
                          ? l.studio_general
                          : l.studio_unknown,
                    ),
                  ),
                TextButton.icon(
                  onPressed: () => ask({id: name}, pc),
                  icon: const Icon(Icons.auto_awesome),
                  label: Text(l.studio_ask),
                ),
                for (final m in pc.models.where(
                  (e) => e.canvas?.model == id || '#${e.id}' == id,
                ))
                  ListTile(title: Text(m.name), subtitle: Text(m.description)),
                Wrap(
                  children: [
                    for (final image
                        in ref
                            .watch(imageGenerationNotifierProvider)
                            .mergedPanelImages
                            .where(
                              (e) =>
                                  id.isNotEmpty &&
                                  e.computerReceipt?.canvas?.model == id,
                            ))
                      InkWell(
                        onTap: () {
                          ref
                              .read(generationPreviewSelectionProvider.notifier)
                              .select(image.id);
                          Navigator.pop(context);
                        },
                        child: Image.memory(
                          image.bytes,
                          width: 86,
                          height: 86,
                          cacheWidth: 172,
                        ),
                      ),
                  ],
                ),
              ],
            ),
        ],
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
