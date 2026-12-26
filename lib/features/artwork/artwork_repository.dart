import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import 'creation_store.dart';
import '../../infrastructure/gateway/local_image_api.dart';
import '../library/data/models/gallery/nai_image_metadata.dart';
import '../library/services/generation_history_storage_service.dart';
import '../../infrastructure/gateway/local_composition.dart';
import '../generation/providers/image_generation_provider.dart';
import '../library/providers/generation/generated_image_metadata_provider.dart';
import '../generation/providers/generation/local_generation_controller.dart';
import '../generation/providers/generation/local_workflow_draft.dart';
import '../creation/domain/creation_parameters.dart';
import '../creation/domain/lora_selection.dart';
import '../generation/providers/generation/lora_suggestions.dart';
import '../prompt/domain/studio_draft.dart';
import '../library/utils/recorded_studio_draft.dart';
import '../prompt/domain/studio_presets.dart';
import '../model_catalog/model_selection.dart';
import '../model_catalog/workflow_definition.dart';

final artworkRepositoryProvider = Provider(ArtworkRepository.new);

/// 以图片身份恢复创作进度，生成页的配置始终由画布持有。
final class ArtworkRepository {
  ArtworkRepository(this.ref);
  final Ref ref;

  CreationStore get store =>
      ref.read(generationHistoryStorageServiceProvider).creations;

  Future<StudioWork> load(GeneratedImage image) async {
    final data = await ref.read(generatedImageMetadataProvider(image).future);
    final record = recordedStudioDraft(image, data);
    final saved = await store.progress(image.id);
    return StudioWork(
      image,
      data,
      record,
      saved == null ? record : StudioDraft.decode(saved.prompt),
      progress: saved,
    );
  }

  Future<void> save(
    StudioWork work,
    CreationProgress progress,
    CreationEdit edit,
  ) async {
    await store.save(work.image, progress, edit);
    work.progress = progress;
  }

  Future<void> rememberPosition(
    StudioWork work,
    CreationProgress progress,
  ) async {
    await store.rememberPosition(work.image.id, progress);
    work.progress = progress;
  }

  Future<bool> _saveBinding(
    StudioWork work,
    CreationProgress progress, {
    required bool Function() current,
  }) async {
    final saved = await store.saveIfCurrent(
      work.image,
      progress,
      CreationEdit.parameters,
      current: current,
    );
    if (saved) work.progress = progress;
    return saved;
  }
}

/// 编辑会话的草稿与最近一次已保存的基线。
final class ArtworkEditingDraft {
  ArtworkEditingDraft(
    this._initial,
    CreationProgress? saved, {
    LocalConditions recorded = const LocalConditions(),
  }) : conditions = saved?.conditions ?? recorded,
       _loraMemory = saved?.loraMemory,
       operationVersion = saved?.operationVersion,
       references = saved?.references ?? const [],
       mask = saved?.mask,
       strictMask = saved?.strict ?? true,
       parameterEdits = saved?.parameters ?? const {},
       binding = saved?.binding;

  final StudioDraft? _initial;
  late StudioDraft original = _initial!;
  late StudioDraft doc = original;
  List<Uint8List> references;
  LocalConditions conditions;
  LoraMemory? _loraMemory;
  LocalOperationVersion? operationVersion;
  Uint8List? mask;
  bool strictMask;
  Map<String, Map> parameterEdits;
  ModelBinding? binding;
  CreationEdit edit = CreationEdit.prompt;

  void restoreLoraMemory(CreationProgress? progress) {
    _loraMemory = progress == null ? const LoraMemory() : progress.loraMemory;
    if (progress == null && conditions.loras.isNotEmpty) {
      conditions = const <LoraSelection>[].forConditions(conditions);
    }
  }

  CreationProgress progress(({int tab, int field}) position) =>
      CreationProgress(
        doc.encoded,
        tab: position.tab,
        field: position.field,
        references: references,
        conditions: conditions,
        loraMemory: _loraMemory,
        operationVersion: operationVersion,
        mask: mask,
        strict: strictMask,
        parameters: parameterEdits,
        binding: binding,
      );

  CreationParameters? parametersFor(ArtworkVersion version) {
    final base = version.parameters;
    final saved = parameterEdits[version.parameterKey];
    return base == null || saved == null ? base : base.restore(saved);
  }

  LocalConditions conditionsFor(ArtworkVersion version) =>
      loraSelectionsFor(version).forConditions(conditions);

