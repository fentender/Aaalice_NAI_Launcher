import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/autocomplete/fast_tag_service_provider.dart';
import '../../../core/autocomplete/tag_translation_lookup.dart';
import '../../widgets/prompt/prompt_translation_caption.dart';
import '../../widgets/prompt/prompt_translation_controller.dart';
import '../../prompt_assistant/providers/prompt_assistant_config_provider.dart';
import '../../prompt_assistant/services/prompt_assistant_service.dart';
import '../../providers/generation/studio_catalog.dart';
import '../../providers/generation/studio_selection.dart';
import '../../providers/tag_library_page_provider.dart';
import '../../../core/storage/secure_storage_service.dart';
import '../../../core/utils/localization_extension.dart';
import '../../../data/models/image/image_params.dart';
import '../../../data/models/fixed_tag/fixed_tag_usage_snapshot.dart';
import 'handlers/generation_action_handlers.dart';
import '../../providers/alias_resolver_service.dart';
import '../../providers/fixed_tags_provider.dart';
import '../../providers/generation/studio_draft.dart';
import '../../providers/image_generation_provider.dart';
import '../../providers/character_prompt_provider.dart';
import 'studio_button.dart';
import 'studio_translations.dart';
import '../../../core/agent/llm_types.dart';
import '../../agent_chat/providers/agent_chat_notifier.dart';
import '../../providers/generation/local_generation_controller.dart';
import '../../providers/generation/generated_image_metadata_provider.dart';
import '../../widgets/common/app_toast.dart';
import '../../widgets/character/add_to_library_dialog.dart';
import '../../widgets/common/save_as_preset_dialog.dart';
import '../../../data/models/gallery/nai_image_metadata.dart';
import '../../services/generation_history_storage_service.dart';
import '../../widgets/prompt/tag_editor_commands.dart';
import '../../widgets/prompt/tag_editor_session.dart';
import '../../widgets/prompt/tag_editor_view.dart';

part 'studio_detail.dart';
part 'studio_picker.dart';
part 'studio_check.dart';

class _PromptPreview {
  _PromptPreview(WidgetRef ref, ImageParams params) {
    final pc = ref.read(localGenerationProvider);
    if (pc.usesComputer) {
      final expanded = pc.canvasPrompts(params);
      positive = expanded.positive;
      negative = expanded.negative;
      return;
    }
    final p = ref
        .read(imageGenerationNotifierProvider.notifier)
        .previewPrompt(params);
    positive = p.prompt;
    negative = p.negativePrompt;
  }

  late final String positive;
  late final String negative;
  late final audit = PromptAudit(positive, negative);
}

