import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:nai_launcher/features/generation/data/models/image/image_params.dart';
import 'package:nai_launcher/features/generation/providers/generation/image_upscale_coordinator.dart';
import 'package:nai_launcher/features/generation/providers/generation/image_workflow_controller.dart';
import 'package:nai_launcher/features/generation/providers/generation/novel_ai_upscale_task_provider.dart';
import 'package:nai_launcher/features/generation/providers/image_generation_provider.dart';
import 'package:nai_launcher/features/settings/providers/image_save_settings_provider.dart';

const _coordinatorPath =
    'lib/features/generation/providers/generation/image_upscale_coordinator.dart';

void main() {
  final png = _png(320, 200);
  group('ImageUpscaleCoordinator NovelAI outcomes', () {
    Future<(ImageUpscaleResult, _Harness)> runNovelAi(
      NovelAiUpscaleOutcome outcome,
    ) async {
      final harness = _Harness(source: png, novelAiOutcome: outcome);
      addTearDown(harness.dispose);
      return (await harness.run(), harness);
    }

    test('a completed upscale reports and registers the output size', () async {
      final (result, harness) = await runNovelAi(
        const NovelAiUpscaleCompleted(),
      );

      expect(
        result,
        isA<ImageUpscaleSuccess>()
            .having((success) => success.kind, 'kind', ImageUpscaleKind.novelAi)
            .having((success) => success.width, 'width', 640)
            .having((success) => success.height, 'height', 400),
      );
      expect(harness.registeredWidth, 640);
      expect(harness.registeredHeight, 400);
    });

    test(
      'requests that never ran or failed are not reported as success',
      () async {
        const expectations = {
          NovelAiUpscaleSkipped(NovelAiUpscaleSkipReason.busy):
              ImageUpscaleFailure.busy,
          NovelAiUpscaleSkipped(NovelAiUpscaleSkipReason.unauthenticated):
              ImageUpscaleFailure.authenticationRequired,
          NovelAiUpscaleFailed('图像放大失败: 服务器返回错误: 402'):
              ImageUpscaleFailure.requestFailed,
        };
        for (final MapEntry(key: outcome, value: reason)
            in expectations.entries) {
          final (result, harness) = await runNovelAi(outcome);

          expect(
            result,
            isA<ImageUpscaleRejected>().having(
              (rejected) => rejected.reason,
              'reason',
              reason,
            ),
            reason: '$outcome',
          );
          expect(harness.registrarEvents, isEmpty, reason: '$outcome');
        }
        final (failed, _) = await runNovelAi(
          const NovelAiUpscaleFailed('图像放大失败: 服务器返回错误: 402'),
        );
        expect((failed as ImageUpscaleRejected).detail, '图像放大失败: 服务器返回错误: 402');
      },
    );
  });

  test(
    'the generation page registers with its params, auto-save and source',
    () async {
      final novelAi = _Harness(
        source: png,
        novelAiOutcome: const NovelAiUpscaleCompleted(),
      );
      addTearDown(novelAi.dispose);
      await novelAi.run();

      final registration = novelAi.registrar;
      expect(registration.params?.sourceImage, same(png));
      expect(registration.comparisonSourceImage, same(png));
      expect(registration.saveToLocal, isFalse);
      expect(registration.replaceCurrentDisplay, isTrue);
      expect(registration.embedNaiMetadata, isTrue);
      expect(novelAi.registrarEvents, ['restore', 'register']);
    },
  );
  test('upscale coordinator never decodes full frames', () {
    final source = File(_coordinatorPath).readAsStringSync();

    expect(source, isNot(contains('decodeImage(')));
    expect(source, isNot(contains('package:image/image.dart')));
    expect(source, contains('NaiResolutionAdapter.readImageSize'));
  });
}