  List<LoraSelection> loraSelectionsFor(ArtworkVersion version) {
    final pairing = version.pairing;
    final model = version.modelId;
    if (pairing == null || model == null) return const [];
    return _loraMemory?.selections(pairing, model) ??
        (version.work.selected == model
            ? conditions.loras.map(LoraSelection.new).toList()
            : const []);
  }

  LoraMemory _migrateLoras(ArtworkVersion version) {
    final previous = _loraMemory;
    if (previous != null) return previous;
    final pairing = version.pairing;
    final model = version.modelId;
    return pairing == null || model == null
        ? const LoraMemory()
        : const LoraMemory().remember(
            pairing,
            model,
            loraSelectionsFor(version),
          );
  }

  bool applyConditionEdits(
    ArtworkVersion version,
    LocalConditions edited,
    LoraSuggestions suggestions, {
    required bool Function(StudioDraft?) updatePrompt,
    List<LoraSelection>? selections,
  }) {
    final pairing = version.pairing;
    final model = version.modelId;
    if (pairing == null || model == null) return false;
    if (suggestions.hasTriggers &&
        !updatePrompt(
          doc.replaceField(
            0,
            suggestions.withTriggers(doc.fields.first, edited.loras),
          ),
        )) {
      return false;
    }
    _loraMemory = _migrateLoras(version).remember(
      pairing,
      model,
      selections ?? loraSelectionsFor(version).replaceEnabled(edited.loras),
    );
    conditions = const <LoraSelection>[].forConditions(edited).frozen();
    if (suggestions.appliedParameters case final parameters?) {
      parameterEdits = {
        ...parameterEdits,
        version.parameterKey!: parameters.encode(),
      };
    }
    edit = CreationEdit.parameters;
    return true;
  }

  Future<ModelSwitchOutcome> bindModel(
    ArtworkRepository repository,
    StudioWork work,
    LocalGenerationController computer,
    ArtworkModelTarget target,
    StudioDraft nextDoc,
    CreationParameters nextParameters, {
    required ({int tab, int field}) position,
    required List<StudioPreset> presets,
    required List<Map<String, Object?>> autoAdjusted,
    required bool Function() current,
    required bool Function() attached,
    required bool Function() hasPendingText,
  }) async {
    final previous = _snapshot;
    final sourceProject = repository.store.find(work.image.id);
    final nextEdits = target.applyParameters(parameterEdits, nextParameters);
    final nextLoras = _migrateLoras(work.version(doc, computer));
    final saved = CreationProgress(
      nextDoc.encoded,
      tab: position.tab,
      field: position.field,
      references: references,
      conditions: const <LoraSelection>[].forConditions(conditions).frozen(),
      loraMemory: nextLoras,
      operationVersion: target.workflow.operationVersion,
      mask: mask,
      strict: strictMask,
      parameters: nextEdits,
      binding: target.binding,
    );
    final committed = await repository._saveBinding(
      work,
      saved,
      current: () =>
          current() &&
          _snapshot == previous &&
          repository.store.find(work.image.id) == sourceProject &&
          !computer.busy &&
          !computer.hasJob &&
          target.isPublishedManually(computer),
    );
    if (!committed || !attached()) return targetChanged();

    final pendingText = hasPendingText();
    final newerBinding = binding != previous.binding;
    final newerPrompt = doc != previous.doc;
    final newerParameters = parameterEdits != previous.parameterEdits;
    if (identical(_loraMemory, previous.loras)) {
      _loraMemory = nextLoras;
      if (identical(conditions, previous.conditions)) {
        conditions = saved.conditions!;
      }
    }
    original = nextDoc;
    if (!newerBinding) {
      binding = target.binding;
      operationVersion = target.workflow.operationVersion;
      doc = newerPrompt ? target.reconcile(doc, presets)! : nextDoc;
      parameterEdits = newerParameters
          ? {
              for (final entry in nextEdits.entries)
                if (!previous.parameterEdits.containsKey(entry.key) ||
                    parameterEdits.containsKey(entry.key))
                  entry.key: entry.value,
              for (final entry in parameterEdits.entries)
                if (previous.parameterEdits[entry.key] != entry.value)
                  entry.key: entry.value,
            }
          : nextEdits;
    }
    if (!newerBinding && !newerPrompt && !newerParameters && !pendingText) {
      edit = CreationEdit.parameters;
    }

    final actual = work.version(doc, computer, candidate: binding);
    final parameters = parametersFor(actual);
    if (binding != target.binding ||
        actual.workflow?.operationVersion != target.workflow.operationVersion ||
        parameters == null ||
        !const DeepCollectionEquality().equals(
          parameters.encode(),
          nextParameters.encode(),
        )) {
      return targetChanged();
    }
    return ModelSwitchOutcome.ok(
      parameters: parameters,
      autoAdjusted: autoAdjusted,
      modelId: actual.workflow?.canvas?.model,
      workflowId: actual.workflow?.id,
    );
  }

