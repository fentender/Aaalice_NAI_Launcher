import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/storage/secure_storage_service.dart';
import '../generation/providers/generation/generation_params_notifier.dart';
import '../generation/providers/generation/generation_settings_notifiers.dart';
import '../generation/providers/generation/image_workflow_controller.dart';
import '../generation/providers/generation/local_generation_controller.dart';
import '../prompt/providers/fixed_tags_provider.dart';
import '../prompt/providers/prompt_config_provider.dart';
import '../prompt/services/prompt_formatting_policy.dart';
import '../prompt/utils/prompt_edit_document.dart';
import 'studio_draft.dart';
import 'studio_library.dart';
import 'studio_presets.dart';
import 'studio_selection.dart';

/// 画布提示词草稿与锁定状态快照。
///
/// 独立于 [StudioEditor] 生命周期保存，折叠/卸载编辑器或切换模型时均保留锁状态。
class CanvasPromptSnapshot {
  const CanvasPromptSnapshot({
    required this.draft,
    required this.published,
    required this.model,
  });

  final StudioDraft draft;
  final List<String> published;
  final String? model;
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
    NotifierProvider<CanvasPromptNotifier, CanvasPromptSnapshot?>(
      CanvasPromptNotifier.new,
    );

/// 画布提示词与锁定状态的唯一所有者。
class CanvasPromptNotifier extends Notifier<CanvasPromptSnapshot?> {
  bool _restoring = false;
  ({StudioDraft before, StudioDraft after})? _randomEdit;

  static String? canvasModelKey(Ref ref) {
    final pc = ref.read(localGenerationProvider);
    final params = ref.read(generationParamsNotifierProvider);
    final operation = pc.canvasOperation(
      ref.read(imageWorkflowControllerProvider),
      params,
    );
    final model = pc.canvasDraft(operation)?.model;
    return studioModel(model?.canvas?.model, workflow: model?.id);
  }

  static Set<String> canvasFixedTerms(
    Ref ref,
    int index, {
    String? modelKey,
  }) {
    if (index > 1) return const {};
    final pc = ref.read(localGenerationProvider);
    final resolvedModel = modelKey ?? canvasModelKey(ref);
    final fixed = CanvasPresets(
      ref.read(studioShelfProvider),
      ref.read(fixedTagsNotifierProvider).entries,
      resolvedModel,
    );
    return {
      ...StudioSelection.keys(fixed.expand('', index)),
      if (index == 0) ...pc.pinnedTerms.map(PromptAudit.normalize),
    };
  }

  @override
  CanvasPromptSnapshot? build() {
    ref.listen(
      generationParamsNotifierProvider.select(
        (p) => (p.prompt, p.negativePrompt),
      ),
      (_, _) {
        if (!_restoring && state != null) {
          sync();
        }
      },
    );
    ref.listen(localGenerationProvider, (_, _) {
      if (state != null) {
        final nextModel = canvasModelKey(ref);
        if (state!.model != nextModel) {
          sync();
        }
      }
    });
    return null;
  }

  List<String> _readValues() {
    final params = ref.read(generationParamsNotifierProvider);
    return <String>[params.prompt, params.negativePrompt];
  }

  CanvasPromptSnapshot _mergeSnapshot(
    CanvasPromptSnapshot? existing,
    List<String> values,
    String? model,
  ) {
    if (existing == null) {
      return CanvasPromptSnapshot(
        draft: StudioDraft(values),
        published: values,
        model: model,
      );
    }
    var next = existing.draft;
    var nextPublished = existing.published;
    if (!listEquals(existing.published, values)) {
      final resolved = [...existing.published];
      for (var index = 0; index < values.length; index++) {
        if (existing.published[index] == values[index]) continue;
        // 外部变更只允许在未破坏用户锁/分组锁时合入；被锁拦截则保持原草稿。
        final check = next.checkFieldEdit(index, values[index]);
        if (check.draft != null) {
          next = check.draft!;
          resolved[index] = values[index];
        }
      }
      nextPublished = resolved;
    }
    return CanvasPromptSnapshot(
      draft: next,
      published: nextPublished,
      model: model,
    );
  }

  /// 读取当前模型下指定字段的固定/置顶词集合（供画布 UI 与守卫共用）。
  Set<String> fixedTermsFor(int index, {String? modelKey}) =>
      canvasFixedTerms(ref, index, modelKey: modelKey ?? state?.model);

  /// 读取当前画布模型标识。
  String? currentModelKey() => canvasModelKey(ref);

  /// 纯读取当前有效快照，不在 build() 期间修改 provider 状态。
  CanvasPromptSnapshot currentSnapshot() =>
      _mergeSnapshot(state, _readValues(), canvasModelKey(ref));

