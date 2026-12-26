import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../infrastructure/storage/secure_storage_service.dart';
import '../../prompt/domain/studio_draft.dart';
import '../../prompt/application/studio_library.dart';
import '../../prompt/domain/studio_selection.dart';
import '../../generation/data/models/image/image_params.dart';
import '../../../infrastructure/gateway/local_image_api.dart';
import '../../generation/providers/generation/generation_params_notifier.dart';
import '../../generation/providers/generation/generation_settings_notifiers.dart';
import 'image_workflow_controller.dart';
import 'computer_canvas.dart';
import '../../prompt/providers/fixed_tags_provider.dart';
import '../../prompt/providers/alias_resolver_service.dart';
import '../../prompt/providers/prompt_config_provider.dart';
import '../../prompt/providers/studio_presets.dart';
import '../../prompt/services/prompt_formatting_policy.dart';
import '../../prompt/utils/prompt_edit_document.dart';
import '../../prompt/utils/prompt_effective_params.dart';

/// 画布提示词草稿与锁定状态快照。
///
/// 独立于 [StudioEditor] 生命周期保存，折叠/卸载编辑器或切换模型时均保留锁状态。
class CanvasPromptSnapshot {
  const CanvasPromptSnapshot({
    required this.draft,
    required this.model,
    this.resolvedPositive,
    this.resolvedNegative,
  });

  final StudioDraft draft;
  final String? model;
  final String? resolvedPositive;
  final String? resolvedNegative;

  List<String> get published => draft.presetFields;
}

typedef CanvasLockedSummary = ({
  List<String> all,
  List<String> positive,
  List<String> negative,
});

typedef CanvasAgentEditResult = ({
  bool ok,
  StudioLockViolation? violation,
  String? positive,
  String? negative,
});

final canvasPromptProvider =
    NotifierProvider<CanvasPromptNotifier, CanvasPromptSnapshot>(
      CanvasPromptNotifier.new,
    );

/// 画布提示词与锁定状态的唯一所有者。
class CanvasPromptNotifier extends Notifier<CanvasPromptSnapshot> {
  ({StudioDraft before, StudioDraft after})? _randomEdit;

  static String? canvasModelKey(Ref ref) {
    final canvas = ref.read(computerCanvasProvider);
    final params = ref.read(generationParamsNotifierProvider);
    final operation = canvas.canvasOperation(
      ref.read(imageWorkflowControllerProvider),
      params,
    );
    final model = canvas.canvasDraft(operation)?.model;
    return studioModel(model?.canvas?.model, workflow: model?.id);
  }

  static Set<String> canvasFixedTerms(
    Ref ref,
    int index, {
    String? modelKey,
    String? modelSelection,
  }) {
    if (index > 1) return const {};
    final canvas = ref.read(computerCanvasProvider);
    final resolvedModel = modelKey ?? canvasModelKey(ref);
    final fixed = CanvasPresets(
      ref.read(studioShelfProvider),
      ref.read(fixedTagsNotifierProvider).entries,
      resolvedModel,
    );
    return {
      ...StudioSelection.keys(fixed.expand('', index)),
      if (index == 0)
        ...(modelSelection == null
                ? canvas.pinnedTerms
                : canvas.pinnedTermsFor(modelSelection))
            .map(PromptAudit.normalize),
    };
  }

  @override
  CanvasPromptSnapshot build() {
    final params = ref.read(generationParamsNotifierProvider);
    return CanvasPromptSnapshot(
      draft: StudioDraft([params.prompt, params.negativePrompt]),
      model: null,
    );
  }

  StudioDraft get document => state.draft;

  /// 编辑器提交其正在显示的文档版本。过期草稿交还当前画布重新显示。
  bool commitEditorEdit(StudioDraft expected, StudioDraft next) {
    if (!identical(document, expected)) return false;
    final check = document.checkPromptsEdit(
      positive: next.fields[0],
      negative: next.fields[1],
      fixedTerms: fixedTermsFor,
      protectIncomplete: false,
    );
    if (check.violation != null) return false;
    commit(next);
    return true;
  }

  /// 读取当前模型下指定字段的固定/置顶词集合。
  Set<String> fixedTermsFor(int index, {String? modelKey}) =>
      canvasFixedTerms(ref, index, modelKey: modelKey ?? currentModelKey());

  String? currentModelKey() => canvasModelKey(ref);

  CanvasPromptSnapshot currentSnapshot() => CanvasPromptSnapshot(
    draft: state.draft,
    model: currentModelKey(),
    resolvedPositive: state.resolvedPositive,
    resolvedNegative: state.resolvedNegative,
  );

