import 'dart:async';
import 'dart:math' show max;
import 'package:flutter/foundation.dart' show listEquals;
import '../../../creation/application/image_workflow_controller.dart';
import '../../../creation/agent_chat/services/canvas_command.dart';
import 'package:flutter/services.dart';
import '../../creation_store.dart';
import '../../../../design_system/layouts/adaptive_layout.dart';
import '../../../../app/composition/creation_feedback.dart';
import 'reference_images.dart';
import '../../../../infrastructure/platform/platform_capabilities.dart';
import 'condition_editor.dart';
import '../../../../infrastructure/gateway/local_composition.dart';
import '../../../../core/utils/decoded_image_size.dart';
import '../../../../core/utils/app_logger.dart';
import 'studio_inpaint.dart';
import 'image_operation.dart';
import 'version_browser.dart';
import 'package:flutter/material.dart';
import '../../../../design_system/collection_controls.dart';
import '../../../../design_system/components/themed_button.dart';
import '../../../../design_system/layouts/adaptive_presenter.dart';
import '../../../../design_system/page_top_bar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../library/presentation/generation_save_service.dart';
import '../../../prompt/autocomplete/fast_tag_service_provider.dart';
import '../../../prompt/autocomplete/completion_models.dart';
import '../../../prompt/autocomplete/tag_translation_lookup.dart';
import '../../../prompt/prompt_assistant/services/prompt_assistant_service.dart';
import '../../../prompt/widgets/prompt/prompt_translation_caption.dart';
import '../../../prompt/widgets/prompt/prompt_translation_controller.dart';
import '../../../prompt/application/studio_library.dart';
import '../../../prompt/data/models/prompt/random_category.dart';
import '../../../prompt/data/models/prompt/random_tag_group.dart';
import '../../../prompt/data/models/prompt/weighted_tag.dart';
import '../../../prompt/data/models/prompt/random_preset.dart';
import '../../../prompt/utils/prompt_edit_document.dart';
import '../../../prompt/providers/random_preset_provider.dart';
import '../../../prompt/screens/generation/widgets/prompt_input_controller.dart';
import '../../../prompt/screens/dictionary/prompt_dictionary_sources.dart';
import '../../../prompt/widgets/prompt/random_manager/random_config_l10n.dart';
import '../../../prompt/widgets/autocomplete/autocomplete_wrapper.dart';
import '../../../prompt/widgets/autocomplete/autocomplete_overlay_handle.dart';
import '../../../prompt/widgets/prompt/nai_syntax_controller.dart';
import '../../../prompt/domain/studio_taxonomy.dart';
import 'studio_labels.dart';
import '../../../prompt/application/studio_catalog.dart';
import '../../../prompt/domain/studio_selection.dart';
import '../../../prompt/providers/tag_library_page_provider.dart';
import '../../../prompt/schemes/prompt_scheme_sheet.dart';
import '../../../prompt/schemes/prompt_scheme_source.dart';
import '../../../library/data/models/gallery/nai_image_metadata.dart';
import '../../../../infrastructure/storage/secure_storage_service.dart';
import '../../../../design_system/theme/core/input_surface_style.dart';
import '../../../../design_system/theme/core/layered_surface_style.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../creation/presentation/condition_feedback.dart';
import '../../../../shared/utils/single_line_text_width.dart';
import '../../../generation/data/models/image/image_params.dart';
import '../../artwork_repository.dart';
import '../../artwork_generation.dart';
import '../../../generation/application/generation_plan.dart';
import '../../../creation/agent_chat/services/generation_target.dart';
import '../../../queue/application/generation_dispatch.dart';
import '../../../queue/providers/queue_execution_provider.dart';
import '../../../queue/widgets/queue/generation_progress.dart';
import '../../../queue/widgets/queue/queue_management_page.dart';
import '../../../queue/widgets/queue/enqueue_result_toast.dart';
import '../../../prompt/providers/alias_resolver_service.dart';
import '../../../prompt/providers/fixed_tags_provider.dart';
import '../../../prompt/providers/prompt_token_counter_provider.dart';
import '../../../prompt/widgets/prompt/prompt_token_count_bar.dart';
import '../../../creation/application/canvas_prompt_state.dart';
import '../../../creation/application/model_edit_locks.dart';
import '../../../prompt/domain/studio_draft.dart';
import '../../../library/utils/recorded_studio_draft.dart';
import '../../../generation/providers/image_generation_provider.dart';
import 'studio_button.dart';
import '../../../agent/agent_chat/widgets/workspace_assistant.dart';
import '../../../agent/agent_chat/widgets/agent_chat_entry_button.dart';
import 'studio_translations.dart';
import '../../../model_catalog/model_selection.dart';
import '../../../model_catalog/model_recommendations.dart';
import '../../../model_catalog/workflow_definition.dart';
import '../../../model_catalog/screens/model_candidates.dart';
import '../../../model_catalog/screens/model_showroom.dart';
import '../../../agent/agent_chat/providers/agent_chat_notifier.dart';
import '../../../generation/providers/generation/local_generation_controller.dart';
import '../../../creation/domain/creation_parameters.dart';
import '../../../creation/presentation/generation_summary.dart';
import '../../../creation/presentation/generation_action_button.dart';
import '../../../generation/screens/generation/widgets/creation_controls.dart';
import '../../../generation/screens/generation/widgets/creation_action_row.dart';
import '../../../generation/screens/generation/widgets/local_generation_panel.dart';
import '../../../generation/screens/generation/widgets/parameter_menu.dart';
import '../../../creation/agent_chat/services/creation_command.dart';
import '../../../agent/agent_chat/widgets/creation_status.dart';
import '../../../../design_system/feedback/app_toast.dart';
import '../../../prompt/widgets/prompt/add_to_library_dialog.dart';
import 'studio_canvas_task_status.dart';
import 'studio_canvas_modes.dart';
import 'studio_dock.dart' show CanvasImageButtons;
import '../../../../design_system/layouts/window_size_class.dart';
import '../../../../design_system/components/themed_slider.dart';
import 'artwork_viewport.dart';
import '../../../prompt/widgets/prompt/prompt_weight_editing.dart';
import '../../../prompt/widgets/prompt/tag_editor_commands.dart';
import '../../../prompt/widgets/prompt/tag_editor_session.dart';
import '../../../prompt/domain/studio_presets.dart';
import 'studio_presets.dart';
import 'studio_icons.dart';
import '../../../agent/agent/agent_types.dart';
import '../../../agent/agent_chat/services/defined_agent_tool.dart';
import '../../../agent/agent_chat/services/toolbox_json.dart';

part 'studio_panel.dart';
part 'studio_canvas.dart';
part 'studio_agent.dart';

part 'studio_detail.dart';
part 'studio_picker.dart';
part 'studio_check.dart';
part 'studio_parameters.dart';

