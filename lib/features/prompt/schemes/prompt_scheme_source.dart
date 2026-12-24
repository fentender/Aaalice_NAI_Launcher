import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../library/data/models/gallery/nai_image_metadata.dart';
import '../../library/data/services/image_metadata_service.dart';
import '../../library/data/services/metadata/comfy_generation_metadata.dart';
import '../../generation/providers/generation/generation_models.dart';
import '../../generation/providers/generation/local_workflow_draft.dart';
import '../domain/studio_draft.dart';
import '../../library/utils/recorded_studio_draft.dart';
import 'prompt_scheme_store.dart';

bool hasSchemePrompt(StudioDraft draft) =>
    draft.fields.any((field) => field.trim().isNotEmpty);

/// 保存动作在打开面板前冻结所选成图及其同批候选。
class PromptSchemeSource {
  const PromptSchemeSource({
    required this.draft,
    this.suggestedName = '',
    this.images = const [],
    this.cover = 0,
    this.record,
    this.result,
    this.workflow,
    this.characters = const [],
    this.useCoords = false,
  });

  static Future<PromptSchemeSource?> fromResult(
    GeneratedImage image, {
    List<GeneratedImage> batch = const [],
    String name = '',
  }) async {
    final receipt = image.computerReceipt;
    final record = receipt != null
        ? ComfyGenerationMetadata.fromReceipt(receipt)
        : image.metadata ??
              await ImageMetadataService().getMetadataFromBytes(image.bytes);
    if (record == null) return null;
    final draft = receipt == null
        ? recordedStudioDraft(image, record)
        : StudioDraft([record.prompt, record.negativePrompt]);
    if (!hasSchemePrompt(draft)) return null;
    final candidates = batch.where((item) => item.canSave).toList();
    final cover = candidates.indexOf(image);
    return PromptSchemeSource(
      draft: draft,
      suggestedName: name,
      images: (cover == -1 ? [image] : candidates)
          .map(schemeResultImage)
          .toList(),
      cover: cover == -1 ? 0 : cover,
      result: image,
      record: record,
      workflow: receipt == null
          ? null
          : (
              id: receipt.modelId ?? receipt.canvas?.model ?? '',
              name: receipt.canvas?.name ?? receipt.modelId ?? '',
              values: {
                for (final entry in receipt.inputs.entries)
                  if (receipt.canvas?.bindings.containsValue(entry.key) !=
                          true &&
                      (entry.value is num ||
                          entry.value is bool ||
                          entry.value is String))
                    entry.key: entry.value,
              },
              outputs: receipt.outputs,
              seed: receipt.seed,
              modelId: receipt.operationVersion?.model ?? receipt.modelId,
              operation:
                  receipt.operationVersion?.operation ?? receipt.operation,
              revision: receipt.operationVersion?.revision,
            ),
      characters: record.characterInfos,
      useCoords: record.characterUseCoords ?? false,
    );
  }

  final StudioDraft draft;
  final String suggestedName;
  final List<SchemeImageSource> images;
  final int cover;
  final NaiImageMetadata? record;
  final GeneratedImage? result;
  final LocalWorkflowParameters? workflow;
  final List<CharacterPromptInfo> characters;
  final bool useCoords;

  bool get hasParameters =>
      workflow != null ||
      record?.model != null ||
      record?.width != null ||
      record?.steps != null ||
      record?.scale != null ||
      record?.sampler != null ||
      record?.seed != null;

  String suggestedTitle(String fallback) {
    if (suggestedName.trim().isNotEmpty) return suggestedName;
    final word = draft.words.firstOrNull?.label;
    return word == null ? fallback : String.fromCharCodes(word.runes.take(36));
  }

  PromptScheme create({
    required String id,
    required String name,
    required Set<String> categories,
    required bool includeParameters,
  }) {
    final metadata = record;
    // 方案仅保存可复用参数，避免把源图、参考图或原始元数据再次存入库存。
    final settings = !includeParameters || metadata == null
        ? null
        : NaiImageMetadata(
            model: metadata.model,
            source: metadata.source,
            software: metadata.software,
            originalPrompt: metadata.modelMode == null
                ? null
                : metadata.originalPrompt,
            width: metadata.width ?? result?.width,
            height: metadata.height ?? result?.height,
            steps: metadata.steps,
            scale: metadata.scale,
            cfgRescale: metadata.cfgRescale,
            sampler: metadata.sampler,
            noiseSchedule: metadata.noiseSchedule,
            seed: metadata.seed,
            smea: metadata.smea,
            smeaDyn: metadata.smeaDyn,
            varietyPlus: metadata.varietyPlus,
          );
    final snapshot = StudioDraft(
      draft.effectiveFields,
      libraryId: draft.libraryId,
      groupKeys: draft.groupKeys,
      categories: draft.categories,
    );
    return PromptScheme(
      id: id,
      name: name,
      draft: snapshot,
      categories: Set.unmodifiable(categories),
      settings: settings,
      workflow: includeParameters ? workflow : null,
      characters: List.unmodifiable(characters),
      useCoords: useCoords,
    );
  }
}

class SchemeSourceImage extends StatelessWidget {
  const SchemeSourceImage(this.source, {super.key});
  final SchemeImageSource source;

  @override
  Widget build(BuildContext context) =>
      _SchemeSourceImageLoader(source, key: ObjectKey(source));
}

class _SchemeSourceImageLoader extends StatefulWidget {
  const _SchemeSourceImageLoader(this.source, {super.key});
  final SchemeImageSource source;

  @override
  State<_SchemeSourceImageLoader> createState() =>
      _SchemeSourceImageLoaderState();
}

class _SchemeSourceImageLoaderState extends State<_SchemeSourceImageLoader> {
  late final _bytes = widget.source.readBytes();

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _bytes,
    builder: (context, snapshot) {
      if (snapshot.hasError) return const Icon(Icons.broken_image_outlined);
      if (snapshot.data case final data?) {
        return Image.memory(
          Uint8List.fromList(data),
          fit: BoxFit.cover,
          cacheWidth: 180,
        );
      }
      return const SizedBox.expand();
    },
  );
}