  ({
    StudioDraft doc,
    Map<String, Map> parameterEdits,
    ModelBinding? binding,
    List<Uint8List> references,
    LocalConditions conditions,
    LoraMemory? loras,
    LocalOperationVersion? operationVersion,
    Uint8List? mask,
    bool strictMask,
  })
  get _snapshot => (
    doc: doc,
    parameterEdits: parameterEdits,
    binding: binding,
    references: references,
    conditions: conditions,
    loras: _loraMemory,
    operationVersion: operationVersion,
    mask: mask,
    strictMask: strictMask,
  );

  static ModelSwitchOutcome targetChanged() => ModelSwitchOutcome.error(
    'target_changed',
    'The artwork target changed before the model switch was confirmed.',
  );
}

class StudioWork {
  StudioWork(
    this.image,
    this.metadata,
    this.record,
    this.draft, {
    this.progress,
  });
  CreationProgress? progress;
  late final recordedConditions = const <LoraSelection>[].forConditions(
    image.computerReceipt?.conditions ?? const LocalConditions(),
  );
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
  bool fixed(StudioWord w) {
    final data = metadata;
    if (data == null || w.field > 1) return false;
    final tags = w.field == 0
        ? [...data.fixedPrefixTags, ...data.fixedSuffixTags]
        : [...data.fixedNegativePrefixTags, ...data.fixedNegativeSuffixTags];
    return tags.expand(PromptAudit.terms).contains(w.normalized);
  }

  Map<String, String> get inpaintTerms => {
    for (final word in draft.words)
      if (word.field.isEven && !word.span.disabled && word.span.complete)
        word.span.raw: word.label,
  };

  LocalImageOrigin origin(
    StudioDraft source, {
    String? project,
    int? revision,
  }) => LocalImageOrigin(
    image.id,
    source.fields[0],
    source.fields[1],
    isPartialInpaint(image),
    project: project,
    revision: revision,
  );

  String get operation {
    if (progress?.mask != null) return 'inpaint';
    if (progress?.references.isNotEmpty == true) return 'img2img';
    final canvas = image.computerReceipt?.canvas;
    if (image.computerReceipt?.composition != null) return 'txt2img';
    if (canvas != null) {
      return canvas.operation == 'txt2img' ? 'txt2img' : 'img2img';
    }
    return metadata?.importableModel == null ? 'img2img' : 'txt2img';
  }

  LocalConditions get conditions => progress?.conditions ?? recordedConditions;

  String? get selected {
    final binding = progress?.binding;
    if (binding != null) return binding.model;
    return image.computerReceipt?.canvas?.model;
  }

  LocalImageModel? versionWorkflow(
    LocalGenerationController computer, {
    ModelBinding? candidate,
  }) {
    final binding = candidate ?? progress?.binding;
    final receipt = image.computerReceipt;
    final canvas = receipt?.canvas;
    if (!computer.connected) return null;
    if (binding != null) {
      return matchWorkflow(computer.models, binding.model, operation);
    }
    if (canvas == null) return null;
    final model = matchWorkflow(computer.models, canvas.model, operation);
    return model;
  }

  ArtworkVersion version(
    StudioDraft changes,
    LocalGenerationController computer, {
    ModelBinding? candidate,
  }) => ArtworkVersion(
    this,
    changes,
    versionWorkflow(computer, candidate: candidate),
    candidate: candidate,
    pairing: computer.pairingTarget,
  );

  ArtworkModelTarget? modelTarget(
    StudioDraft changes,
    LocalGenerationController computer,
    String id,
  ) {
    if (changes.fields.length > 2) return null;
    final previous = version(changes, computer);
    final workflow = matchWorkflow(computer.models, id, operation);
    if (workflow == null) return null;
    final binding = (model: id, workflow: null as String?);
    return ArtworkModelTarget(
      workflow,
      binding,
      previous.parameters,
      version(changes, computer, candidate: binding).parameters!,
    );
  }
}