class _PromptPreview {
  _PromptPreview(WidgetRef ref, ImageParams params) {
    final expanded = ref
        .read(canvasPromptProvider.notifier)
        .expandedForGeneration(params);
    positive = expanded.positive;
    negative = expanded.negative;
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
      if (!negative && pc.canvas.pinnedTerms.any(has)) l.studio_pin,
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
                  ? Theme.of(context).colorScheme.primary
                  : Theme.of(context).colorScheme.tertiary,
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

const _gold = Color(0xffffda97);
const _surface = Color(0xff222328);
const _muted = Color(0xffb3b3b9);
const _paper = Color(0xff191a1e);

enum _EditAction {
  record,
  display,
  versions,
  reference,
  removeReference,
  mask,
  removeMask,
  discard,
}

class StudioEditor extends ConsumerStatefulWidget {
  const StudioEditor({
    super.key,
    required this.work,
    required VoidCallback openChat,
    this.checking = false,
    this.group,
    this.initial,
    this.reviewResult,
    this.promptOnly = false,
  }) : _openChat = openChat,
       canvas = null,
       presetSource = null,
       allowedSide = null,
       initialField = 0;
  const StudioEditor.canvas({
    super.key,
    required VoidCallback openChat,
    required this.canvas,
  }) : _openChat = openChat,
       work = null,
       checking = false,
       group = null,
       initial = null,
       reviewResult = null,
       presetSource = null,
       allowedSide = null,
       initialField = 0,
       promptOnly = true;

  const StudioEditor.preset({
    super.key,
    required PresetContext source,
    required StudioDraft this.initial,
    this.allowedSide,
    this.group,
    this.initialField = 0,
  }) : presetSource = source,
       canvas = null,
       work = null,
       _openChat = null,
       checking = false,
       reviewResult = null,
       promptOnly = true;

  final CanvasPrompts? canvas;
  final StudioWork? work;
  final VoidCallback? _openChat;
  VoidCallback get openChat => _openChat!;
  final bool checking;
  final int? group;
  final StudioDraft? initial;
  final StudioAdvice? reviewResult;
  final bool promptOnly;
  final PresetContext? presetSource;
  final int? allowedSide;
  final int initialField;
  @override
  ConsumerState<StudioEditor> createState() => _StudioEditorState();
}

class _StudioEditorState extends ConsumerState<StudioEditor> {
  late StudioWork? _work = widget.work;
  StudioWork get work => _work!;
  bool get isPreset => widget.presetSource != null;
  bool get isCanvas => _work == null && !isPreset;
  String get reviewTarget => _work?.image.id ?? newImageTarget;
  String get reviewModel => modelKey ?? _work?.model ?? '';
  final canvasState = _CanvasPromptState();
  late final artworkDraft = ArtworkEditingDraft(
    widget.initial ?? _work?.draft,
    _work?.progress,
    recorded: _work?.recordedConditions ?? const LocalConditions(),
  );
  StudioDraft get original => artworkDraft.original;
  set original(StudioDraft value) => artworkDraft.original = value;
  StudioDraft get doc => artworkDraft.doc;
  set doc(StudioDraft value) => artworkDraft.doc = value;
  List<Uint8List> get references => artworkDraft.references;
  set references(List<Uint8List> value) => artworkDraft.references = value;
  LocalConditions get conditions => artworkDraft.conditions;
  set conditions(LocalConditions value) => artworkDraft.conditions = value;
  LocalOperationVersion? get operationVersion => artworkDraft.operationVersion;
  set operationVersion(LocalOperationVersion? value) =>
      artworkDraft.operationVersion = value;
  Uint8List? get mask => artworkDraft.mask;
  set mask(Uint8List? value) => artworkDraft.mask = value;
  bool get strictMask => artworkDraft.strictMask;
  set strictMask(bool value) => artworkDraft.strictMask = value;
  Map<String, Map> get parameterEdits => artworkDraft.parameterEdits;
  set parameterEdits(Map<String, Map> value) =>
      artworkDraft.parameterEdits = value;
  ModelBinding? get binding => artworkDraft.binding;
  set binding(ModelBinding? value) => artworkDraft.binding = value;
  int commandId = 0;
  VoidCallback? _releaseArtworkChat;
  int libraryRequest = 0;
  bool expanded = false, multi = false;
  bool loadingLibrary = false, libraryFailed = false;
  final selectedWords = <String>{};
  StudioWord? editingWord;
  final _editingAnchor = GlobalKey();
  double? _wordEditViewport;
  StudioDraft? beforeRandom, afterRandom;
  StudioLibrary? get library => doc.library as StudioLibrary?;
  String? get modelId {
    if (isPreset) return widget.presetSource!.model;
    if (isCanvas) return ref.read(generationParamsNotifierProvider).model;
    return binding?.model ?? work.metadata?.importableModel;
  }

  int checkTab = 0;
  final _panelKey = GlobalKey();
  final _studioScaffoldKey = GlobalKey<ScaffoldState>();
  BuildContext get panelContext => _panelKey.currentContext!;
  String? get modelKey {
    if (isCanvas) {
      final pc = ref.read(localGenerationProvider);
      final params = ref.read(generationParamsNotifierProvider);
      final operation = pc.canvas.canvasOperation(
        ref.read(imageWorkflowControllerProvider),
        params,
      );
      final model = pc.canvas.canvasDraft(operation)?.model;
      return studioModel(model?.canvas?.model, workflow: model?.id);
    }
    final v = work.version(
      doc,
      ref.read(localGenerationProvider),
      candidate: binding,
    );
    if (v.workflow case final local?) {
      return studioModel(local.canvas?.model, workflow: local.id);
    }
    return studioModel(work.metadata?.importableModel);
  }

  List<StudioPreset> get allPresets => ref
      .read(studioShelfProvider)
      .available(ref.read(fixedTagsNotifierProvider).entries);
  void refresh(void Function() change) => setState(change);
  String? commandStatus;
  ModelCandidates? candidates;
  void refreshParameters(void Function() change) => setState(change);
  Timer? pendingSave;
  Future<bool>? writing;
  Future<bool>? modelBindingWrite;
  bool failed = false;
  CreationEdit get edit => artworkDraft.edit;
  set edit(CreationEdit value) => artworkDraft.edit = value;
  bool get mainEditor => !isPreset && !checking && !detail;
  bool _agentMode = false;
  bool get _useCanvasModes =>
      mainEditor &&
      !isCanvas &&
      !widget.promptOnly &&
      (_agentMode ||
          PlatformCapabilities.current.isMobile ||
          !AdaptiveWindowMetrics.of(context).sizeClass.isExpandedOrWider);
  AppLifecycleListener? lifecycle;
  bool get moved {
    final saved = _work?.progress;
    return mainEditor &&
        saved != null &&
        (tab != saved.tab || field != saved.field % 2);
  }

  @override
  void initState() {
    super.initState();
    if (isPreset) {
      field = widget.allowedSide ?? widget.initialField;
      expanded = true;
      unawaited(loadLibrary(doc.libraryId));
      return;
    }
    if (widget.canvas != null) {
      expanded = true;
      return;
    }
    if (mainEditor) {
      doc = original = doc.reconcile(allPresets, modelKey);
    }
    if (widget.promptOnly) {
      expanded = true;
      unawaited(loadLibrary(doc.libraryId));
      return;
    }
    if (mainEditor) {
      versionsStore.addListener(receivedVersion);
      lifecycle = AppLifecycleListener(
        onInactive: () {
          if (!saving && (dirty || moved) && flush()) unawaited(persist());
        },
      );
    }
    if (mainEditor && work.progress != null) {
      final progress = work.progress!;
      // 旧草稿可能停在角色字段。仅恢复正负方向，角色内容仍由草稿持有。
      field = progress.field % 2;
      tab = progress.tab == 2 ? 2 : 0;
      expanded = progress.tab != 0;
      attachEditor();
    }
    if (mainEditor && (expanded || doc.libraryId != null)) {
      unawaited(loadLibrary(doc.libraryId));
    }
  }

  void attachEditor() {
    if (tab != 2) return;
    final shared = canvasInput;
    final text = doc.fields[field];
    final NaiSyntaxController controller;
    if (shared == null) {
      controller = NaiSyntaxController(text: text);
    } else if (field == 0) {
      shared.syncPrompt(text);
      controller = shared.promptController;
    } else {
      shared.syncNegativePrompt(text);
      controller = shared.negativeController;
    }
    session = TagEditorSession(controller);
    session!.controller.addListener(changed);
  }

  final choices = <String, int>{};
  final pendingRecent = <String>[];
  final instruction = TextEditingController();
  final _versionDrafts = <String, TextEditingValue>{};
  final scroll = ScrollController();
  int tab = 0, field = 0;
  bool saving = false;
  GenerationTask? versionTask;
  (String, String?, int)? _quantity;
  int? _countFor(ArtworkVersion version) =>
      _quantity?.$1 == version.work.image.id &&
          _quantity?.$2 == version.modelId &&
          version.parameters?.locks.contains('batch_size') == false
      ? _quantity?.$3
      : null;
  String? failedVersionId;
  bool generatingVersion = false;
  TagEditorSession? session;
  // 生成页复用页面持有的输入状态，作品由编辑器持有。
  PromptInputController? get canvasInput => widget.canvas?.input;
  final _localFocus = FocusNode();
  FocusNode get focus {
    final shared = canvasInput;
    if (shared == null) return _localFocus;
    return field == 0 ? shared.promptFocusNode : shared.negativeFocusNode;
  }

  final completions = AutocompleteOverlayHandle();
  bool get detail => widget.group != null;
  bool get checking => widget.checking;
  bool get dirty =>
      binding != work.progress?.binding ||
      operationVersion != work.progress?.operationVersion ||
      parameterEdits != (work.progress?.parameters ?? const <String, Map>{}) ||
      doc.encoded != original.encoded ||
      references != (work.progress?.references ?? const <Uint8List>[]) ||
      conditions != work.conditions ||
      mask != work.progress?.mask ||
      choices.isNotEmpty ||
      session != null && session!.controller.text != doc.fields[field];
  String groupName(int id) {
    final l = context.l10n;
    if (library == null) {
      return StudioCategory.byId[id] == null
          ? l.studio_else
          : l.groupName(StudioCategory.byId[id]!);
    }
    final group = library!.groups.elementAtOrNull(id);
    if (group == null) return l.studio_else;
    return group.category == null
        ? group.name
        : l.randomCategoryName(group.category!);
  }

  String scope(int index) => index < 2
      ? context.l10n.studio_whole
      : '${context.l10n.studio_character} ${index ~/ 2}';
  String side(int index) => index.isEven
      ? context.l10n.studio_positive
      : context.l10n.studio_negative;
  bool fixed(StudioWord word) {
    if (isPreset) return false;
    if (isCanvas) return canvasTerms(word.field).contains(word.normalized);
    return work.fixed(word);
  }

  bool isProtected(StudioWord w) =>
      doc.locked(w) || fixed(w) || !w.span.complete;

  @override
  void dispose() {
    _releaseArtworkChat?.call();
    if (lifecycle != null) versionsStore.removeListener(receivedVersion);
    lifecycle?.dispose();
    pendingSave?.cancel();
    releaseEditor();
    instruction.dispose();
    scroll.dispose();
    completions.dispose();
    _localFocus.dispose();
    super.dispose();
  }

  void releaseEditor() {
    final s = session;
    if (s == null) return;
    s.controller.removeListener(changed);
    s.dispose();
    if (canvasInput == null) s.controller.dispose();
    session = null;
  }

  void changed() {
    setState(() {});
    if (widget.canvas != null) {
      final value = session!.controller.value;
      if (value.composing.isCollapsed && value.text != doc.fields[field]) {
        flush();
      }
      return;
    }
    if (session!.controller.value.composing.isCollapsed) {
      scheduleSave();
    } else {
      pendingSave?.cancel();
    }
  }

  void scheduleSave() {
    if (!mainEditor || widget.promptOnly) return;
    pendingSave?.cancel();
    pendingSave = Timer(const Duration(milliseconds: 220), () {
      if (mounted && !saving && flush()) unawaited(persist());
    });
  }

  ({int tab, int field}) get draftPosition => (
    tab: mainEditor ? tab : work.progress?.tab ?? 0,
    field: mainEditor ? field : work.progress?.field ?? 0,
  );

  Future<bool> persist({bool confirm = false}) async {
    if (widget.promptOnly || isCanvas) return true;
    pendingSave?.cancel();
    while (writing != null) {
      final ok = await writing!;
      if (!mounted || !ok) return false;
    }
    final positionOnly = !dirty && !confirm && !failed;
    if (positionOnly && !moved) return true;
    final snapshot = doc;
    final target = work;
    final progress = artworkDraft.progress(draftPosition);
    final repository = ref.read(artworkRepositoryProvider);
    final operation = saveCreation(
      context,
      () => positionOnly
          ? repository.rememberPosition(target, progress)
          : repository.save(target, progress, edit),
      inline: mainEditor,
    );
    writing = operation;
    final ok = await operation;
    writing = null;
    if (mounted) {
      if (!ok) completions.dismiss();
      setState(() {
        failed = !ok;
        if (ok) original = snapshot;
      });
    }
    return ok;
  }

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
            .where(fixed)
            .any(
              (w) =>
                  next.words.where((v) => v.key == w.key).length <
                  doc.words.where((v) => v.key == w.key).length,
            )) {
      AppToast.warning(context, context.l10n.studio_protected);
      return false;
    }
    if (next.encoded != doc.encoded) {
      setState(() {
        editingWord = null;
        doc = next;
        if (session != null && session!.controller.text != doc.fields[field]) {
          session!.controller.text = doc.fields[field];
        }
        selectedWords.clear();
        edit = CreationEdit.prompt;
      });
      if (widget.canvas != null && !writeCanvas()) return false;
      scheduleSave();
    }
    return true;
  }

