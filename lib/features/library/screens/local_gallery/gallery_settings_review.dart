import 'package:flutter/material.dart';

import '../../../../infrastructure/gateway/local_image_api.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../creation/application/gallery_settings.dart';
import '../../../model_catalog/workflow_definition.dart';
import '../../data/models/gallery/nai_image_metadata.dart';
import '../../utils/local_gallery_metadata_resolver.dart';

/// 关闭或系统返回均为取消。只在需要舍弃内容或改用其他模型时询问。
Future<({GallerySettings? settings})?> reviewGallerySettings(
  BuildContext context, {
  required LocalGenerationReceipt? receipt,
  required NaiImageMetadata metadata,
  required LocalImageModel? original,
  required List<LocalImageModel> models,
}) async {
  final exact = original == null
      ? null
      : GallerySettings.original(original, receipt!, models);
  if (exact != null && exact.missing.isEmpty) return (settings: exact);
  final l = context.l10n;
  final alternatives = exact == null
      ? models
            .where(
              (model) =>
                  model.canvas?.operation == 'txt2img' &&
                  model.canvas!.bindings.containsKey('prompt') &&
                  WorkflowDefinition.fromModel(model).canRunManually,
            )
            .toList()
      : const <LocalImageModel>[];
  final source =
      receipt?.modelId ?? metadata.model ?? metadata.source ?? l.studio_unknown;
  final reason = exact == null
      ? l.gallery_modelFallback
      : '${l.gallery_notRestored}: ${exact.missing.join(', ')}';
  return showDialog<({GallerySettings? settings})>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(l.gallery_sendSettings),
      content: SizedBox(
        width: 420,
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: alternatives.length + 1,
          itemBuilder: (_, index) {
            if (index == 0) {
              return Text('${l.gallery_metaModel}: $source\n$reason');
            }
            final model = alternatives[index - 1];
            final candidate = GallerySettings.alternative(
              model,
              metadata,
              receipt,
            );
            return ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(model.canvas!.name),
              subtitle: candidate.missing.isEmpty
                  ? null
                  : Text(
                      '${l.gallery_notRestored}: ${candidate.missing.join(', ')}',
                    ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.pop(ctx, (settings: candidate)),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: Text(l.common_cancel),
        ),
        if (hasGalleryMainPrompt(metadata))
          TextButton(
            onPressed: () => Navigator.pop(ctx, (settings: null)),
            child: Text(l.gallery_sendPrompts),
          ),
        if (exact != null)
          FilledButton(
            onPressed: () => Navigator.pop(ctx, (settings: exact)),
            child: Text(l.gallery_restoreCompatible),
          ),
      ],
    ),
  );
}
