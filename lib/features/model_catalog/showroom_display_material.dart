import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import '../../core/utils/decoded_image_size.dart';
import '../../infrastructure/gateway/local_image_api.dart';
import '../generation/providers/generation/generation_models.dart';
import 'model_catalog.dart';
import 'model_selection.dart';

class ShowroomDisplayMaterial {
  ShowroomDisplayMaterial.existing(Map source, {this.originSlot})
    : sample = source,
      work = null,
      workKey = null,
      alignment = alignmentOf(source);
  ShowroomDisplayMaterial.local(GeneratedImage image, {this.workKey})
    : work = image,
      sample = null,
      originSlot = null,
      alignment = Alignment.center;

  final Map? sample;
  final GeneratedImage? work;
  final String? workKey;
  final int? originSlot;
  Alignment alignment;

  String? get identityKey {
    if (workKey != null) return workKey;
    if (work != null) return work!.filePath ?? work!.id;
    return sample?['image'] as String?;
  }

  static Alignment alignmentOf(Map slot) => Alignment(
    (slot['x'] as num?)?.toDouble() ?? 0,
    (slot['y'] as num?)?.toDouble() ?? 0,
  );

  static ShowroomDisplayMaterial? defaultScene(ShowroomModel model, int scene) {
    final fallback = model.defaultSampleFor(scene);
    return fallback == null ? null : ShowroomDisplayMaterial.existing(fallback);
  }

  static List<ShowroomDisplayMaterial?> openDraft(ShowroomModel model) => [
    for (var i = 0; i < 3; i++)
      if (model.featured.elementAtOrNull(i) case final Map slot)
        ShowroomDisplayMaterial.existing(slot, originSlot: i)
      else
        defaultScene(model, i),
    for (var i = 3; i < model.featured.length; i++)
      if (model.featured[i] case final Map slot)
        ShowroomDisplayMaterial.existing(slot, originSlot: i),
  ];

  static bool isDefaultScene(
    ShowroomModel model,
    int scene,
    ShowroomDisplayMaterial? material,
  ) {
    if (scene < 0 || scene >= 3) return false;
    if (material == null) return true;
    final fallback = model.defaultSampleFor(scene);
    return material.work == null &&
        material.alignment == Alignment.center &&
        fallback != null &&
        material.sample?['image'] == fallback['image'];
  }

  /// 展图必须能用当前模型的对应能力重放，并保持版本约束；浏览作品仍按生成归属判断。
  static bool accepts(ShowroomModel model, GeneratedImage image) =>
      _sourceFor(model, image) != null;

  static ({LocalGenerationReceipt receipt, LocalImageModel workflow})?
  _sourceFor(ShowroomModel model, GeneratedImage image) {
    if (!image.canUseAsGenerationInput) return null;
    final receipt = image.computerReceipt;
    final canvas = receipt?.canvas;
    final opModel = receipt?.modelId ?? canvas?.model;
    final op = receipt?.operation ?? canvas?.operation;
    if (receipt == null ||
        opModel != model.id ||
        op == null ||
        op == 'upscale') {
      return null;
    }
    final expectedVersion = receipt.operationVersion;
    for (final workflow in model.workflows) {
      if (workflow.canvas?.operation != op) continue;
      if (expectedVersion != null &&
          workflow.operationVersion != expectedVersion) {
        continue;
      }
      if (expectedVersion == null &&
          receipt.workflow != null &&
          workflow.id != receipt.workflow) {
        continue;
      }
      return (receipt: receipt, workflow: workflow);
    }
    return null;
  }

  static Future<List<Map<String, Object>?>> encodeSlots(
    ShowroomModel model,
    String connectionCode,
    List<ShowroomDisplayMaterial?> positions,
  ) async => [
    for (var scene = 0; scene < 3; scene++)
      if (isDefaultScene(model, scene, positions[scene]))
        null
      else
        await positions[scene]!._encode(model, connectionCode),
    for (final material in positions.skip(3).nonNulls)
      await material._encode(model, connectionCode),
  ];

  Future<Map<String, Object>> _encode(ShowroomModel model, String code) async {
    final offset = {'x': alignment.x, 'y': alignment.y};
    final image = work;
    if (image == null) {
      final slot = originSlot ?? model.featured.indexOf(sample);
      if (slot >= 0 && slot < model.featured.length) {
        return {...offset, 'slot': slot};
      }
      return {...offset, 'image': sample!['image'] as String};
    }
    final source = _sourceFor(model, image);
    if (source == null) {
      throw const FormatException('该作品不符合当前模型的展图条件');
    }
    final (:receipt, :workflow) = source;
    final recipe = DisplayRecipe.fromReceipt(receipt, workflow, code);
    // 先在设备上只导出缩放后的像素，避免把源 PNG 的提示词、工作流和路径带到电脑。
    final data = await _displayPng(image.bytes);
    final version = workflow.operationVersion;
    return {
      ...offset,
      'model_id': version?.model ?? model.id,
      'operation': version?.operation ?? workflow.canvas!.operation,
      if (version != null) 'revision': version.revision,
      'inputs': recipe.inputs,
      'data': base64Encode(data),
    };
  }
}

Future<Uint8List> _displayPng(Uint8List bytes) async {
  final size = DecodedImageSize.readHeader(bytes);
  if (size == null) throw const FormatException('Invalid image');
  final (width, height) = size;
  final codec = await ui.instantiateImageCodec(
    bytes,
    targetWidth: width >= height ? 960 : null,
    targetHeight: height > width ? 960 : null,
    allowUpscaling: false,
  );
  try {
    final frame = await codec.getNextFrame();
    try {
      final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) throw const FormatException('Invalid image');
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      frame.image.dispose();
    }
  } finally {
    codec.dispose();
  }
}