  bool flush() =>
      session == null ||
      update(doc.replaceField(field, session!.controller.text));

  void select(int mode, int index) {
    if (!flush()) return;
    releaseEditor();
    setState(() {
      editingWord = null;
      field = index;
      tab = mode;
      multi = false;
      selectedWords.clear();
      attachEditor();
    });
    widget.canvas?.input.setNegativeMode(index.isOdd);
    if (moved || writing != null) scheduleSave();
  }

  Future<void> back(bool didPop, Object? result) async {
    if (didPop) return;
    final scaffold = _studioScaffoldKey.currentState;
    if (scaffold?.isDrawerOpen == true) {
      scaffold!.closeDrawer();
      return;
    }
    if (saving) return;
    // 编辑器拦截系统返回时，先让当前路由的参数菜单收起。
    if (ModalRoute.of(context)!.willHandlePopInternally) {
      Navigator.pop(context);
      return;
    }
    if (_agentMode) {
      if (MediaQuery.viewInsetsOf(context).bottom > 0) {
        FocusScope.of(context).unfocus();
        return;
      }
      _closeArtworkChat();
      return;
    }
    if (editingWord != null) {
      cancelWordEdit();
      return;
    }
    if (mainEditor && expanded) {
      expandEditor(false);
      return;
    }
    if (!mainEditor) {
      Navigator.pop(context);
      return;
    }
    if (!flush()) return;
    setState(() => saving = true);
    final ok = await persist();
    if (!mounted) return;
    if (ok) {
      Navigator.pop(context);
    } else {
      setState(() => saving = false);
    }
  }

