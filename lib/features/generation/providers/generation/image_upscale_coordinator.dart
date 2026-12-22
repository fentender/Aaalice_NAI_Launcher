import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/utils/app_logger.dart';
import '../../utils/nai_resolution_adapter.dart';
import '../../data/models/image/image_params.dart';
import '../image_generation_provider.dart';
import '../../../settings/providers/image_save_settings_provider.dart';
import 'novel_ai_upscale_task_provider.dart';

final imageUpscaleCoordinatorProvider = Provider(ImageUpscaleCoordinator.new);

enum ImageUpscaleKind { novelAi }

enum ImageUpscaleFailure {
  sourceMissing,
  sourceDecodeFailed,
  noResult,

  /// 同一后端已有放大在进行。
  busy,
  authenticationRequired,

  /// 请求已发出但失败，detail 携带服务端或连接错误。
  requestFailed,
}

sealed class ImageUpscaleResult {
  const ImageUpscaleResult();
}

final class ImageUpscaleSuccess extends ImageUpscaleResult {
  const ImageUpscaleSuccess({required this.kind, this.width, this.height});
  final ImageUpscaleKind kind;
  final int? width;
  final int? height;
}

final class ImageUpscaleRejected extends ImageUpscaleResult {
  const ImageUpscaleRejected(this.reason, {this.detail});
  final ImageUpscaleFailure reason;
  final String? detail;
}

final class ImageUpscaleRequest {
  const ImageUpscaleRequest({required this.source, this.cancelToken});
  final CancelToken? cancelToken;
  final Uint8List source;
}

/// 后端产出的放大结果，由调用方决定如何登记。
final class ImageUpscaleOutput {
  const ImageUpscaleOutput({
    required this.bytes,
    required this.kind,
    this.width,
    this.height,
  });
  final Uint8List bytes;
  final ImageUpscaleKind kind;
  final int? width;
  final int? height;
}

typedef ImageUpscaleAdopter = Future<void> Function(ImageUpscaleOutput output);

/// NovelAI 负责计费请求，调用方负责登记。
base class ImageUpscaleCoordinator {
  ImageUpscaleCoordinator(this.ref);

  static const _logTag = 'Img2Img-Upscale';
  final Ref ref;

  /// 生成页入口：放大页面里的源图，并按页面参数与自动保存设置登记结果。
  Future<ImageUpscaleResult> runFromGenerationPage() async {
    final params = ref.read(generationParamsNotifierProvider);
    final source = params.sourceImage;
    if (source == null) {
      AppLogger.w('Start requested but source image is missing', _logTag);
      return const ImageUpscaleRejected(ImageUpscaleFailure.sourceMissing);
    }
    AppLogger.i('Start requested: ${_sourceSummary(params, source)}', _logTag);
    return execute(
      ImageUpscaleRequest(source: source),
      adopt: (output) => _adoptOnGenerationPage(output, params, source),
    );
  }

  Future<ImageUpscaleResult> execute(
    ImageUpscaleRequest request, {
    required ImageUpscaleAdopter adopt,
  }) async {
    return _runNovelAi(request, adopt);
  }

  Future<ImageUpscaleResult> _runNovelAi(
    ImageUpscaleRequest request,
    ImageUpscaleAdopter adopt,
  ) async {
    int? width;
    int? height;
    final outcome = await ref
        .read(novelAiUpscaleTaskProvider.notifier)
        .execute(
          sourceImage: request.source,
          cancelToken: request.cancelToken,
          adopt: (bytes) {
            final size = NaiResolutionAdapter.readImageSize(bytes);
            width = size?.$1;
            height = size?.$2;
            return adopt(
              ImageUpscaleOutput(
                bytes: bytes,
                kind: ImageUpscaleKind.novelAi,
                width: width,
                height: height,
              ),
            );
          },
        );
    return switch (outcome) {
      NovelAiUpscaleCompleted() => ImageUpscaleSuccess(
        kind: ImageUpscaleKind.novelAi,
        width: width,
        height: height,
      ),
      NovelAiUpscaleSkipped(reason: NovelAiUpscaleSkipReason.busy) =>
        const ImageUpscaleRejected(ImageUpscaleFailure.busy),
      NovelAiUpscaleSkipped(reason: NovelAiUpscaleSkipReason.unauthenticated) =>
        const ImageUpscaleRejected(ImageUpscaleFailure.authenticationRequired),
      NovelAiUpscaleFailed(:final message) => ImageUpscaleRejected(
        ImageUpscaleFailure.requestFailed,
        detail: message,
      ),
    };
  }

  Future<void> _adoptOnGenerationPage(
    ImageUpscaleOutput output,
    ImageParams params,
    Uint8List source,
  ) async {
    final generation = ref.read(imageGenerationNotifierProvider.notifier);
    // Persisting before startup restore completes would evict older records.
    await generation.ensureGenerationHistoryRestored();
    final saveSettings = ref.read(imageSaveSettingsNotifierProvider);
    await generation.registerExternalImage(
      output.bytes,
      params: params,
      width: output.width,
      height: output.height,
      comparisonSourceImage: source,
      saveToLocal: saveSettings.autoSave,
      replaceCurrentDisplay: true,
      embedNaiMetadata: true,
    );
  }

  static String _sourceSummary(ImageParams params, Uint8List source) =>
      'sourceBytes=${source.length}, paramsSize=${params.width}x${params.height}, action=${params.action.name}, model=${params.model}';
}