final class _Harness {
  _Harness({required Uint8List source, NovelAiUpscaleOutcome? novelAiOutcome})
    : _novelAi = _StubNovelAiUpscaleTask(novelAiOutcome),
      _registrar = _RecordingImageGenerationNotifier() {
    _container = ProviderContainer(
      overrides: [
        generationParamsNotifierProvider.overrideWith(
          () => _StubGenerationParams(ImageParams(sourceImage: source)),
        ),
        imageWorkflowControllerProvider.overrideWith(
          () => _StubWorkflowController(
            const ImageWorkflowState(mode: ImageWorkflowMode.upscale),
          ),
        ),
        novelAiUpscaleTaskProvider.overrideWith(() => _novelAi),
        imageGenerationNotifierProvider.overrideWith(() => _registrar),
        imageSaveSettingsNotifierProvider.overrideWith(
          _StubImageSaveSettings.new,
        ),
      ],
    );
  }

  final _StubNovelAiUpscaleTask _novelAi;
  final _RecordingImageGenerationNotifier _registrar;
  late final ProviderContainer _container;
  Future<ImageUpscaleResult> run() =>
      _container.read(imageUpscaleCoordinatorProvider).runFromGenerationPage();
  int? get registeredWidth => _registrar.width;
  int? get registeredHeight => _registrar.height;
  List<String> get registrarEvents => _registrar.events;
  _RecordingImageGenerationNotifier get registrar => _registrar;
  void dispose() => _container.dispose();
}

final class _StubGenerationParams extends GenerationParamsNotifier {
  _StubGenerationParams(this._params);

  final ImageParams _params;

  @override
  ImageParams build() => _params;
}

final class _StubWorkflowController extends ImageWorkflowController {
  _StubWorkflowController(this._state);

  final ImageWorkflowState _state;

  @override
  ImageWorkflowState build() => _state;
}

final class _StubNovelAiUpscaleTask extends NovelAiUpscaleTaskNotifier {
  _StubNovelAiUpscaleTask(this._outcome);

  final NovelAiUpscaleOutcome? _outcome;

  @override
  Future<NovelAiUpscaleOutcome> execute({
    required Uint8List sourceImage,
    CancelToken? cancelToken,
    required Future<void> Function(Uint8List result) adopt,
  }) async {
    final outcome = _outcome!;
    if (outcome is NovelAiUpscaleCompleted) await adopt(_novelAiUpscaled);
    return outcome;
  }
}

final class _RecordingImageGenerationNotifier extends ImageGenerationNotifier {
  int? width;
  int? height;
  ImageParams? params;
  Uint8List? comparisonSourceImage;
  bool? saveToLocal;
  bool? replaceCurrentDisplay;
  bool? embedNaiMetadata;
  final events = <String>[];

  @override
  ImageGenerationState build() => const ImageGenerationState();

  @override
  Future<void> ensureGenerationHistoryRestored() async {
    events.add('restore');
  }

  @override
  Future<String?> registerExternalImage(
    Uint8List imageBytes, {
    required ImageParams params,
    int? width,
    int? height,
    Uint8List? comparisonSourceImage,
    bool saveToLocal = false,
    String? saveDirectoryPath,
    bool syncToGalleryIndex = true,
    bool addToDisplay = false,
    bool replaceCurrentDisplay = false,
    bool embedNaiMetadata = true,
    String fileNameSuffix = '',
    DateTime? createdAt,
  }) async {
    events.add('register');
    this.width = width;
    this.height = height;
    this.params = params;
    this.comparisonSourceImage = comparisonSourceImage;
    this.saveToLocal = saveToLocal;
    this.replaceCurrentDisplay = replaceCurrentDisplay;
    this.embedNaiMetadata = embedNaiMetadata;
    return null;
  }
}

final class _StubImageSaveSettings extends ImageSaveSettingsNotifier {
  @override
  ImageSaveSettings build() => const ImageSaveSettings();
}

final _novelAiUpscaled = _png(640, 400);

Uint8List _png(int width, int height) =>
    Uint8List.fromList(img.encodePng(img.Image(width: width, height: height)));
