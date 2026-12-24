import 'package:uuid/uuid.dart';
import 'creation_store.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../generation/data/datasources/remote/local_image_api.dart';
import '../generation/data/datasources/remote/local_composition.dart';
import '../gallery/data/models/gallery/nai_image_metadata.dart';
import '../gallery/services/generation_history_storage_service.dart';
import '../generation/providers/image_generation_provider.dart';
import '../gallery/providers/generation/generated_image_metadata_provider.dart';
import '../generation/providers/generation/local_generation_controller.dart';
import '../generation/providers/generation/local_workflow_draft.dart';
import '../generation/providers/generation/creation_parameters.dart';
import 'studio_draft.dart';
import '../model_catalog/model_selection.dart';

final artworkRepositoryProvider = Provider(ArtworkRepository.new);

/// 以图片身份恢复创作进度，生成页的配置始终由画布持有。
final class ArtworkRepository {
  ArtworkRepository(this.ref);
  final Ref ref;

  CreationStore get store =>
      ref.read(generationHistoryStorageServiceProvider).creations;

  Future<StudioWork> load(GeneratedImage image) async {
    final data = await ref.read(generatedImageMetadataProvider(image).future);
    final record = StudioDraft.record(image, data);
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
  late final recordedConditions =
      image.computerReceipt?.conditions ?? const LocalConditions();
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
    StudioDraft.partial(image),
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
    if (binding != null) return binding.workflow == null ? null : binding.model;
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
      if (binding.workflow == null) return null;
      final selected = matchWorkflow(
        computer,
        binding.model,
        operation,
        preferred: binding.workflow,
      );
      final stored = progress?.operationVersion;
      if (candidate == null &&
          stored?.operation == operation &&
          stored != selected?.operationVersion) {
        return null;
      }
      return selected;
    }
    if (canvas == null) return null;
    final model = matchWorkflow(
      computer,
      canvas.model,
      operation,
      preferred: receipt!.workflow,
    );
    if (operation == canvas.operation && model?.id != receipt.workflow) {
      return null;
    }
    if (operation == canvas.operation && receipt.composition != null) {
      return computer.receiptWorkflow(receipt);
    }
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
  );
}

final class ArtworkVersion {
  ArtworkVersion(
    this.work,
    this.changes,
    this.workflow, {
    ModelBinding? candidate,
  }) : progress = work.progress,
       binding = candidate ?? work.progress?.binding;
  final ModelBinding? binding;
  final CreationProgress? progress;
  final StudioWork work;
  final StudioDraft changes;
  late final StudioDraft effective = changes.copy(
    fields: changes.effectiveFields,
  );
  final LocalImageModel? workflow;
  String? get parameterKey =>
      workflow == null ? null : 'computer:${workflow!.id}';

  late final CreationParameters? parameters = _parameters();

  LocalWorkflowDraft _computerDraft() {
    final draft = LocalWorkflowDraft(workflow!);
    final receipt = work.image.computerReceipt;
    if (receipt != null && receipt.workflow == workflow!.id) {
      draft.restore(receipt);
    }
    if (progress?.mask != null) draft.strictMask = progress!.strict;
    draft.conditions = work.conditions;
    return draft;
  }

  CreationParameters? _parameters() {
    if (workflow == null) return null;
    final current = _computerDraft().parameters;
    final saved = progress?.parameters[parameterKey];
    return saved == null ? current : current.restore(saved);
  }

  bool available(LocalGenerationController computer) =>
      workflow != null &&
      (progress?.references.length ?? 0) <= 1 &&
      computer.conditionConflict(workflow, work.conditions) == null &&
      !computer.busy &&
      !computer.hasJob &&
      workflow == work.versionWorkflow(computer);

  Future<GenerationOutcome> submit(
    ProviderContainer container, {
    required void Function() onSubmitted,
    bool agent = false,
    void Function(GenerationTask)? onTask,
  }) async {
    final computer = container.read(localGenerationProvider);
    if (binding != work.progress?.binding ||
        progress != work.progress ||
        !available(computer)) {
      return const GenerationBusy();
    }
    final image = work.image;
    final store = container.read(artworkRepositoryProvider).store;
    final entry = store.find(image.id);
    final project = entry?.token ?? const Uuid().v4();
    final revision = entry?.revision ?? 0;
    Future<void>? accepted;
    void started() {
      if (store.enabled && (entry == null || entry.pending)) {
        accepted = store.accept(image, project);
      }
      onSubmitted();
    }

    final task = GenerationTask(
      onStarted: started,
      creation: project,
    );
    onTask?.call(task);
    final outcome = await computer.generateFromArtwork(
      _request,
      origin: work.origin(effective, project: project, revision: revision),
      task: task,
      agent: agent,
    );
    await accepted;
    return outcome;
  }

  LocalWorkflowRequest _request() {
    final draft = _computerDraft()..applyParameters(parameters!);
    return draft.snapshot({
      'prompt': effective.fields[0],
      'negative_prompt': effective.fields[1],
      'image': progress?.reference ?? work.image.bytes,
      'mask': progress?.mask,
    });
  }
}

/// 局部操作与放大都从选中的版本派生，任务受理后才建立项目。
Future<GenerationOutcome> submitArtworkOperation(
  ProviderContainer container,
  StudioWork work,
  LocalWorkflowRequest request, {
  required void Function(GenerationTask) onTask,
  bool agent = false,
}) async {
  final store = container.read(artworkRepositoryProvider).store;
  final entry = store.find(work.image.id);
  final project = entry?.token ?? const Uuid().v4();
  Future<void>? accepted;
  final task = GenerationTask(
    creation: project,
    onStarted: () {
      if (store.enabled && (entry == null || entry.pending)) {
        accepted = store.accept(work.image, project);
      }
    },
  );
  onTask(task);
  final outcome = await container
      .read(localGenerationProvider)
      .generateFromArtwork(
        () => request,
        origin: work.origin(
          work.record,
          project: project,
          revision: entry?.revision ?? 0,
        ),
        task: task,
        agent: agent,
      );
  await accepted;
  return outcome;
}