  /// 编辑器提交草稿。锁、分组和已展开状态随文档提交。
  void commit(
    StudioDraft next, {
    String? resolvedPositive,
    String? resolvedNegative,
    ImageParams? parameters,
    bool persist = true,
  }) {
    final published = next.presetFields;
    state = CanvasPromptSnapshot(
      draft: next,
      model: currentModelKey(),
      resolvedPositive:
          resolvedPositive ??
          (state.resolvedPositive == published[0] ? published[0] : null),
      resolvedNegative:
          resolvedNegative ??
          (state.resolvedNegative == published[1] ? published[1] : null),
    );
    ref
        .read(generationParamsNotifierProvider.notifier)
        .publishCanvasPrompts(parameters: parameters, persist: persist);
  }

  /// 原文输入遵守词和组锁，允许继续编辑未完成的输入法组合串。
  void editText({
    String? positive,
    String? negative,
    ImageParams? parameters,
    bool persist = true,
  }) {
    final check = document.checkPromptsEdit(
      positive: positive,
      negative: negative,
      protectIncomplete: false,
    );
    if (check.draft case final next?) {
      commit(next, parameters: parameters, persist: persist);
    } else if (parameters != null) {
      ref
          .read(generationParamsNotifierProvider.notifier)
          .publishCanvasPrompts(parameters: parameters, persist: persist);
    }
  }

  ({String positive, String negative}) expandedForGeneration(
    ImageParams params, {
    LocalImageModel? workflow,
    String? modelSelection,
  }) {
    final keepPositive = state.resolvedPositive == params.prompt;
    final keepNegative = state.resolvedNegative == params.negativePrompt;
    if (keepPositive && keepNegative) {
      return (positive: params.prompt, negative: params.negativePrompt);
    }
    final effective = effectivePromptParams(params);
    final canvas = ref.read(computerCanvasProvider);
    final current =
        workflow ??
        canvas
            .canvasDraft(
              canvas.canvasOperation(
                ref.read(imageWorkflowControllerProvider),
                params,
              ),
            )
            ?.model;
    final fixedTags = CanvasPresets(
      ref.read(studioShelfProvider),
      ref.read(fixedTagsNotifierProvider).entries,
      studioModel(current?.canvas?.model, workflow: current?.id),
    );
    final aliases = ref.read(aliasResolverServiceProvider.notifier);
    String expand(List<String> parts, int side) {
      final text = parts
          .where((part) => part.trim().isNotEmpty)
          .map(aliases.resolveAliases)
          .join(', ');
      return fixedTags.expand(text, side);
    }

    final present = effective.prompt.split(',').map((s) => s.trim()).toSet();
    final pins = modelSelection == null
        ? canvas.pinnedTerms
        : canvas.pinnedTermsFor(modelSelection);
    return (
      positive: keepPositive
          ? params.prompt
          : expand([
              effective.prompt,
              ...pins.where((term) => !present.contains(term)),
            ], 0),
      negative: keepNegative
          ? params.negativePrompt
          : expand([effective.negativePrompt], 1),
    );
  }

  StudioDraft? randomUndoFor(StudioDraft draft) =>
      _randomEdit?.after == draft ? _randomEdit?.before : null;

  /// 优先使用画布词库，首次抽词时可由入口指定默认词库。
  Future<String?> drawRandom({
    int field = 0,
    int? group,
    int? seed,
    String? model,
    String? defaultLibrary,
    bool Function()? current,
    void Function()? onCommitted,
  }) async {
    final baseline = state;
    final draft = await prepareRandomDraw(
      field: field,
      group: group,
      seed: seed,
      model: model,
      defaultLibrary: defaultLibrary,
      current: current,
    );
    if (draft == null ||
        !ref.mounted ||
        !identical(state, baseline) ||
        current?.call() == false) {
      return null;
    }
    commit(draft);
    final applied = state.published[field];
    if (applied != draft.presetFields[field] ||
        applied == baseline.published[field]) {
      return null;
    }
    // 首次成功抽词才绑定词库，撤销标签时保留这次使用的词库。
    final before = baseline.draft.libraryId == null && draft.library != null
        ? baseline.draft.useLibrary(draft.library!)
        : baseline.draft;
    _randomEdit = (before: before, after: draft);
    onCommitted?.call();
    return applied;
  }