Future<bool> confirmStudioPrompt(
  BuildContext context,
  WidgetRef ref,
  ImageParams params,
) async {
  if (!ref.read(studioReviewProvider).preflight) return true;
  final preview = _PromptPreview(ref, params);
  final fixed = ref.read(fixedTagsNotifierProvider);
  final l = context.l10n;
  final pc = ref.read(localGenerationProvider);
  final audit = preview.audit;
  final random = ref.read(randomPromptModeProvider);
  final characters = ref
      .read(characterPromptNotifierProvider)
      .characters
      .where((c) => c.enabled);
  String positions(String word, bool negative) {
    final side = negative ? l.prompt_negative : l.prompt_positive;
    final expanded = PromptAudit.terms(
      negative ? audit.negative : audit.positive,
    );
    final raw = negative ? params.negativePrompt : params.prompt;
    bool has(String text) => PromptAudit.terms(text).contains(word);
    final origins = [
      if (has(raw)) l.studio_raw,
      for (final item
          in (negative ? fixed.negativeEnabledEntries : fixed.enabledEntries))
        if (has(item.content)) '${l.promptToken_fixedTags} · ${item.name}',
      if (pc.usesComputer && !negative && pc.pinnedTerms.any(has)) l.studio_pin,
      if (pc.usesComputer && pc.includeCharacters)
        for (final c in characters)
          if (has(negative ? c.negativePrompt : c.prompt))
            '${l.studio_character} · ${c.name}',
    ];
    final indices = [
      for (final e in expanded.asMap().entries)
        if (e.value == word) '#${e.key + 1}',
    ];
    return '$side ${indices.join(", ")} · ${origins.isEmpty ? l.studio_expanded : origins.join(" / ")}';
  }

  final result = await showDialog<({bool proceed, String? updated})>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(l.studio_preflight),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            audit.conflicts.isEmpty
                ? '✓  ${l.studio_noConflict}'
                : '⚠  ${l.studio_conflicts}',
            style: TextStyle(
              color: audit.conflicts.isEmpty
                  ? Colors.greenAccent
                  : Colors.amber,
              fontWeight: FontWeight.bold,
            ),
          ),
          if (audit.conflicts.isNotEmpty) Text(l.studio_impact),
          for (final word in audit.conflicts) ...[
            const Divider(),
            Text(word, style: Theme.of(context).textTheme.titleMedium),
            Text(positions(word, false)),
            Text(positions(word, true)),
            if (PromptAudit.withoutTerm(params.negativePrompt, word)
                case final updated?)
              TextButton(
                onPressed: () => Navigator.pop(context, (
                  proceed: false,
                  updated: updated as String?,
                )),
                child: Text(l.studio_keepPositive),
              ),
          ],
          const Divider(),
          if (random) Text(l.studio_random),
          Text(
            l.prompt_positivePrompt,
            style: Theme.of(context).textTheme.titleSmall,
          ),
          SelectableText(
            audit.positive.isEmpty ? l.common_emptyValue : audit.positive,
          ),
          const SizedBox(height: 10),
          Text(
            l.prompt_negativePrompt,
            style: Theme.of(context).textTheme.titleSmall,
          ),
          SelectableText(
            audit.negative.isEmpty ? l.common_emptyValue : audit.negative,
          ),
          const SizedBox(height: 12),
          Text(l.studio_exact, style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.common_cancel),
        ),
        FilledButton(
          onPressed: () =>
              Navigator.pop(context, (proceed: true, updated: null as String?)),
          child: Text(l.common_continue),
        ),
      ],
    ),
  );
  if (!context.mounted || result == null) return false;
  if (result.updated case final value?) {
    ref
        .read(generationParamsNotifierProvider.notifier)
        .updateNegativePrompt(value);
    AppToast.info(context, l.studio_corrected);
  }
  return result.proceed;
}

const _gold = Color(0xffffd58c);
const _surface = Color(0xff222328);
const _muted = Color(0xffb3b3b9);
const _paper = Color(0xff131418);
const _icons = [
  Icons.face_outlined,
  Icons.checkroom,
  Icons.landscape_outlined,
  Icons.directions_walk,
  Icons.palette_outlined,
  Icons.crop_free,
  Icons.scatter_plot_outlined,
];

class StudioWork {
  StudioWork(this.image, this.metadata, this.record, this.draft);
  final GeneratedImage image;
  final NaiImageMetadata? metadata;
  final StudioDraft record, draft;
  bool get localEdit => image.computerReceipt?.canvas?.operation == 'inpaint';
  late final parent = localEdit ? image.computerReceipt?.origin : null;
  late final instruction = StudioDraft([
    for (final key in ['prompt', 'negative_prompt'])
      image.computerReceipt?.inputs[image
                  .computerReceipt
                  ?.canvas
                  ?.bindings[key]]
              as String? ??
          '',
  ]);
  String get model =>
      image.computerReceipt?.canvas?.name ?? metadata?.effectiveModel ?? '';
  static Future<StudioWork> load(WidgetRef ref, GeneratedImage image) async {
    final metadata = ref.read(generatedImageMetadataProvider(image).future);
    final history = ref
        .read(generationHistoryStorageServiceProvider)
        .readDraft(image.id);
    final data = await metadata;
    final record = StudioDraft.record(image, data);
    final encoded = await history;
    return StudioWork(
      image,
      data,
      record,
      encoded == null ? record : StudioDraft.decode(encoded),
    );
  }

