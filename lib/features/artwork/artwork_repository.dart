import 'package:uuid/uuid.dart';
import 'creation_store.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../generation/data/datasources/remote/local_image_api.dart';
import '../prompt/data/models/fixed_tag/fixed_tag_usage_snapshot.dart';
import '../gallery/data/models/gallery/nai_image_metadata.dart';
import '../generation/data/models/image/image_params.dart';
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
    if (canvas != null) {
      return canvas.operation == 'txt2img' ? 'txt2img' : 'img2img';
    }
    return metadata?.importableModel == null ? 'img2img' : 'txt2img';
  }

  String? get selected {
    final binding = progress?.binding;
    if (binding != null) return binding.workflow == null ? '' : binding.model;
    return image.computerReceipt?.canvas?.model ??
        (metadata?.importableModel == null ? null : '');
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
      return matchWorkflow(
        computer,
        binding.model,
        operation,
        preferred: binding.workflow,
      );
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
  String get parameterKey => workflow == null
      ? 'novel:${base?.model}:${base?.action.name}'
      : 'computer:${workflow!.id}';

  late final ImageParams? base = _novel();
  late final CreationParameters? parameters = _parameters();
  late final ImageParams? novel = base == null
      ? null
      : parameters!.applyTo(base!);

  LocalWorkflowDraft _computerDraft() {
    final draft = LocalWorkflowDraft(workflow!);
    final receipt = work.image.computerReceipt;
    if (receipt != null && receipt.workflow == workflow!.id) {
      draft.restore(receipt);
    }
    if (progress?.mask != null) draft.strictMask = progress!.strict;
    return draft;
  }

  CreationParameters? _parameters() {
    final cloud = base;
    final current = workflow != null
        ? _computerDraft().parameters
        : cloud == null
        ? null
        : CreationParameters.cloud(
            cloud,
            count: cloud.nSamples,
            fixedSize: progress?.mask != null,
          );
    if (current == null) return null;
    final saved = progress?.parameters[parameterKey];
    return saved == null ? current : current.restore(saved);
  }

  ImageParams? _novel() {
    if (binding?.workflow != null || workflow != null) return null;
    var base = effective.novelVersion(work.image, work.metadata);
    if (binding case final target?) {
      base =
          base?.copyWith(model: target.model) ??
          ImageParams(
            model: target.model,
            prompt: effective.fields[0],
            negativePrompt: effective.fields[1],
          );
      if (work.operation == 'img2img') {
        base = base.copyWith(
          action: ImageGenerationAction.img2img,
          sourceImage: progress?.reference ?? work.image.bytes,
        );
      }
    }
    if (progress?.mask != null) {
      return base?.copyWith(
        action: ImageGenerationAction.infill,
        sourceImage: work.image.bytes,
        maskImage: progress!.mask,
        width: work.image.width,
        height: work.image.height,
      );
    }
    if (progress?.reference != null) {
      return base?.copyWith(
        action: ImageGenerationAction.img2img,
        sourceImage: progress!.reference,
      );
    }
    return base;
  }

  FixedTagUsageSnapshot get fixed =>
      work.metadata?.fixedTagUsageSnapshot ?? const FixedTagUsageSnapshot();

  bool available(LocalGenerationController computer, bool generating) =>
      (workflow != null || novel != null) &&
      (progress?.references.length ?? 0) <= 1 &&
      !computer.busy &&
      !computer.hasJob &&
      !generating &&
      workflow == work.versionWorkflow(computer);

  Future<GenerationOutcome> submit(
    ProviderContainer container, {
    required Future<bool> Function(ImageParams params) confirmCost,
    required void Function() onSubmitted,
    bool agent = false,
    void Function(GenerationTask)? onTask,
  }) async {
    final cloud = novel;
    if (cloud != null && !await confirmCost(cloud)) {
      return const GenerationCancelledBeforeStart();
    }
    final computer = container.read(localGenerationProvider);
    if (binding != work.progress?.binding ||
        progress != work.progress ||
        !available(
          computer,
          container.read(imageGenerationNotifierProvider).isBusy,
        )) {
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
      cloud == null ? GenerationChannel.computer : GenerationChannel.novelAI,
      onStarted: started,
      creation: project,
    );
    onTask?.call(task);
    final outcome = cloud == null
        ? await computer.generateFromArtwork(
            _request,
            origin: work.origin(
              effective,
              project: project,
              revision: revision,
            ),
            task: task,
            agent: agent,
          )
        : await container
              .read(imageGenerationNotifierProvider.notifier)
              .generateArtwork(cloud, fixed, task: task);
    await accepted;
    // 电脑收取时按持久化的来源登记，包括重启后重试的任务。
    if (cloud != null &&
        outcome is GenerationRunCompleted &&
        outcome.images.isNotEmpty) {
      await store.append(image.id, project, revision, outcome.images);
    }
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
    GenerationChannel.computer,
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
