import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/features/library/data/services/metadata/unified_metadata_parser.dart';
import 'package:nai_launcher/shared/utils/internal_drag_protocol.dart';
import 'package:nai_launcher/features/library/services/dropped_image_inspector.dart';
import 'package:nai_launcher/app/composition/drop/global_drop_action_coordinator.dart';
import 'package:nai_launcher/app/composition/drop/image_destination_dialog.dart';

import '../../../helpers/novelai_exif_fixture.dart';
import '../../../helpers/novelai_jpeg_layout_fixture.dart';
import '../../../helpers/novelai_webp_layout_fixture.dart';
import '../../../helpers/webp_metadata_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('GlobalDropHandler', () {
    test('plain PNG has no importable dropped-image metadata', () async {
      final metadata = await detectImportableDroppedImageMetadata(
        'clipboard_image.png',
        Uint8List.fromList(_transparentPngBytes),
      );

      expect(metadata, isNull);
    });

    test('ordinary PNG text is not reported as a parse failure', () async {
      final bytes = UnifiedMetadataParser.embedTextChunkOnly(
        Uint8List.fromList(_transparentPngBytes),
        'Software',
        'Example image editor',
      );

      final detection = await detectDroppedImageMetadata('edited.png', bytes);

      expect(detection.metadata, isNull);
      expect(detection.parseError, isNull);
    });

    test('malformed generation metadata reports a parse failure', () async {
      final bytes = UnifiedMetadataParser.embedTextChunkOnly(
        Uint8List.fromList(_transparentPngBytes),
        'Comment',
        'unparseable payload',
      );

      final detection = await detectDroppedImageMetadata(
        'broken_metadata.png',
        bytes,
      );

      expect(detection.metadata, isNull);
      expect(detection.parseError, contains('from 1 fields'));
    });

    test('an incomplete PNG prefix keeps the text diagnosis', () async {
      Future<String?> prefixParseError(String keyword, String text) async {
        final png = UnifiedMetadataParser.embedTextChunkOnly(
          Uint8List.fromList(_transparentPngBytes),
          keyword,
          text,
        );
        final idatTypeOffset = _indexOfBytes(png, ascii.encode('IDAT'));
        final detection = await detectDroppedImageMetadata(
          'opened_discord_image.webp',
          Uint8List.fromList(const [0x52, 0x49, 0x46, 0x46]),
          metadataBytes: Uint8List.fromList(png.sublist(0, idatTypeOffset - 4)),
        );
        return detection.parseError;
      }

      expect(
        await prefixParseError('Software', 'Example image editor'),
        isNull,
      );
      expect(
        await prefixParseError('Comment', 'unparseable payload'),
        contains('from 1 fields'),
      );
    });

    test(
      'reads metadata from an incomplete PNG prefix beside WebP display bytes',
      () async {
        var pngBytes = Uint8List.fromList(_transparentPngBytes);
        pngBytes = UnifiedMetadataParser.embedTextChunkOnly(
          pngBytes,
          'Software',
          'NovelAI',
        );
        pngBytes = UnifiedMetadataParser.embedTextChunkOnly(
          pngBytes,
          'Source',
          'NovelAI Diffusion V4.5 4BDE2A90',
        );
        pngBytes = UnifiedMetadataParser.embedTextChunkOnly(
          pngBytes,
          'Description',
          'discord metadata prompt',
        );
        pngBytes = UnifiedMetadataParser.embedTextChunkOnly(
          pngBytes,
          'Comment',
          '{"prompt":"discord metadata prompt","uc":"bad hands",'
              '"seed":123,"width":832,"height":1216}',
        );
        final idatTypeOffset = _indexOfBytes(pngBytes, const [
          0x49,
          0x44,
          0x41,
          0x54,
        ]);
        final metadataPrefix = Uint8List.fromList(
          pngBytes.sublist(0, idatTypeOffset - 4),
        );

        final metadata = await detectImportableDroppedImageMetadata(
          'opened_discord_image.webp',
          Uint8List.fromList(const [0x52, 0x49, 0x46, 0x46]),
          metadataBytes: metadataPrefix,
        );

        expect(metadata, isNotNull);
        expect(metadata!.prompt, 'discord metadata prompt');
        expect(metadata.negativePrompt, 'bad hands');
        expect(metadata.seed, 123);
      },
    );

    test(
      'reads NovelAI stealth metadata directly from lossless WebP',
      () async {
        final metadata = await detectImportableDroppedImageMetadata(
          'discord_image.webp',
          base64Decode(_losslessStealthWebpBase64),
          inspectOtherContainerStealth: true,
        );

        expect(metadata, isNotNull);
        expect(metadata!.prompt, 'discord stealth prompt');
        expect(metadata.negativePrompt, 'bad hands');
        expect(metadata.seed, 987654321);
      },
    );

    test(
      'a local WebP whose EXIF was rewritten falls back to the stealth payload',
      () async {
        final detection = await detectDroppedImageMetadata(
          'local_original.webp',
          novelAiLayoutWebp(exif: rewrittenCameraExif()),
        );

        expect(detection.parseError, isNull);
        expect(detection.metadata?.prompt, novelAiStealthPrompt);
        expect(detection.metadata?.source, novelAiV45FullSource);
      },
    );

    test('a PNG prefix that carries only eXIf still yields metadata', () async {
      final derived = UnifiedMetadataParser.copySupportedMetadata(
        source: novelAiLayoutJpeg(
          exifTiffs: [
            novelAiExif(
              userComment: asciiUserComment(
                novelAiEnvelopeJson(prompt: 'derived png prompt', seed: 77),
              ),
            ),
          ],
        ),
        targetPng: Uint8List.fromList(_transparentPngBytes),
      );
      final idatTypeOffset = _indexOfBytes(derived, const [
        0x49,
        0x44,
        0x41,
        0x54,
      ]);

      final metadata = await detectImportableDroppedImageMetadata(
        'opened_discord_image.webp',
        Uint8List.fromList(const [0x52, 0x49, 0x46, 0x46]),
        metadataBytes: Uint8List.fromList(
          derived.sublist(0, idatTypeOffset - 4),
        ),
      );

      expect(metadata?.prompt, 'derived png prompt');
      expect(metadata?.seed, 77);
    });

    test('a dropped JPEG reads the NovelAI EXIF UserComment', () async {
      final detection = await detectDroppedImageMetadata(
        'discord_original.jpg',
        novelAiLayoutJpeg(
          exifTiffs: [
            novelAiExif(
              userComment: asciiUserComment(
                novelAiEnvelopeJson(prompt: 'jpeg drop prompt', seed: 41),
              ),
            ),
          ],
        ),
        inspectOtherContainerStealth: true,
      );

      expect(detection.parseError, isNull);
      expect(detection.metadata?.prompt, 'jpeg drop prompt');
      expect(detection.metadata?.seed, 41);
      expect(detection.metadata?.source, novelAiV45FullSource);
    });

    test(
      'a complete remote WebP original is parsed beside preview bytes',
      () async {
        final original = novelAiLayoutWebp(
          exif: novelAiExif(
            userComment: asciiUserComment(
              novelAiEnvelopeJson(prompt: 'remote exif prompt', seed: 31),
            ),
          ),
        );

        final metadata = await detectImportableDroppedImageMetadata(
          'discord_original.webp',
          buildNovelAiWebpFixture(),
          metadataBytes: original,
        );

        expect(metadata?.prompt, 'remote exif prompt');
        expect(metadata?.seed, 31);
      },
    );

    test('only image-consuming destinations require original bytes', () {
      expect(
        {
          for (final destination in ImageDestination.values)
            destination: imageDestinationRequiresOriginalBytes(destination),
        },
        {
          ImageDestination.img2img: true,
          ImageDestination.reversePrompt: true,
          ImageDestination.vibeTransfer: true,
          ImageDestination.vibeTransferReuse: false,
          ImageDestination.vibeTransferRaw: true,
          ImageDestination.saveToVibeLibrary: false,
          ImageDestination.characterReference: true,
          ImageDestination.extractMetadata: false,
          ImageDestination.addToQueue: false,
        },
      );
    });

    test(
      'clipboard WebP bytes without a file path use shared metadata parsing',
      () async {
        final metadata = await detectImportableDroppedImageMetadata(
          'clipboard_image',
          buildNovelAiWebpFixture(
            comment: const {
              'prompt': 'clipboard webp',
              'uc': '',
              'seed': 11,
              'steps': 28,
              'scale': 5.0,
              'sampler': 'k_euler',
            },
          ),
        );

        expect(metadata?.prompt, 'clipboard webp');
      },
    );

    test('dropped uppercase WebP uses shared metadata parsing', () async {
      final metadata = await detectImportableDroppedImageMetadata(
        'dropped_image.WEBP',
        buildNovelAiWebpFixture(
          comment: const {
            'prompt': 'dropped webp',
            'uc': '',
            'seed': 12,
            'steps': 28,
            'scale': 5.0,
            'sampler': 'k_euler',
          },
        ),
      );

      expect(metadata?.prompt, 'dropped webp');
    });

    test('only gallery internal drags bypass the global drop handler', () {
      expect(
        isGalleryInternalDragLocalData({'source': 'gallery_internal'}),
        isTrue,
      );
      expect(
        isGalleryInternalDragLocalData({'source': 'history_internal'}),
        isFalse,
      );
      expect(
        isGalleryInternalDragLocalData({'source': 'other_internal'}),
        isFalse,
      );
      expect(isGalleryInternalDragLocalData(null), isFalse);
    });
  });
}