  bool fixed(StudioWord w) {
    final data = metadata;
    if (data == null || w.field > 1) return false;
    final tags = w.field == 0
        ? [...data.fixedPrefixTags, ...data.fixedSuffixTags]
        : [...data.fixedNegativePrefixTags, ...data.fixedNegativeSuffixTags];
    return tags.expand(PromptAudit.terms).contains(w.normalized);
  }
}

class StudioEditor extends ConsumerStatefulWidget {
  const StudioEditor({
    super.key,
    required this.work,
    required this.openChat,
    this.checking = false,
    this.group,
    this.initial,
  });
  final StudioWork work;
  final VoidCallback openChat;
  final bool checking;
  final int? group;
  final StudioDraft? initial;
  @override
  ConsumerState<StudioEditor> createState() => _StudioEditorState();
}

class _StudioEditorState extends ConsumerState<StudioEditor> {
  late StudioDraft original = widget.initial ?? widget.work.draft;
  late StudioDraft doc = original;
  final choices = <String, int>{};
  final pendingRecent = <String>[];
  final instruction = TextEditingController();
  final scroll = ScrollController();
  int tab = 0, field = 0;
  bool saving = false;
  TagEditorSession? session;
  final focus = FocusNode();
  StudioWork get work => widget.work;
  bool get detail => widget.group != null;
  bool get checking => widget.checking;
  bool get dirty =>
      doc.encoded != original.encoded ||
      choices.isNotEmpty ||
      session != null && session!.controller.text != doc.fields[field];
  List<String> get groups => [
    ...context.l10n.studio_groups.split(','),
    context.l10n.studio_other,
  ];
  String scope(int index) => index < 2
      ? context.l10n.studio_whole
      : '${context.l10n.studio_character} ${index ~/ 2}';
  String side(int index) => index.isEven
      ? context.l10n.prompt_positive
      : context.l10n.prompt_negative;
  bool isProtected(StudioWord w) =>
      doc.locked(w) || work.fixed(w) || !w.span.complete;

  @override
  void dispose() {
    releaseEditor();
    instruction.dispose();
    scroll.dispose();
    focus.dispose();
    super.dispose();
  }

  void releaseEditor() {
    final s = session;
    if (s == null) return;
    s.controller.removeListener(changed);
    s.dispose();
    s.controller.dispose();
    session = null;
  }

  void changed() => setState(() {});
  void choose(String id, int choice) {
    setState(() {
      if (choices[id] == choice) {
        choices.remove(id);
      } else {
        choices[id] = choice;
      }
    });
  }

  bool update(StudioDraft? next) {
    if (next == null ||
        doc.words
            .where(work.fixed)
            .any(
              (w) =>
                  next.words.where((v) => v.key == w.key).length <
                  doc.words.where((v) => v.key == w.key).length,
            )) {
      AppToast.warning(context, context.l10n.studio_protected);
      return false;
    }
    setState(() => doc = next);
    return true;
  }

  bool flush() =>
      session == null ||
      update(doc.replaceField(field, session!.controller.text));

  void select(int mode, int index) {
    if (!flush()) return;
    releaseEditor();
    setState(() {
      field = index;
      tab = mode;
      if (mode != 0) {
        session = TagEditorSession(
          TextEditingController(text: doc.fields[field]),
        )..tagMode = mode == 1;
        session!.controller.addListener(changed);
      }
    });
  }