/// 候选工作流、参数迁移和提示词规则都以作品版本为作用域。
final class ArtworkModelTarget {
  const ArtworkModelTarget(
    this.workflow,
    this.binding,
    this.previousParameters,
    this.parameters,
  );

  final LocalImageModel workflow;
  final ModelBinding binding;
  final CreationParameters? previousParameters;
  final CreationParameters parameters;

  bool isPublishedManually(LocalGenerationController computer) =>
      computer.models.any(
        (model) =>
            model.operationVersion == workflow.operationVersion &&
            workflowDefinitionVersion(model) ==
                workflowDefinitionVersion(workflow),
      );

  ModelChange get change => ModelChange.prepare(previousParameters, parameters);

  ModelSwitchOutcome resolveAgent(ModelSwitchRequest request) =>
      ModelChange.resolveForAgent(
        previousParameters,
        parameters,
        locks: previousParameters?.locks ?? const {},
        request: request,
      );

  StudioDraft? reconcile(
    StudioDraft changes,
    List<StudioPreset> presets, {
    DisplayRecipe? recipe,
    String? selectedModel,
  }) {
    if (recipe != null) {
      if (selectedModel != binding.model &&
          previousParameters?.locks.contains('model') == true) {
        return null;
      }
      for (final (index, role) in ['prompt', 'negative_prompt'].indexed) {
        final text = recipe.prompt(role);
        if (text == null || index >= changes.fields.length) continue;
        final updated = changes.replaceField(index, text);
        if (updated == null) return null;
        changes = updated;
      }
    }
    return changes.reconcile(
      presets,
      studioModel(binding.model, workflow: binding.workflow),
    );
  }

  Map<String, Map> applyParameters(
    Map<String, Map> edits,
    CreationParameters next,
  ) => {...edits, 'computer:${workflow.id}': next.encode()};
}

final class ArtworkVersion {
  ArtworkVersion(
    this.work,
    this.changes,
    this.workflow, {
    ModelBinding? candidate,
    required this.pairing,
  }) : progress = work.progress,
       binding = candidate ?? work.progress?.binding;
  final ModelBinding? binding;
  final CreationProgress? progress;
  final String? pairing;
  String? get modelId =>
      workflow?.operationVersion?.model ?? workflow?.canvas?.model;
  late final LocalConditions conditions = _conditions();
  final StudioWork work;
  final StudioDraft changes;
  late final StudioDraft effective = changes.copy(
    fields: changes.effectiveFields,
  );
  final LocalImageModel? workflow;
  String? get parameterKey =>
      workflow == null ? null : 'computer:${workflow!.id}';

  late final CreationParameters? parameters = _parameters();

  LocalConditions _conditions() {
    final saved = progress?.conditions ?? work.recordedConditions;
    final memory = progress?.loraMemory;
    final target = modelId;
    final peer = pairing;
    if (memory != null && peer != null && target != null) {
      return memory.selections(peer, target).forConditions(saved).frozen();
    }
    final legacy =
        progress != null && memory == null && work.selected == target;
    return (legacy ? saved : const <LoraSelection>[].forConditions(saved))
        .frozen();
  }

  LocalWorkflowDraft _computerDraft() {
    final draft = LocalWorkflowDraft(workflow!);
    final receipt = work.image.computerReceipt;
    final receiptModel = receipt?.modelId ?? receipt?.canvas?.model;
    final receiptOp = receipt?.operation ?? receipt?.canvas?.operation;
    final targetModel =
        workflow!.operationVersion?.model ?? workflow!.canvas?.model;
    final targetOp =
        workflow!.operationVersion?.operation ?? workflow!.canvas?.operation;
    if (receipt != null &&
        receiptModel != null &&
        receiptOp != null &&
        receiptModel == targetModel &&
        receiptOp == targetOp) {
      draft.restore(receipt);
    }
    if (progress?.mask != null) draft.strictMask = progress!.strict;
    draft.conditions = conditions;
    return draft;
  }

  CreationParameters? _parameters() {
    if (workflow == null) return null;
    final current = _computerDraft().parameters;
    final saved = progress?.parameters[parameterKey];
    return saved == null ? current : current.restore(saved);
  }

  bool available(
    LocalGenerationController computer, {
    bool allowWaiting = false,
  }) =>
      workflow != null &&
      (workflow!.selectionError == null ||
          !conditions.isEmpty &&
              workflow!.composition?.combinations.isNotEmpty == true) &&
      (progress?.references.length ?? 0) <= 1 &&
      computer.canvas.conditionConflict(workflow, conditions) == null &&
      (allowWaiting
          ? computer.connected && !computer.restoringConnection
          : computer.canPrepareForeground) &&
      currentDefinition(computer);