  /// 同步外部参数或模型变化，同时保留既有锁状态与元数据。
  /// 若外部写入试图删掉手动锁定词，则拒绝覆盖并恢复底层参数。
  CanvasPromptSnapshot sync() {
    final values = _readValues();
    final model = canvasModelKey(ref);
    final existing = state;
    if (existing == null) {
      final initial = CanvasPromptSnapshot(
        draft: StudioDraft(values),
        published: values,
        model: model,
      );
      state = initial;
      return initial;
    }

    var next = existing.draft;
    var rejected = false;
    final resolved = [...existing.published];
    if (!listEquals(existing.published, values)) {
      for (var index = 0; index < values.length; index++) {
        if (existing.published[index] == values[index]) continue;
        final check = next.checkFieldEdit(index, values[index]);
        if (check.draft != null) {
          next = check.draft!;
          resolved[index] = values[index];
        } else {
          rejected = true;
          resolved[index] = next.presetFields[index];
        }
      }
    }

    final snapshot = CanvasPromptSnapshot(
      draft: next,
      published: resolved,
      model: model,
    );
    if (!identical(snapshot.draft, existing.draft) ||
        !listEquals(snapshot.published, existing.published) ||
        snapshot.model != existing.model) {
      state = snapshot;
    }

    if (rejected) {
      _restoring = true;
      try {
        _writeChangedParams(values, next.presetFields);
      } finally {
        _restoring = false;
      }
    }
    return snapshot;
  }

  /// 编辑器提交草稿（含仅变更锁、分组锁、词库或分类的提交）。
  void commit(StudioDraft next) {
    final previous = state?.published ?? _readValues();
    final model = canvasModelKey(ref);
    final published = next.presetFields;
    state = CanvasPromptSnapshot(
      draft: next,
      published: published,
      model: model,
    );
    _restoring = true;
    try {
      _writeChangedParams(previous, published);
    } finally {
      _restoring = false;
    }
  }

  StudioDraft? randomUndoFor(StudioDraft draft) =>
      _randomEdit?.after == draft ? _randomEdit?.before : null;

  /// 面板、骰子和抽卡共用画布选库。未选库时使用生成页的全局配方。
  Future<String?> drawRandom({
    int field = 0,
    int? group,
    int? seed,
    String? model,
    bool Function()? current,
  }) async {
    if (!ref.read(randomPromptToolsVisibilityProvider)) return null;
    final snapshot = sync();
    final baseline = state;
    final draft = snapshot.draft;
    final sourceModel = ref.read(generationParamsNotifierProvider).model;
    final recipeModel = model ?? sourceModel;
    final terms = StudioResources(ref.read(secureStorageServiceProvider), 0);
    await terms.load();
    if (!ref.mounted) return null;
    final hidden = terms.hidden;

    final recipe = draft.libraryId;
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
        !ref.read(randomPromptToolsVisibilityProvider) ||
        tags.isEmpty) {
      return null;
    }
    final fixed = fixedTermsFor(field, modelKey: snapshot.model);
    final updated = library == null
        ? drawSource.checkFieldEdit(
            field,
            tags.join(', '),
            fixedTerms: (_) => fixed,
            protectIncomplete: true,
          ).draft
        : library.applyDraw(drawSource, field, tags, fixed: fixed);
    if (updated == null ||
        updated.presetFields[field] == snapshot.published[field] ||
        updated.effectiveFields[field] == draft.effectiveFields[field]) {
      return null;
    }
    commit(updated);
    final applied = _readValues()[field];
    if (applied != updated.presetFields[field] ||
        applied == snapshot.published[field]) {
      return null;
    }
    _randomEdit = (before: draft, after: updated);
    return applied;
  }

  void _writeChangedParams(List<String> previous, List<String> next) {
    final notifier = ref.read(generationParamsNotifierProvider.notifier);
    if (previous[0] != next[0]) notifier.updatePrompt(next[0]);
    if (previous[1] != next[1]) notifier.updateNegativePrompt(next[1]);
  }

  /// 校验指定正/负提示词是否违反画布当前锁（不含仅切模型时可能变动的固定词时可传 includeFixed=false）。
  StudioFieldEditResult checkPromptsEdit({
    String? positive,
    String? negative,
    bool includeFixed = true,
    bool protectIncomplete = true,
  }) {
    final snapshot = sync();
    return snapshot.draft.checkPromptsEdit(
      positive: positive,
      negative: negative,
      fixedTerms: includeFixed
          ? (i) => canvasFixedTerms(ref, i, modelKey: snapshot.model)
          : null,
      protectIncomplete: protectIncomplete,
    );
  }

  /// 供所有 Agent 工具与画布外部受控入口共用的提示词写入守卫。
  CanvasAgentEditResult applyAgentEdit({
    String? positive,
    String? negative,
  }) {
    final snapshot = sync();
    final check = snapshot.draft.checkPromptsEdit(
      positive: positive,
      negative: negative,
      fixedTerms: (i) => canvasFixedTerms(ref, i, modelKey: snapshot.model),
      protectIncomplete: true,
    );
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
    final applied = _readValues();
    return (
      ok: true,
      violation: null,
      positive: applied[0],
      negative: applied[1],
    );
  }

  /// 读取当前画布受保护提示词清单（手动锁 + 组锁 + 固定/置顶词 + 不完整片段）。
  CanvasLockedSummary lockedSummary() {
    final snapshot = sync();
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