  Future<void> back(bool didPop, Object? result) async {
    if (didPop || saving) return;
    final l = context.l10n;
    final discard = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l.studio_discard),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l.common_cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l.common_confirm),
          ),
        ],
      ),
    );
    if (mounted && discard == true) Navigator.pop(context);
  }

  Future<void> save({bool generate = false}) async {
    if (!flush() || saving) return;
    if (checking && !resolve()) return;
    final l = context.l10n;
    final pc = ref.read(localGenerationProvider);
    final workflow = pc.versionWorkflow(work.image);
    final novel = doc.novelVersion(work.image, work.metadata);
    if (generate) {
      if (workflow == null && novel == null ||
          pc.hasJob ||
          pc.busy ||
          ref.read(imageGenerationNotifierProvider).isBusy) {
        AppToast.warning(context, l.studio_unavailable);
        return;
      }
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(l.studio_version),
          content: Text(
            [
              if (novel != null) ...[
                l.studio_cloudText,
                '${novel.model} · ${novel.width} × ${novel.height} · ${novel.steps} · ${novel.sampler}',
              ] else
                workflow!.name,
              for (final entry in doc.fields.asMap().entries)
                '${scope(entry.key)} · ${side(entry.key)}\n${entry.value.isEmpty ? l.common_emptyValue : entry.value}',
            ].join('\n\n'),
          ),
          scrollable: true,
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(l.common_cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(l.studio_version),
            ),
          ],
        ),
      );
      if (!mounted || proceed != true) return;
    }
    setState(() => saving = true);
    try {
      await ref
          .read(generationHistoryStorageServiceProvider)
          .saveDraft(work.image.id, doc.encoded);
      if (!mounted) return;
      if (detail && pendingRecent.isNotEmpty) {
        await resources.remember(pendingRecent);
        if (!mounted) return;
      }
      original = doc;
      if (detail) {
        Navigator.pop(context, doc);
        return;
      }
      if (generate) {
        if (novel != null) {
          await submitGenerationWithProtection(
            context,
            ref,
            artwork: (
              params: novel,
              fixed:
                  work.metadata!.fixedTagUsageSnapshot ??
                  const FixedTagUsageSnapshot(),
              onSubmitted: () => Navigator.pop(context),
            ),
          );
          return;
        }
        if (pc.busy ||
            pc.hasJob ||
            pc.versionWorkflow(work.image) != workflow) {
          AppToast.warning(context, l.studio_unavailable);
          return;
        }
        unawaited(pc.generateVersion(work.image, doc, workflow!));
      }
      Navigator.pop(context);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> ask(String goal) async {
    if (!flush()) return;
    final chat = ref.read(agentChatNotifierProvider.notifier);
    await chat.ensureInitialized();
    if (!mounted) return;
    final l = context.l10n;
    final state = ref.read(agentChatNotifierProvider);
    if (!state.routeReady) {
      AppToast.info(context, l.studio_localOnly);
      return;
    }
    if (state.composerText.isNotEmpty) {
      AppToast.warning(context, l.studio_composer);
      return;
    }
    chat.setComposerText(
      ref
          .read(studioReviewProvider)
          .request(
            work.image.id,
            work.model,
            doc,
            goal,
            group: widget.group,
            partial: StudioDraft.partial(work.image),
            recorded: work.record.words.map((w) => w.key).toSet(),
            fixed: doc.words.where(work.fixed).map((w) => w.key).toSet(),
          ),
    );
    instruction.clear();
    widget.openChat();
  }

  StudioAdvice get advice => ref
      .read(studioReviewProvider)
      .read(
        work.image.id,
        work.model,
        doc,
        ref
            .read(agentChatNotifierProvider)
            .messages
            .whereType<AssistantMessage>()
            .map((m) => m.text),
      );

  Future<void> openGroup(int i) async {
    final next = await Navigator.push<StudioDraft>(
      context,
      MaterialPageRoute(
        builder: (_) => StudioEditor(
          work: work,
          initial: doc,
          group: i,
          openChat: widget.openChat,
        ),
      ),
    );
    if (mounted && next != null) {
      setState(() {
        original = next;
        doc = next;
      });
    }
  }

  void record() {
    final l = context.l10n;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _surface,
      useSafeArea: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.all(22),
          children: [
            Text(
              l.studio_record,
              style: const TextStyle(fontSize: 19, color: _gold),
            ),
            Text('${work.model} · ${work.image.width} × ${work.image.height}'),
            if (StudioDraft.partial(work.image)) Text(l.studio_partial),
            if (work.parent case final parent?) ...[
              const SizedBox(height: 16),
              Text(l.studio_parent, style: const TextStyle(color: _gold)),
              SelectableText('${side(0)} · ${parent.positive}'),
              if (parent.negative.isNotEmpty)
                SelectableText('${side(1)} · ${parent.negative}'),
            ],
            if (work.localEdit)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Text(
                  l.studio_patch,
                  style: const TextStyle(color: _gold),
                ),
              ),
            for (final e
                in (work.localEdit ? work.instruction : work.record).fields
                    .asMap()
                    .entries) ...[
              const SizedBox(height: 14),
              Text(
                work.localEdit
                    ? side(e.key)
                    : '${scope(e.key)} · ${side(e.key)}',
                style: const TextStyle(color: _muted),
              ),
              SelectableText(e.value.isEmpty ? l.studio_missing : e.value),
            ],
            if (work.metadata case final meta?)
              TextButton(
                onPressed: () => SaveAsPresetDialog.show(ctx, metadata: meta),
                child: Text(
                  work.localEdit ? l.studio_localPreset : l.detail_savePreset,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget hero(double height) => SizedBox(
    height: height,
    width: double.infinity,
    child: Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(
          color: const Color(0xff0d0e11),
          child: Image.memory(work.image.bytes, fit: BoxFit.contain),
        ),
        Positioned(
          left: 12,
          bottom: 9,
          child: Container(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.sizeOf(context).width - 36,
            ),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: .67),
              borderRadius: BorderRadius.circular(10),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            child: Text(
              '${work.model.isEmpty ? context.l10n.studio_unknown : work.model}  ·  ${work.image.width} × ${work.image.height}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11, color: Colors.white70),
            ),
          ),
        ),
      ],
    ),
  );

  Widget assistant() {
    final l = context.l10n;
    return Padding(
      key: const ValueKey('studio-instruction'),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
      child: TextField(
        controller: instruction,
        textInputAction: TextInputAction.send,
        onSubmitted: (s) => ask(s.isEmpty ? l.studio_reviewOnly : s),
        decoration: InputDecoration(
          isDense: true,
          filled: true,
          fillColor: _surface,
          hintText: l.studio_assistant,
          prefixIcon: const Icon(Icons.auto_awesome, color: _gold, size: 19),
          suffixIcon: IconButton(
            tooltip: l.studio_confirm,
            onPressed: () => ask(
              instruction.text.isEmpty ? l.studio_reviewOnly : instruction.text,
            ),
            icon: const Icon(Icons.arrow_upward, color: _gold),
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(24),
            borderSide: BorderSide.none,
          ),
        ),
      ),
    );
  }

  Widget segments(
    List<String> labels,
    int active,
    ValueChanged<int> onSelect,
  ) => Container(
    margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
    padding: const EdgeInsets.all(3),
    decoration: BoxDecoration(
      color: _surface,
      borderRadius: BorderRadius.circular(13),
    ),
    child: Row(
      children: [
        for (final e in labels.asMap().entries)
          Expanded(
            child: InkWell(
              onTap: () => onSelect(e.key),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 8),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: active == e.key ? const Color(0xff51402c) : null,
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Text(
                  e.value,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: active == e.key ? _gold : _muted,
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );

  Widget scopePicker() => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.symmetric(horizontal: 12),
    child: Row(
      children: [
        for (int i = 0; i < doc.fields.length; i += 2)
          TextButton(
            onPressed: () => select(tab, i + field % 2),
            child: Text(
              scope(i),
              style: TextStyle(color: i ~/ 2 == field ~/ 2 ? _gold : _muted),
            ),
          ),
      ],
    ),
  );

  Widget overview(bool keyboard) {
    final l = context.l10n;
    final ai = advice;
    return Column(
      children: [
        if (!keyboard || tab == 0)
          segments(l.studio_tabs.split(','), tab, (v) => select(v, field)),
        if (tab == 0)
          Expanded(
            child: ListView(
              controller: scroll,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                Row(
                  children: [
                    Text(
                      l.studio_elements,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 16,
                      ),
                    ),
                    const Spacer(),
                    TextButton.icon(
                      onPressed: () => ai.categories.isEmpty
                          ? ask(l.studio_auto)
                          : update(doc.classify(ai.categories)),
                      icon: const Icon(Icons.auto_awesome, size: 16),
                      label: Text(
                        ai.categories.isEmpty
                            ? l.studio_auto
                            : l.studio_applyAI,
                      ),
                    ),
                  ],
                ),
                for (final index in [
                  for (final hasWords in [true, false])
                    for (int i = 0; i < groups.length; i++)
                      if (doc.words.any((w) => doc.group(w) == i) == hasWords)
                        i,
                ])
                  groupRow(index),
                const SizedBox(height: 18),
              ],
            ),
          )
        else ...[
          if (doc.fields.length > 2) scopePicker(),
          segments(
            [side(0), side(1)],
            field % 2,
            (v) => select(tab, field - field % 2 + v),
          ),
          Expanded(
            key: const ValueKey('studio-raw-or-tags'),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: tab == 1
                  ? TagEditorView(
                      session: session!,
                      key: ObjectKey(session),
                      surfaceColor: _surface,
                    )
                  : TextField(
                      key: ObjectKey(session),
                      controller: session!.controller,
                      focusNode: focus,
                      maxLines: null,
                      expands: true,
                      textAlignVertical: TextAlignVertical.top,
                      decoration: InputDecoration(
                        hintText: side(field),
                        filled: true,
                        fillColor: _surface,
                        border: InputBorder.none,
                      ),
                    ),
            ),
          ),
        ],
      ],
    );
  }

  Widget suggestion(StudioWord word, String replacement) => Row(
    children: [
      Expanded(child: StudioTagLabel(word.span.raw, label: word.label)),
      const Padding(
        padding: EdgeInsets.symmetric(horizontal: 6),
        child: Icon(Icons.arrow_forward, size: 16, color: _gold),
      ),
      Expanded(child: StudioTagLabel(replacement, label: replacement)),
    ],
  );

  Widget groupRow(int index) {
    final words = doc.words.where((w) => doc.group(w) == index);
    return InkWell(
      onTap: () => openGroup(index),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 13),
        decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: Colors.white10)),
        ),
        child: Row(
          children: [
            Icon(_icons[index], color: _gold, size: 21),
            const SizedBox(width: 12),
            Text(
              groups[index],
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Row(
                children: [
                  for (final w in words.take(2))
                    Flexible(
                      child: Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: StudioTagLabel(
                          w.span.raw,
                          label: w.label,
                          compact: true,
                          style: const TextStyle(color: _muted, fontSize: 13),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (words.any(isProtected))
              const Icon(Icons.lock_outline, size: 15, color: _gold),
            if (words.isNotEmpty)
              Text(
                '  ${words.length} ',
                style: const TextStyle(fontSize: 12, color: _gold),
              ),
            Icon(
              words.isNotEmpty ? Icons.chevron_right : Icons.add,
              color: _muted,
              size: 18,
            ),
          ],
        ),
      ),
    );
  }

  Widget actions() {
    final l = context.l10n;
    final pc = ref.watch(localGenerationProvider);
    final generating = ref.watch(
      imageGenerationNotifierProvider.select((s) => s.isBusy),
    );
    final ready =
        (pc.versionWorkflow(work.image) != null ||
            doc.novelVersion(work.image, work.metadata) != null) &&
        !pc.hasJob &&
        !pc.busy &&
        !generating;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!checking && !detail && !ready)
            Text(
              l.studio_unavailable,
              style: const TextStyle(fontSize: 12, color: _muted),
            ),
          if (detail && dirty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                l.studio_draftOnly,
                style: const TextStyle(fontSize: 11, color: _muted),
              ),
            ),
          Row(
            children: [
              if (!checking && !detail) ...[
                Expanded(
                  child: TextButton(
                    onPressed: saving || !dirty ? null : () => save(),
                    child: Text(l.studio_save),
                  ),
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                flex: checking || detail ? 1 : 2,
                child: StudioButton(
                  finish: checking || detail
                      ? StudioFinish.soft
                      : StudioFinish.gold,
                  onPressed: saving || (checking || detail ? !dirty : !ready)
                      ? null
                      : () => save(generate: !checking && !detail),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        checking || detail ? Icons.check : Icons.auto_fix_high,
                      ),
                      const SizedBox(width: 7),
                      Flexible(
                        child: Text(
                          checking
                              ? l.studio_resolve
                              : detail
                              ? l.studio_update
                              : l.studio_version,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(agentChatNotifierProvider.select((v) => v.messages));
    final l = context.l10n;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    return PopScope(
      canPop: !dirty && !saving,
      onPopInvokedWithResult: back,
      child: Theme(
        data: Theme.of(context).copyWith(
          snackBarTheme: const SnackBarThemeData(
            backgroundColor: _surface,
            contentTextStyle: TextStyle(color: Colors.white),
            actionTextColor: _gold,
          ),
          colorScheme: const ColorScheme.dark(
            primary: _gold,
            onPrimary: Colors.black,
            surface: _surface,
          ),
          scaffoldBackgroundColor: _paper,
        ),
        child: ScaffoldMessenger(
          child: Scaffold(
            bottomNavigationBar: keyboard
                ? null
                : SafeArea(top: false, child: actions()),
            appBar: AppBar(
              backgroundColor: _paper,
              centerTitle: true,
              foregroundColor: Colors.white,
              leading: BackButton(onPressed: () => Navigator.maybePop(context)),
              title: Text(
                checking
                    ? l.studio_check
                    : detail
                    ? groups[widget.group!]
                    : l.studio_work,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
              actions: [
                IconButton(
                  tooltip: l.studio_record,
                  onPressed: record,
                  icon: const Icon(Icons.info_outline, color: _muted),
                ),
              ],
            ),
            body: SafeArea(
              top: false,
              child: LayoutBuilder(
                builder: (context, box) => Column(
                  children: [
                    if (!keyboard && box.maxHeight > 360) ...[
                      hero(
                        box.maxHeight *
                            (checking
                                ? 0.18
                                : tab == 0
                                ? 0.34
                                : 0.26),
                      ),
                      if (work.localEdit ||
                          work.record.fields.every((s) => s.trim().isEmpty))
                        Padding(
                          padding: const EdgeInsets.only(top: 5),
                          child: Text(
                            StudioDraft.partial(work.image)
                                ? l.studio_partial
                                : work.localEdit
                                ? l.studio_inherited
                                : l.studio_missing,
                            style: const TextStyle(fontSize: 12, color: _gold),
                          ),
                        ),
                    ],
                    if (!checking && tab == 0) assistant(),
                    Expanded(
                      key: const ValueKey('studio-work-body'),
                      child: StudioTranslations(
                        labels: checking || tab == 0
                            ? [
                                ...doc.words.map((w) => w.label),
                                ...advice.edits.values,
                              ]
                            : const [],
                        child: checking
                            ? checkPanel()
                            : detail
                            ? detailPanel()
                            : overview(keyboard),
                      ),
                    ),
                    if (keyboard && tab != 0) actions(),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Future<String?> searchStudioLibrary(BuildContext context, WidgetRef ref) =>
    showSearch<String>(
      context: context,
      delegate: _LibrarySearch(ref.read(aliasResolverServiceProvider.notifier)),
    );

class _LibrarySearch extends SearchDelegate<String> {
  _LibrarySearch(this.aliases);
  final AliasResolverService aliases;
  @override
  Widget buildLeading(BuildContext context) =>
      BackButton(onPressed: () => Navigator.pop(context));
  @override
  List<Widget> buildActions(BuildContext context) => [
    IconButton(onPressed: () => query = '', icon: const Icon(Icons.clear)),
  ];
  @override
  Widget buildSuggestions(BuildContext context) =>
      query.trim().isEmpty ? const SizedBox.shrink() : buildResults(context);
  @override
  Widget buildResults(BuildContext context) => ListView(
    children: [
      for (final entry in aliases.searchEntries(query))
        ListTile(
          title: Text(entry.name),
          subtitle: Text(
            entry.content,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: () => close(context, entry.content),
        ),
    ],
  );
}