  bool currentDefinition(LocalGenerationController computer) {
    final published = work.versionWorkflow(computer);
    return workflow != null &&
        published != null &&
        published.operationVersion == workflow!.operationVersion &&
        workflowDefinitionVersion(published) ==
            workflowDefinitionVersion(workflow!);
  }

  Future<GenerationOutcome> submit(
    ProviderContainer container, {
    required void Function() onSubmitted,
    bool agent = false,
    void Function(GenerationTask)? onTask,
    bool Function()? stillCurrent,
    ComputerWorkflowTarget? boundWorkflow,
  }) async {
    final computer = container.read(localGenerationProvider);
    if (binding != work.progress?.binding ||
        progress != work.progress ||
        !available(computer)) {
      return const GenerationBusy();
    }
    final ComputerWorkflowTarget targetWorkflow;
    try {
      targetWorkflow = boundWorkflow ?? computer.captureWorkflow(workflow!);
    } on FormatException catch (error) {
      return GenerationRejected(error.message);
    }
    return _submitArtwork(
      container,
      work,
      effective,
      targetWorkflow,
      () => request(agent: agent),
      agent: agent,
      onTask: onTask,
      onSubmitted: onSubmitted,
      stillCurrent: () =>
          binding == work.progress?.binding &&
          progress == work.progress &&
          (stillCurrent?.call() ?? true),
    );
  }

  LocalWorkflowRequest request({
    required bool agent,
    CreationParameters? overrides,
    LocalConditions? composition,
  }) {
    final draft = _computerDraft()..applyParameters(overrides ?? parameters!);
    final selected = composition ?? conditions;
    final actualConditions = selected.loras
        .map(LoraSelection.new)
        .withPublishedResources(workflow!.composition)
        .forConditions(selected);
    return draft.snapshot(
      {
        'prompt': effective.fields[0],
        'negative_prompt': effective.fields[1],
        'image': progress?.reference ?? work.image.bytes,
        'mask': progress?.mask,
      },
      agent: agent,
      conditions: actualConditions,
    );
  }
}

/// 局部操作与放大都从选中的版本派生，任务受理后才建立项目。
Future<GenerationOutcome> submitArtworkOperation(
  ProviderContainer container,
  StudioWork work,
  LocalWorkflowRequest request, {
  required void Function(GenerationTask) onTask,
  required ComputerWorkflowTarget workflow,
  required bool Function() stillCurrent,
  bool agent = false,
}) => _submitArtwork(
  container,
  work,
  work.record,
  workflow,
  () => request,
  agent: agent,
  onTask: onTask,
  stillCurrent: stillCurrent,
);

Future<GenerationOutcome> _submitArtwork(
  ProviderContainer container,
  StudioWork work,
  StudioDraft source,
  ComputerWorkflowTarget workflow,
  LocalWorkflowRequest Function() request, {
  required bool agent,
  void Function(GenerationTask)? onTask,
  void Function()? onSubmitted,
  required bool Function() stillCurrent,
}) async {
  final store = container.read(artworkRepositoryProvider).store;
  final entry = store.find(work.image.id);
  final project = entry?.token ?? const Uuid().v4();
  final revision = entry?.revision;
  final computer = container.read(localGenerationProvider);
  final PreparedComputerGeneration prepared;
  try {
    prepared = computer.prepareGeneration(
      request(),
      workflow: workflow,
      source: GenerationSource.artwork,
      origin: work.origin(source, project: project, revision: revision ?? 0),
    );
  } on FormatException catch (error) {
    return GenerationRejected(error.message);
  }
  bool targetCurrent() {
    if (!stillCurrent()) return false;
    final current = store.find(work.image.id);
    return current?.token == entry?.token && current?.revision == revision;
  }

  Future<void>? accepted;
  final task = GenerationTask(
    creation: project,
    onStarted: () {
      if (store.enabled && (entry == null || entry.pending)) {
        accepted = store.accept(work.image, project);
      }
      onSubmitted?.call();
    },
  );
  onTask?.call(task);
  final outcome = await computer.submitPrepared(
    prepared,
    task: task,
    agent: agent,
    stillCurrent: targetCurrent,
  );
  await accepted;
  return outcome;
}