  /// 计算待冻结的抽词草稿，审批取消时无需撤回画布修改。
  Future<StudioDraft?> prepareRandomDraw({
    int field = 0,
    int? group,
    int? seed,
    String? model,
    String? defaultLibrary,
    bool Function()? current,
  }) async {
    if (!ref.read(randomPromptToolsVisibilityProvider)) return null;
    final snapshot = currentSnapshot();
    final baseline = state;
    final draft = snapshot.draft;
    final sourceModel = ref.read(generationParamsNotifierProvider).model;
    final recipeModel = model ?? sourceModel;
    final terms = StudioResources(ref.read(secureStorageServiceProvider), 0);
    await terms.load();
    if (!ref.mounted) return null;
    final hidden = terms.hidden;

    final recipe = draft.libraryId ?? defaultLibrary;
    final StudioLibrary? library;
    final StudioDraft drawSource;
    final List<String> tags;
    if (recipe == null) {
      final policy = ref.read(promptFormattingPolicyProvider);
      final result = await ref
          .read(promptConfigNotifierProvider.notifier)
          .generateRandomPrompt(model: recipeModel, seed: seed);
      library = null;
      drawSource = draft;
      final prompt = policy.apply(result.mergedPrompt, convertSdSyntax: false);
      tags = PromptEditDocument.parse(prompt)
          .where(
            (span) =>
                span.complete &&
                !span.disabled &&
                !StudioSelection.keys(span.raw).any(hidden.contains),
          )
          .map((span) => span.raw)
          .toSet()
          .toList();
    } else {
      final provider = studioLibraryProvider((
        library: recipe,
        model: recipeModel,
      ));
      final subscription = ref.listen(provider, (_, _) {});
      try {
        final loaded = await ref.read(provider.future);
        if (!ref.mounted) return null;
        library = loaded;
        drawSource = draft.useLibrary(loaded);
        tags = await loaded.draw(
          drawSource,
          field,
          group: group,
          seed: seed,
          hidden: hidden,
        );
        if (!ref.mounted ||
            !identical(subscription.read().asData?.value, loaded)) {
          return null;
        }
      } finally {
        subscription.close();
      }
    }

    if (!ref.mounted ||
        (current != null && !current()) ||
        !identical(state, baseline) ||
        ref.read(generationParamsNotifierProvider).model != sourceModel ||
        currentModelKey() != snapshot.model ||
        !ref.read(randomPromptToolsVisibilityProvider) ||
        tags.isEmpty) {
      return null;
    }
    final fixed = fixedTermsFor(field, modelKey: snapshot.model);
    final updated = library == null
        ? drawSource
              .checkFieldEdit(
                field,
                tags.join(', '),
                fixedTerms: (_) => fixed,
                protectIncomplete: true,
              )
              .draft
        : library.applyDraw(drawSource, field, tags, fixed: fixed);
    if (updated == null ||
        updated.presetFields[field] == snapshot.published[field] ||
        updated.effectiveFields[field] == draft.effectiveFields[field]) {
      return null;
    }
    return updated;
  }

  /// 校验指定正/负提示词是否违反画布当前锁（不含仅切模型时可能变动的固定词时可传 includeFixed=false）。
  StudioFieldEditResult checkPromptsEdit({
    String? positive,
    String? negative,
    bool includeFixed = true,
    bool protectIncomplete = true,
  }) {
    final snapshot = currentSnapshot();
    return snapshot.draft.checkPromptsEdit(
      positive: positive,
      negative: negative,
      fixedTerms: includeFixed
          ? (i) => canvasFixedTerms(ref, i, modelKey: snapshot.model)
          : null,
      protectIncomplete: protectIncomplete,
    );
  }

  /// 仅限用户主动发送图片记录；自动工具和方案仍使用严格替换。
  ({StudioDraft draft, int kept}) prepareImagePrompts({
    String? positive,
    String? negative,
  }) {
    final current = document;
    final pos = positive == null
        ? null
        : current.imageField(0, positive, fixedTermsFor(0));
    final neg = negative == null
        ? null
        : current.imageField(1, negative, fixedTermsFor(1));
    final result = checkPromptsEdit(
      positive: pos?.text,
      negative: neg?.text,
      protectIncomplete: false,
    );
    if (result.violation case final violation?) {
      throw LockedTermsException(violation);
    }
    return (draft: result.draft!, kept: (pos?.kept ?? 0) + (neg?.kept ?? 0));
  }

  StudioDraft requireReplacement({String? positive, String? negative}) {
    final result = checkPromptsEdit(positive: positive, negative: negative);
    if (result.violation case final violation?) {
      throw LockedTermsException(violation);
    }
    return result.draft!;
  }

  /// 供所有 Agent 工具与画布外部受控入口共用的提示词写入守卫。
  CanvasAgentEditResult applyAgentEdit({String? positive, String? negative}) {
    final check = checkPromptsEdit(positive: positive, negative: negative);
    if (check.violation != null) {
      return (
        ok: false,
        violation: check.violation,
        positive: null,
        negative: null,
      );
    }
    final next = check.draft!;
    commit(next);
    final applied = state.published;
    return (
      ok: true,
      violation: null,
      positive: applied[0],
      negative: applied[1],
    );
  }

  /// 读取当前画布受保护提示词清单（手动锁 + 组锁 + 固定/置顶词 + 不完整片段）。
  CanvasLockedSummary lockedSummary() {
    final snapshot = currentSnapshot();
    Set<String> fixed(int i) =>
        canvasFixedTerms(ref, i, modelKey: snapshot.model);
    final positive = snapshot.draft.protectedTerms(
      field: 0,
      fixedTerms: fixed,
      protectIncomplete: true,
    );
    final negative = snapshot.draft.protectedTerms(
      field: 1,
      fixedTerms: fixed,
      protectIncomplete: true,
    );
    return (
      all: [...positive, ...negative],
      positive: positive,
      negative: negative,
    );
  }
}