const _losslessStealthWebpBase64 =
    'UklGRlwBAABXRUJQVlA4TFABAAAvP8APELkKRPQ/BkBC+H9ejQHvf+JeAamRJElSP5o/6eqZ'
    'PYJAu7uCtA1YtJMREBAU+T/aBFzxpeqyy8vqtf9/Z93pvXW7mjn5vu/rbaqZrYioyEApSao0'
    'cEYh5CIqoiQxcGYWhYOpBKLWAGgkCjLwTGXZQkdAKgOh5jMOooqVYgOJKoLKgKmRZrVgSqr'
    'gIqgikSwoUmQ4WRmI2sRjmWQMgM/kZqqQKTbAYXjiYB0GYAugBpnBwGdCbaAQNNQYODOpcJd'
    'EY4IjS6gB/AiGg3WglZOQluuAwESppGgTAGZqjhaIBi0kGCrlaJGpMlGimTgJaqC1oRKpOJq'
    'hQmwElCUygSlI5WSZRkgtiCiRuZlShsgCaAIRLaiBRchCaipZLpJQpDKRliTaxImJSCOIZLiak'
    'WIwgCJCSQ6mlSZu4jOWLKhgpjgbBFojqSTCCKqotQA=';

int _indexOfBytes(Uint8List bytes, List<int> pattern) {
  for (var offset = 0; offset <= bytes.length - pattern.length; offset++) {
    var matches = true;
    for (var index = 0; index < pattern.length; index++) {
      if (bytes[offset + index] != pattern[index]) {
        matches = false;
        break;
      }
    }
    if (matches) return offset;
  }
  throw StateError('Byte pattern not found');
}

const _transparentPngBytes = [
  0x89,
  0x50,
  0x4e,
  0x47,
  0x0d,
  0x0a,
  0x1a,
  0x0a,
  0x00,
  0x00,
  0x00,
  0x0d,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1f,
  0x15,
  0xc4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0a,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9c,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0d,
  0x0a,
  0x2d,
  0xb4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4e,
  0x44,
  0xae,
  0x42,
  0x60,
  0x82,
];