  Future<void> versions() async {
    if (!flush() || !await persist() || !mounted) return;
    final store = ref.read(artworkRepositoryProvider).store;
    final project = store.find(work.image.id);
    final id = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (context) => VersionBrowser(work: work, project: project),
      ),
    );
    if (id != null && mounted) await switchVersion(id);
  }

  late final versionsStore = ref.read(artworkRepositoryProvider).store;
  bool switching = false;
  bool editingMask = false;

  void receivedVersion() {
    final current = versionsStore.find(work.image.id);
    if (current == null ||
        current.edit != CreationEdit.version ||
        current.parents[current.current] != work.image.id ||
        switching ||
        editingMask ||
        dirty ||
        writing != null ||
        failed) {
      return;
    }
    unawaited(switchVersion(current.current, receipt: current.revision));
  }

  Future<void> switchVersion(String id, {int? receipt}) async {
    if (switching || editingMask || work.image.id == id) return;
    switching = true;
    try {
      final image = await versionsStore.image(id);
      if (!mounted) return;
      final next = await ref.read(artworkRepositoryProvider).load(image);
      if (!mounted || dirty || writing != null) return;
      if (receipt != null) {
        final project = versionsStore.find(id);
        if (project?.current != id || project?.revision != receipt) return;
      } else if (!await saveCreation(context, () => versionsStore.select(id)) ||
          !mounted) {
        return;
      }
      setState(() {
        releaseEditor();
        _versionDrafts[work.image.id] = instruction.value;
        favorite = null;
        _work = next;
        binding = next.progress?.binding;
        operationVersion = next.progress?.operationVersion;
        doc = next.draft;
        doc = original = doc.reconcile(allPresets, modelKey);
        resetPanel();
        references = next.progress?.references ?? const [];
        conditions = next.conditions;
        artworkDraft.restoreLoraMemory(next.progress);
        mask = next.progress?.mask;
        strictMask = next.progress?.strict ?? true;
        parameterEdits = next.progress?.parameters ?? const {};
        commandId++;
        commandStatus = null;
        candidates = null;
        tab = next.progress?.tab == 2 ? 2 : 0;
        field = (next.progress?.field ?? 0) % 2;
        instruction.value =
            _versionDrafts.remove(next.image.id) ?? TextEditingValue.empty;
        attachEditor();
      });
      if (expanded || doc.libraryId != null) await loadLibrary(doc.libraryId);
    } on FormatException {
      if (mounted) {
        AppToast.warning(context, context.l10n.creation_originalMissing);
      }
    } finally {
      if (mounted) setState(() => switching = false);
    }
  }

  Future<void> action(_EditAction action, {int index = 0}) async {
    final l = context.l10n;
    if (action == _EditAction.versions) return versions();
    if (action == _EditAction.display) {
      final image = work.image;
      final model = displayTarget(ref.read(localGenerationProvider), image);
      if (model != null) await editModelDisplay(context, model, image: image);
      return;
    }
    if (action == _EditAction.record) {
      record();
      return;
    }
    if (action == _EditAction.discard) {
      if (!await confirmCreationAction(context, l.creation_restore) ||
          !mounted) {
        return;
      }
      releaseEditor();
      tab = field = 0;
      binding = null;
      operationVersion = null;
      doc = work.record;
      doc = doc.reconcile(allPresets, modelKey);
      resetPanel();
      expanded = false;
      references = const [];
      conditions = work.recordedConditions;
      artworkDraft.restoreLoraMemory(null);
      mask = null;
      parameterEdits = const {};
      commandId++;
      commandStatus = null;
      candidates = null;
      edit = CreationEdit.restored;
      instruction.clear();
    } else {
      if (!flush()) return;
      switch (action) {
        case _EditAction.reference:
          final target = work;
          final current = references;
          final pc = ref.read(localGenerationProvider);
          final selected = work.selected;
          int capacity() => referenceLimit(pc, selected);
          final limit = capacity();
          if (limit == 0 || references.length > limit || mask != null) {
            await showUnavailableModel(context);
            return;
          }
          final result = await pickReferences(
            ref,
            current: current,
            limit: limit,
            stillCurrent: () =>
                mounted &&
                work == target &&
                references == current &&
                selected == work.selected &&
                capacity() == limit,
          );
          if (result == null || !mounted) return;
          references = result;
          mask = null;
          edit = CreationEdit.reference;
        case _EditAction.mask:
          return editMask();
        case _EditAction.removeMask:
          mask = null;
          edit = CreationEdit.restored;
        case _EditAction.removeReference:
          references = [...references]..removeAt(index);
          mask = null;
          edit = CreationEdit.restored;
        case _EditAction.discard:
        case _EditAction.display:
        case _EditAction.record:
        case _EditAction.versions:
          return;
      }
    }
    setState(() {});
    await persist(confirm: true);
  }

  Future<void> editMask() async {
    if (switching || editingMask) return;
    // 蒙版草稿和原图属于同一版本，直到保存完成才允许切换。
    editingMask = true;
    try {
      if (!await persist() || !mounted) return;
      final bytes = await editStudioImage(
        context,
        ref,
        work.image,
        project: work,
        prompt: doc,
      );
      if (!mounted || bytes == null) return;
      setState(() {
        mask = bytes.mask;
        strictMask = bytes.strict;
        edit = CreationEdit.mask;
      });
      await persist(confirm: true);
    } finally {
      editingMask = false;
      if (mounted) receivedVersion();
    }
  }

  Future<void> save({bool generate = false}) async {
    if (!flush() || saving || generatingVersion) return;
    if (checking && !resolve()) return;
    if ((checking || isCanvas) && widget.initial != null) {
      Navigator.pop(context, doc);
      return;
    }
    if (mainEditor && (!await persist() || !mounted)) return;
    final l = context.l10n;
    final pc = ref.read(localGenerationProvider);
    final version = work.version(doc, pc);
    final workflow = version.workflow;
    ComputerWorkflowTarget? boundWorkflow;
    final project = versionsStore.find(work.image.id);
    final count = _countFor(version);
    if (generate) {
      if (!version.available(pc, allowWaiting: project?.pending == false)) {
        AppToast.warning(context, l.studio_unavailable);
        return;
      }
      try {
        boundWorkflow = pc.captureWorkflow(workflow!);
      } on FormatException catch (error) {
        AppToast.warning(context, error.message);
        return;
      }
      final summary = GenerationSummary.fromWorkflow(
        workflow: boundWorkflow.model,
        parameters: version.parameters!,
        conditions: version.conditions,
        catalog: pc.models,
        computer: boundWorkflow.pairing,
        operation: version.work.operation,
        strictMask: version.progress?.strict,
      );
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(l.generation_generate),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 16,
            children: [
              summary,
              if (count != null) Text(l.onlineGallery_imageCount(count)),
              for (final entry in version.effective.fields.asMap().entries)
                Text(
                  '${scope(entry.key)} · ${side(entry.key)}\n${entry.value.isEmpty ? l.common_emptyValue : entry.value}',
                ),
            ],
          ),
          scrollable: true,
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(l.common_cancel),
            ),
            ThemedButton(
              onPressed: () => Navigator.pop(ctx, true),
              label: Text(l.generation_generate),
            ),
          ],
        ),
      );
      if (!mounted ||
          proceed != true ||
          work != version.work ||
          doc != version.changes ||
          (mainEditor && dirty) ||
          writing != null) {
        return;
      }
    }
    setState(() {
      saving = true;
      if (generate) failedVersionId = null;
    });
    try {
      if (!mainEditor && !await persist(confirm: true)) return;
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
        final sourceId = version.work.image.id;
        if (project != null && !project.pending) {
          try {
            final plan = version.prepareGeneration(
              pc,
              project,
              agent: false,
              reviewed: boundWorkflow,
              intent: GenerationIntent(count: count),
            );
            final receipt = await ref
                .read(generationDispatchProvider)
                .submit(
                  [plan],
                  agent: false,
                  current: () =>
                      mounted &&
                      work == version.work &&
                      doc == version.changes &&
                      versionsStore.find(sourceId)?.token == project.token &&
                      versionsStore.find(sourceId)?.revision ==
                          project.revision,
                );
            if (mounted) showEnqueueFailureToast(context, receipt.result);
          } on FormatException catch (error) {
            if (mounted) AppToast.warning(context, conditionFeedback(l, error));
          } catch (_) {
            if (mounted) showEnqueueErrorToast(context);
          }
          return;
        }
        final outcome = await version.submit(
          ProviderScope.containerOf(context, listen: false),
          boundWorkflow: boundWorkflow!,
          stillCurrent: () =>
              mounted && work == version.work && doc == version.changes,
          onSubmitted: () {
            // 已提交的是版本快照，等待回执时允许继续编辑同一作品。
            if (mounted) {
              setState(() {
                saving = false;
                generatingVersion = true;
              });
            }
          },
          onTask: (task) {
            if (mounted) setState(() => versionTask = task);
          },
        );
        if (mounted && outcome is GenerationRunFailed) {
          failedVersionId = sourceId;
        }
        if (mounted &&
            !outcome.enteredGeneration &&
            outcome is! GenerationCancelledBeforeStart) {
          AppToast.warning(context, l.studio_unavailable);
        }
        return;
      }
      Navigator.pop(context);
    } finally {
      if (mounted) {
        setState(() {
          if (!generatingVersion) saving = false;
          generatingVersion = false;
          versionTask = null;
        });
      }
    }
  }

  Future<void> openArtworkAssistant() async {
    if (isCanvas) {
      if (await activateChat(ref, newImageTarget) && mounted) widget.openChat();
      return;
    }
    if (expanded && _useCanvasModes) {
      expandEditor(false);
      if (expanded) return;
    }
    if (!await _prepareArtworkChat() || !mounted) return;
    if (!_useCanvasModes) {
      widget.openChat();
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() => _agentMode = true);
  }

  void _closeArtworkChat() {
    FocusScope.of(context).unfocus();
    setState(() => _agentMode = false);
  }

  Future<bool> _prepareArtworkChat() async {
    if (switching || saving || !flush()) return false;
    final target = work;
    final operationTarget = artworkTarget(target.image.id);
    final chat = ref.read(agentChatNotifierProvider.notifier);
    if (!await persist() ||
        !mounted ||
        work != target ||
        switching ||
        !await activateChat(ref, operationTarget) ||
        !mounted ||
        chat.activeTarget != operationTarget ||
        work != target ||
        switching) {
      return false;
    }
    bindArtworkAssistant(target);
    return true;
  }

  void bindArtworkAssistant(StudioWork target) {
    if (!mainEditor || widget.promptOnly) return;
    _releaseArtworkChat?.call();
    _releaseArtworkChat = ref
        .read(agentChatNotifierProvider.notifier)
        .bindArtworkChat(artworkTarget(target.image.id), () {
          if (!mounted || switching || work != target) return null;
          final command = artworkCommand('', attachReferences: false);
          return command.available ? command : null;
        });
  }

  Future<void> ask(String goal, {bool command = false}) async {
    if (!flush()) return;
    final target = work;
    final operationTarget = artworkTarget(target.image.id);
    final turn = commandId;
    final images = references;
    final originalMask = mask;
    final chat = ref.read(agentChatNotifierProvider.notifier);
    bool current() =>
        chat.activeTarget == operationTarget &&
        work == target &&
        turn == commandId &&
        references == images &&
        mask == originalMask;
    if (!await activateChat(ref, operationTarget)) return;
    if (!mounted || !current()) return;
    final l = context.l10n;
    final state = ref.read(agentChatNotifierProvider);
    if (!state.routeReady) {
      AppToast.info(context, l.studio_localOnly);
      return;
    }
    if (chat.hasComposerDraft ||
        command && state.status == AgentChatRunStatus.running) {
      AppToast.warning(context, l.studio_composer);
      return;
    }
    bindArtworkAssistant(target);
    if (command && mainEditor && goal.trim().isNotEmpty) {
      if (!await persist() || !mounted || !current()) return;
      if (instruction.text == goal) {
        await sendInstruction(goal);
      }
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
            partial: isPartialInpaint(work.image),
            recorded: work.record.words.map((w) => w.key).toSet(),
            fixed: doc.words.where(work.fixed).map((w) => w.key).toSet(),
          ),
    );
    if (command) instruction.clear();
    widget.openChat();
  }

  StudioAdvice get advice =>
      widget.reviewResult ??
      ref
          .read(studioReviewProvider)
          .read(
            reviewTarget,
            reviewModel,
            doc,
            ref
                .read(agentChatNotifierProvider)
                .messages
                .whereType<AssistantMessage>()
                .map((m) => m.text),
          );

  Future<void> openGroup(int i) async {
    if (!flush() || !await persist() || !mounted) return;
    final next = await Navigator.push<StudioDraft>(
      context,
      MaterialPageRoute(
        builder: (_) => isPreset
            ? StudioEditor.preset(
                source: widget.presetSource!,
                initial: doc,
                group: i,
                allowedSide: widget.allowedSide,
                initialField: field,
              )
            : StudioEditor(
                work: _work,
                initial: doc,
                group: i,
                openChat: widget.openChat,
              ),
      ),
    );
    if (mounted && next != null) {
      if (isCanvas || isPreset) {
        update(next);
        return;
      }
      setState(() {
        original = next;
        doc = next;
        if (session != null) session!.controller.text = doc.fields[field];
      });
    }
  }

  Future<void> appendPresetTerms() async {
    if (!flush()) return;
    final source = widget.presetSource!;
    final before = doc;
    final side = widget.allowedSide;
    final picker = source.pickTerms;
    final added = picker == null
        ? await source.chooseWorkTerms(panelContext, side)
        : await picker(panelContext, field);
    if (!mounted || added == null || doc != before) return;
    final values = side == null
        ? added
        : [
            for (final i in [0, 1])
              i == side
                  ? [
                      for (final (index, raw) in added.indexed)
                        if (index.isEven == i.isEven && raw.isNotEmpty) raw,
                    ].join(', ')
                  : '',
          ];
    final merged = mergeStudioPresetFields(before.fields, values);
    var next = before.copy(
      fields: [
        ...before.fields,
        for (var i = before.fields.length; i < merged.length; i++) '',
      ],
    );
    for (final (i, raw) in merged.indexed) {
      final edited = next.editField(i, raw);
      if (edited == null) {
        update(null);
        return;
      }
      next = edited;
    }
    update(next);
  }

  void record() {
    final l = context.l10n;
    final selected = work;
    final image = selected.image;
    final name = versionsStore.find(image.id)?.name ?? '';
    final canSaveScheme = selected.record.fields.any(
      (field) => field.trim().isNotEmpty,
    );
    final receipt = image.computerReceipt;
    final metadata = selected.metadata;
    final hasRecord =
        receipt != null || metadata?.hasData == true || canSaveScheme;
    final params = [
      if (metadata?.seed case final seed? when receipt?.seed == null)
        '${l.generation_seed} · $seed',
      if (metadata?.steps case final steps?
          when receipt?.inputs.containsKey('steps') != true)
        '${l.generation_stepsLabel} · $steps',
      if (metadata?.sampler case final sampler?
          when sampler.isNotEmpty &&
              receipt?.inputs.containsKey('sampler') != true)
        '${l.generation_sampler} · $sampler',
    ];
    AdaptivePresenter.showPanel<void>(
      context: context,
      useRootNavigator: false,
      title: l.studio_record,
      builder: (ctx, scroll) => SelectionArea(
        child: ListView(
          controller: scroll,
          padding: const EdgeInsets.all(22),
          children: [
            Text(
              [
                if (selected.model.isNotEmpty) selected.model,
                '${image.width} × ${image.height}',
              ].join(' · '),
            ),
            if (!hasRecord) Text(l.detail_noMetadata),
            for (final value in params) Text(value),
            if (receipt != null)
              GenerationSummary(
                data: GenerationSummaryData.fromReceipt(receipt),
              ),
            if (isPartialInpaint(selected.image)) Text(l.studio_partial),
            if (selected.parent case final parent?) ...[
              const SizedBox(height: 16),
              Text(
                l.studio_parent,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              SelectableText('${side(0)} · ${parent.positive}'),
              if (parent.negative.isNotEmpty)
                SelectableText('${side(1)} · ${parent.negative}'),
            ],
            if (selected.localEdit)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Text(
                  l.studio_patch,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            for (final e
                in (selected.localEdit ? selected.instruction : selected.record)
                    .fields
                    .asMap()
                    .entries)
              if (e.value.trim().isNotEmpty) ...[
                const SizedBox(height: 14),
                Text(
                  selected.localEdit
                      ? side(e.key)
                      : '${scope(e.key)} · ${side(e.key)}',
                  style: TextStyle(
                    color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                  ),
                ),
                SelectableText(e.value),
              ],
            if (canSaveScheme)
              ThemedButton(
                style: ThemedButtonStyle.text,
                onPressed: () => saveResultAsScheme(
                  ctx,
                  image,
                  batch: ref
                      .read(imageGenerationNotifierProvider)
                      .batchFor(image),
                  name: name,
                ),
                label: Text(l.scheme_save),
              ),
          ],
        ),
      ),
    );
  }

  List<PopupMenuEntry<_EditAction>> _workItems(BuildContext context) {
    final l = context.l10n;
    return [
      PopupMenuItem(value: _EditAction.record, child: Text(l.studio_record)),
      PopupMenuItem(
        value: _EditAction.versions,
        child: Text(l.creation_versions),
      ),
      if (references.isEmpty)
        PopupMenuItem(value: _EditAction.mask, child: Text(l.studio_local)),
      if (mask != null)
        PopupMenuItem(
          value: _EditAction.removeMask,
          child: Text(l.creation_clearMask),
        ),
      if (work.progress != null || dirty)
        PopupMenuItem(
          value: _EditAction.discard,
          child: Text(l.creation_discard),
        ),
      if (displayTarget(ref.read(localGenerationProvider), work.image) !=
          null) ...[
        const PopupMenuDivider(),
        PopupMenuItem(
          value: _EditAction.display,
          child: Text(l.showroom_setDisplay),
        ),
      ],
    ];
  }

  Future<void> _openImageMenu(BuildContext anchor) async {
    if (saving || switching) return;
    final target = work;
    final box = anchor.findRenderObject()! as RenderBox;
    final overlay =
        Navigator.of(context).overlay!.context.findRenderObject()! as RenderBox;
    final l = context.l10n;
    final item = await showMenu<VoidCallback>(
      context: context,
      position: RelativeRect.fromRect(
        box.localToGlobal(Offset.zero, ancestor: overlay) & box.size,
        Offset.zero & overlay.size,
      ),
      items: [
        PopupMenuItem(value: record, child: Text(l.studio_record)),
        if (target.image.canUseAsGenerationInput) ...[
          if (PlatformCapabilities.current.supportsSystemGalleryExport)
            PopupMenuItem(
              value: () => GenerationSaveService.saveImages(context, ref, [
                target.image,
              ]),
              child: Text(l.creation_saveToApp),
            )
          else
            PopupMenuItem(
              enabled: !favoriting,
              value: _toggleFavorite,
              child: Text(
                favorite == true ? l.common_unfavorite : l.studio_favorite,
              ),
            ),
          if (_agentMode)
            PopupMenuItem(value: _upscale, child: Text(l.image_upscale)),
        ],
      ],
    );
    if (mounted && work == target && !switching && !saving) item?.call();
  }

  Widget hero(double height, ColorScheme colors) {
    final project = versionsStore.find(work.image.id);
    final parent = project?.parents[work.image.id];
    final siblings = parent == null
        ? [work.image.id]
        : [
            for (final v in project!.parents.entries)
              if (v.value == parent) v.key,
          ];
    final index = siblings.indexOf(work.image.id);
    final multiple = siblings.length > 1 && mainEditor && !expanded;
    Future<void> step(int direction) async {
      final next = index + direction;
      if (!multiple ||
          switching ||
          saving ||
          next < 0 ||
          next >= siblings.length) {
        return;
      }
      final target = work;
      if (flush() && await persist() && mounted && work == target) {
        await switchVersion(siblings[next]);
      }
    }

    final viewport = ArtworkViewport(work.image);
    return SizedBox(
      height: height,
      width: double.infinity,
      child: Column(
        children: [
          Expanded(
            child: _useCanvasModes && !expanded
                ? CanvasImageViewport(
                    key: ValueKey(work.image.id),
                    onStep: step,
                    actions:
                        (!_agentMode &&
                                !PlatformCapabilities
                                    .current
                                    .supportsSystemGalleryExport) ||
                            MediaQuery.viewInsetsOf(context).bottom > 0 ||
                            switching
                        ? null
                        : CanvasImageButtons(
                            image: work.image,
                            overlay: true,
                            onEdit: _agentMode
                                ? _closeArtworkChat
                                : () => expandEditor(true),
                            onMore: _openImageMenu,
                          ),
                    child: viewport,
                  )
                : GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onHorizontalDragEnd: !multiple
                        ? null
                        : (event) {
                            final velocity = event.primaryVelocity ?? 0;
                            if (velocity != 0) {
                              unawaited(step(velocity < 0 ? 1 : -1));
                            }
                          },
                    child: viewport,
                  ),
          ),
          if (multiple)
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (var i = 0; i < siblings.length; i++)
                  Icon(
                    i == index ? Icons.circle : Icons.circle_outlined,
                    size: 10,
                    color: i == index
                        ? colors.primary
                        : colors.onSurfaceVariant,
                  ),
              ],
            ),
        ],
      ),
    );
  }

  bool favoriting = false;
  bool? favorite;

  Future<void> _toggleFavorite() async {
    if (favoriting || switching) return;
    final image = work.image;
    setState(() => favoriting = true);
    try {
      final value = await GenerationSaveService.toggleFavorite(ref, image);
      if (mounted && work.image == image) favorite = value;
    } finally {
      if (mounted) setState(() => favoriting = false);
    }
  }

  Future<void> _upscale() async {
    final target = work;
    if (flush() && await persist() && mounted && work == target && !switching) {
      await openImageOperation(ref, target.image);
    }
  }

  Widget versionActions() {
    final l = context.l10n;
    Widget actionButton(IconData icon, String title, VoidCallback run) =>
        Expanded(
          child: TextButton.icon(
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 4),
            ),
            onPressed: saving || switching ? null : run,
            icon: Icon(icon, size: 18),
            label: FittedBox(fit: BoxFit.scaleDown, child: Text(title)),
          ),
        );
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 540),
        child: Row(
          children: [
            actionButton(
              Icons.photo_library_outlined,
              l.workspace_versions,
              versions,
            ),
            actionButton(
              Icons.brush_outlined,
              l.editor_toolGroupInpaint,
              () => action(_EditAction.mask),
            ),
            actionButton(Icons.fullscreen, l.image_upscale, _upscale),
            if (!_useCanvasModes ||
                !PlatformCapabilities.current.supportsSystemGalleryExport)
              IconButton(
                tooltip: favorite == true
                    ? l.common_unfavorite
                    : l.studio_favorite,
                onPressed: favoriting || switching ? null : _toggleFavorite,
                icon: Icon(
                  favorite == true ? Icons.favorite : Icons.favorite_border,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget assistant({bool singleLinePreview = false}) => CreationInput(
    singleLinePreview: singleLinePreview,
    controller: instruction,
    hint: context.l10n.studio_assistant,
    openAssistant: mainEditor ? openArtworkAssistant : null,
    send: () {
      final text = instruction.text;
      if (text.trim().isNotEmpty) {
        ask(text, command: true);
      } else if (mainEditor) {
        openArtworkAssistant();
      }
    },
  );

  Widget suggestion(StudioWord word, String replacement) => Row(
    children: [
      Expanded(child: StudioTagLabel(word.span.raw, label: word.label)),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Icon(
          Icons.arrow_forward,
          size: 16,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
      Expanded(child: StudioTagLabel(replacement, label: replacement)),
    ],
  );

  Widget artworkCanvas(ColorScheme colors, bool keyboard) => StudioCanvasModes(
    agent: _agentMode,
    keyboard: keyboard,
    artwork: (imageId: work.image.id, prepare: _prepareArtworkChat),
    artworkStatus: _agentMode && candidates?.current() == true
        ? candidates
        : null,
    minimumPreviewHeight: (context, width) =>
        112 + MediaQuery.textScalerOf(context).scale(44),
    preview: Column(
      children: [
        Expanded(child: hero(double.infinity, colors)),
        if (!_agentMode) versionActions(),
        if (ref.watch(queueExecutionNotifierProvider.exists))
          GenerationTaskProgress(
            onOpen: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (page) =>
                    QueueManagementPage(onClose: () => Navigator.pop(page)),
              ),
            ),
          ),
      ],
    ),
    manual: Material(
      key: const ValueKey('studio-composer'),
      color: controlSurfaceColor(colors),
      borderRadius: BorderRadius.circular(18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (failed) saveRetry(),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
            child: parameterControls(),
          ),
          if (!_agentMode && candidates?.current() == true) candidates!,
          actions(colors, compact: true, singleLinePreview: !keyboard),
        ],
      ),
    ),
  );

  Widget saveRetry() => TextButton.icon(
    key: const ValueKey('creation-retry'),
    icon: const Icon(Icons.refresh),
    onPressed: saving
        ? null
        : () async {
            focus.unfocus();
            if (flush()) await persist(confirm: true);
          },
    label: Text(context.l10n.creation_failed),
  );

  Widget actions(
    ColorScheme colors, {
    bool compact = false,
    bool singleLinePreview = false,
  }) {
    final l = context.l10n;
    if (!mainEditor) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (detail && dirty)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  l.studio_draftOnly,
                  style: TextStyle(
                    fontSize: 11,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
            StudioButton(
              finish: StudioFinish.soft,
              onPressed: saving || !dirty ? null : save,
              child: Text(checking ? l.studio_resolve : l.studio_update),
            ),
          ],
        ),
      );
    }

    final pc = ref.watch(localGenerationProvider);
    final version = work.version(doc, pc);
    final task = versionTask;
    final project = versionsStore.find(work.image.id)?.token;
    final ownsComputerTask =
        pc.creationTask != null &&
        (pc.creationTask == task?.creation || pc.creationTask == project);
    final retrieving = ownsComputerTask && pc.busy;
    final recoveryPending = ownsComputerTask && pc.hasJob && !pc.busy;
    final active = generatingVersion || task != null || saving || retrieving;
    final cancel = task?.canCancel == true
        ? task!.cancel
        : retrieving && pc.canCancel
        ? pc.cancel
        : null;
    final schedulable = versionsStore.find(work.image.id)?.pending == false;
    final ready =
        !saving &&
        !generatingVersion &&
        task == null &&
        version.available(pc, allowWaiting: schedulable);
    final savingDraft = task == null && (saving || writing != null);
    final otherTaskActive = !active && pc.busy;
    final noModelRecord =
        version.workflow == null &&
        binding == null &&
        work.model.isEmpty &&
        work.image.computerReceipt == null;
    final versionFailed = failedVersionId == work.image.id;
    final status = otherTaskActive
        ? l.generation_generating
        : versionFailed
        ? l.generation_generationFailed
        : noModelRecord
        ? l.creation_noSource
        : !ready && !active
        ? switch (pc.canvas.conditionConflict(version.workflow, conditions)) {
            final conflict? => conditionFeedback(l, conflict),
            null => l.studio_unavailable,
          }
        : null;
    final saved =
        !failed &&
        !versionFailed &&
        !otherTaskActive &&
        work.progress != null &&
        !dirty;
    return Padding(
      padding: compact
          ? const EdgeInsets.fromLTRB(8, 4, 8, 8)
          : const EdgeInsets.fromLTRB(14, 8, 14, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!_useCanvasModes && commandStatus != null)
            CreationStatus(
              message: commandStatus!,
              target: artworkTarget(work.image.id),
              open: openArtworkAssistant,
            ),
          if (!_useCanvasModes) ...[
            assistant(singleLinePreview: singleLinePreview),
            const SizedBox(height: 8),
          ],
          CreationActionRow(
            parameters: canvasParameters(version),
            onChanged: editCanvasParameters(version),
            requestedCount: _countFor(version),
            onCount: !schedulable
                ? null
                : (n) => setState(
                    () => _quantity = n == null
                        ? null
                        : (work.image.id, version.modelId, n),
                  ),
            busy: (active && !ready) || recoveryPending,
            child: recoveryPending
                ? const LocalCanvasRecoveryActions(compact: true)
                : GenerationActionButton(
                    key: const ValueKey('studio-generate'),
                    onGenerate: ready ? () => save(generate: true) : null,
                    onCancel: cancel,
                    busy: active && !ready,
                    compact: true,
                  ),
          ),
          CanvasTaskStatus(
            busy: active || savingDraft,
            busyMessage: savingDraft ? l.common_saving : null,
            computer: ownsComputerTask || !pc.connected ? pc : null,
            idleMessage: status,
            idleConfirmation: saved ? l.creation_saved : null,
          ),
        ],
      ),
    );
  }

  void listenToLibrary() {
    final libraryId = doc.libraryId;
    if (libraryId != null && libraryId != StudioLibrary.template.id) {
      ref.listen(
        randomPresetNotifierProvider.select((s) => s.presetFor(libraryId)),
        (_, next) {
          if (!mounted || doc.libraryId != libraryId) return;
          if (next == null &&
              ref.read(randomPresetNotifierProvider).isLoading) {
            return;
          }
          unawaited(loadLibrary(libraryId));
        },
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.canvas case final canvas?) return buildCanvas(canvas);
    listenToLibrary();
    final l = context.l10n;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    if (widget.promptOnly || (isCanvas && detail)) {
      final theme = Theme.of(context);
      final applySize = singleLineTextSize(
        context,
        l.common_apply,
        theme.textTheme.labelLarge,
      );
      return Scaffold(
        appBar: PageTopBar.withTitle(
          context: context,
          minimumToolbarHeight: applySize.height + 16,
          title: PageTitle(
            isPreset && detail
                ? groupName(widget.group!)
                : l.promptToken_prompt,
          ),
          actions: [
            TextButton(
              onPressed: () {
                if (flush()) Navigator.pop(context, doc);
              },
              child: Text(isPreset ? l.editor_done : l.common_apply),
            ),
          ],
        ),
        body: SafeArea(
          child: StudioTranslations(
            key: _panelKey,
            labels: doc.words.map((w) => w.label).toList(),
            editorLanguage: !detail,
            offerDictionary: !detail && tab != 2,
            child: detail
                ? detailPanel()
                : promptWithWordEditor(overview(keyboard, theme.colorScheme)),
          ),
        ),
      );
    }
    ref.watch(agentChatNotifierProvider.select((v) => v.messages));
    final project = isCanvas
        ? null
        : ref.read(artworkRepositoryProvider).store.find(work.image.id);
    if (checking && widget.initial != null) {
      return StudioTranslations(
        labels: doc.words.map((w) => w.label).toList(),
        child: checkPanel(),
      );
    }
    final studio = Theme.of(context);
    final colors = studio.colorScheme;
    final showPrecisionDrawer = mainEditor && !expanded;
    final workTitle = project?.name.isNotEmpty == true
        ? project!.name
        : l.studio_work;
    final precise =
        showPrecisionDrawer &&
        canvasParameters(
              work.version(doc, ref.watch(localGenerationProvider)),
            )?.hasPrecisionFields ==
            true;
    return PopScope(
      canPop:
          !_agentMode &&
          !saving &&
          (!mainEditor ||
              (!expanded && !dirty && !moved && !failed && writing == null)),
      onPopInvokedWithResult: back,
      child: ColoredBox(
        color: colors.surface,
        child: AdaptiveContentBounds(
          key: _panelKey,
          child: ScaffoldMessenger(
            child: Scaffold(
              key: _studioScaffoldKey,
              drawer: showPrecisionDrawer ? canvasPrecisionDrawer() : null,
              drawerEnableOpenDragGesture: precise && !keyboard,
              drawerEdgeDragWidth: precisionDrawerDragWidth(context),
              bottomNavigationBar: keyboard || mainEditor
                  ? null
                  : SafeArea(
                      top: false,
                      child: SingleChildScrollView(child: actions(colors)),
                    ),
              appBar: PageTopBar.workspace(
                context: context,
                bottom: mainEditor && !expanded && !keyboard
                    ? PreferredSize(
                        preferredSize: const Size.fromHeight(44),
                        child: canvasModel(),
                      )
                    : null,
                centerTitle: true,
                leading: BackButton(
                  onPressed: () => Navigator.maybePop(context),
                ),
                title: mainEditor
                    ? TextButton(
                        onPressed: versions,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(
                                workTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: colors.onSurface,
                                  fontSize: 18,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            Icon(
                              Icons.keyboard_arrow_down,
                              color: colors.onSurfaceVariant,
                              size: 18,
                            ),
                          ],
                        ),
                      )
                    : PageTitle(
                        checking ? l.studio_check : groupName(widget.group!),
                      ),
                actions: [
                  if (mainEditor && isCanvas)
                    GeneralAssistant(open: widget.openChat),
                  if (_useCanvasModes)
                    CanvasModeSwitch(
                      agent: _agentMode,
                      onSwitch: _agentMode
                          ? _closeArtworkChat
                          : openArtworkAssistant,
                    )
                  else if (mainEditor && !isCanvas)
                    AgentChatEntryButton(onPressed: openArtworkAssistant),
                  if (!mainEditor)
                    IconButton(
                      tooltip: l.studio_record,
                      onPressed: record,
                      icon: Icon(
                        Icons.info_outline,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  if (mainEditor)
                    PopupMenuButton<_EditAction>(
                      key: ValueKey(work.image.id),
                      tooltip: l.common_moreActions,
                      enabled: !saving,
                      onSelected: action,
                      itemBuilder: _workItems,
                    ),
                ],
              ),
              body: SafeArea(
                top: false,
                child: mainEditor && !expanded
                    ? artworkCanvas(colors, keyboard)
                    : LayoutBuilder(
                        builder: (context, box) {
                          final largeText =
                              MediaQuery.textScalerOf(context).scale(1) >= 2;
                          const composerFraction = .36;
                          final groupColor = controlSurfaceColor(colors);
                          return Column(
                            children: [
                              if (mainEditor && failed) saveRetry(),
                              if (!keyboard &&
                                  box.maxHeight > 360 &&
                                  !largeText) ...[
                                hero(
                                  box.maxHeight * (checking ? .18 : .24),
                                  colors,
                                ),
                                if (work.localEdit ||
                                    (work.progress == null &&
                                        work.record.fields.every(
                                          (s) => s.trim().isEmpty,
                                        )))
                                  Padding(
                                    padding: const EdgeInsets.only(top: 5),
                                    child: Text(
                                      isPartialInpaint(work.image)
                                          ? l.studio_partial
                                          : work.localEdit
                                          ? l.studio_inherited
                                          : l.creation_originalMissing,
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: colors.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                              ],
                              if (detail && tab == 0) assistant(),
                              Expanded(
                                key: const ValueKey('studio-work-body'),
                                child: StudioTranslations(
                                  labels: checking || tab != 2
                                      ? [
                                          ...doc.words.map((w) => w.label),
                                          ...advice.edits.values,
                                        ]
                                      : const [],
                                  editorLanguage: mainEditor,
                                  offerDictionary:
                                      mainEditor && expanded && tab != 2,
                                  child: checking
                                      ? checkPanel()
                                      : detail
                                      ? detailPanel()
                                      : overview(keyboard, colors),
                                ),
                              ),
                              if (mainEditor && editingWord != null)
                                wordEditDock(box.maxHeight)
                              else if (mainEditor &&
                                  (!keyboard || !focus.hasFocus))
                                ConstrainedBox(
                                  key: const ValueKey('studio-composer'),
                                  constraints: BoxConstraints(
                                    maxHeight:
                                        box.maxHeight *
                                        (keyboard ? .55 : composerFraction),
                                  ),
                                  child: Material(
                                    color: groupColor,
                                    borderRadius: const BorderRadius.vertical(
                                      top: Radius.circular(18),
                                    ),
                                    child: SingleChildScrollView(
                                      child: actions(colors),
                                    ),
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
