import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:nai_launcher/features/generation/data/models/image/image_params.dart';
import 'package:nai_launcher/features/generation/data/models/image/image_stream_chunk.dart';
import 'package:nai_launcher/features/generation/providers/generation/stream_preview_snapshot.dart';

void main() {
  group('StreamPreviewSnapshotStore', () {
    test('同一请求的多帧共用一次复制出的源图与蒙版', () {
      final store = StreamPreviewSnapshotStore();
      final source = _solidImageBytes(width: 8, height: 8, value: 30);
      final mask = _solidImageBytes(width: 8, height: 8, value: 90);
      final placement = _placement(source: source, mask: mask);

      store.remember(
        runId: 1,
        imageNumber: 1,
        bytes: Uint8List.fromList([1]),
        params: ImageParams(sourceImage: source, maskImage: mask),
        placement: placement,
      );
      final first = store.preview(1, 1)!.focusedPreviewPlacement!;

      source.fillRange(0, source.length, 0);
      mask.fillRange(0, mask.length, 0);

      store.remember(
        runId: 1,
        imageNumber: 1,
        bytes: Uint8List.fromList([2]),
        params: const ImageParams(),
        placement: placement,
      );
      final second = store.preview(1, 1)!.focusedPreviewPlacement!;

      expect(second.sourceImage, same(first.sourceImage));
      expect(second.maskImage, same(first.maskImage));
      expect(
        img.decodeImage(second.sourceImage)!.getPixel(0, 0).r.toInt(),
        30,
      );
      expect(img.decodeImage(second.maskImage!)!.getPixel(0, 0).r.toInt(), 90);
    });

    test('同一请求的多张图共用同一份快照', () {
      final store = StreamPreviewSnapshotStore();
      final source = _solidImageBytes(width: 8, height: 8, value: 40);
      final placement = _placement(source: source);

      store.remember(
        runId: 1,
        imageNumber: 1,
        bytes: Uint8List.fromList([1]),
        params: const ImageParams(),
        placement: placement,
      );
      store.remember(
        runId: 1,
        imageNumber: 2,
        bytes: Uint8List.fromList([2]),
        params: const ImageParams(),
        placement: placement,
      );

      expect(
        store.preview(1, 2)!.focusedPreviewPlacement!.sourceImage,
        same(store.preview(1, 1)!.focusedPreviewPlacement!.sourceImage),
      );
    });

    test('源缓冲换成新对象时重建快照', () {
      final store = StreamPreviewSnapshotStore();
      final firstSource = _solidImageBytes(width: 8, height: 8, value: 10);
      final secondSource = _solidImageBytes(width: 8, height: 8, value: 20);

      store.remember(
        runId: 1,
        imageNumber: 1,
        bytes: Uint8List.fromList([1]),
        params: const ImageParams(),
        placement: _placement(source: firstSource),
      );
      final first = store.preview(1, 1)!.focusedPreviewPlacement!;
      store.remember(
        runId: 1,
        imageNumber: 1,
        bytes: Uint8List.fromList([2]),
        params: const ImageParams(),
        placement: _placement(source: secondSource),
      );
      final second = store.preview(1, 1)!.focusedPreviewPlacement!;

      expect(second.sourceImage, isNot(same(first.sourceImage)));
      expect(
        img.decodeImage(second.sourceImage)!.getPixel(0, 0).r.toInt(),
        20,
      );
    });

    test('不同 run 不共用快照', () {
      final store = StreamPreviewSnapshotStore();
      final source = _solidImageBytes(width: 8, height: 8, value: 50);
      final placement = _placement(source: source);

      store.remember(
        runId: 1,
        imageNumber: 1,
        bytes: Uint8List.fromList([1]),
        params: const ImageParams(),
        placement: placement,
      );
      store.remember(
        runId: 2,
        imageNumber: 1,
        bytes: Uint8List.fromList([2]),
        params: const ImageParams(),
        placement: placement,
      );

      expect(
        store.preview(2, 1)!.focusedPreviewPlacement!.sourceImage,
        isNot(same(store.preview(1, 1)!.focusedPreviewPlacement!.sourceImage)),
      );
    });

    test('帧全部释放后快照随之释放', () {
      final store = StreamPreviewSnapshotStore();
      final source = _solidImageBytes(width: 8, height: 8, value: 60);
      final placement = _placement(source: source);

      store.remember(
        runId: 1,
        imageNumber: 1,
        bytes: Uint8List.fromList([1]),
        params: const ImageParams(),
        placement: placement,
      );
      store.remember(
        runId: 1,
        imageNumber: 2,
        bytes: Uint8List.fromList([2]),
        params: const ImageParams(),
        placement: placement,
      );

      store.release(1, 1);
      expect(store.retainedSnapshot, isNotNull);

      store.release(1, 2);
      expect(store.retainedSnapshot, isNull);
    });

    test('clear 释放全部帧与快照', () {
      final store = StreamPreviewSnapshotStore();
      store.remember(
        runId: 1,
        imageNumber: 1,
        bytes: Uint8List.fromList([1]),
        params: const ImageParams(),
        placement: _placement(
          source: _solidImageBytes(width: 8, height: 8, value: 70),
        ),
      );

      store.clear();

      expect(store.preview(1, 1), isNull);
      expect(store.retainedSnapshot, isNull);
    });

    test('空预览帧不被保留', () {
      final store = StreamPreviewSnapshotStore();
      store.remember(
        runId: 1,
        imageNumber: 1,
        bytes: Uint8List(0),
        params: const ImageParams(),
        placement: _placement(
          source: _solidImageBytes(width: 8, height: 8, value: 80),
        ),
      );

      expect(store.preview(1, 1), isNull);
      expect(store.retainedSnapshot, isNull);
    });
  });
}

FocusedStreamPreviewPlacement _placement({
  required Uint8List source,
  Uint8List? mask,
}) {
  return FocusedStreamPreviewPlacement(
    sourceImage: source,
    maskImage: mask,
    xPercent: 0.25,
    yPercent: 0.25,
    widthPercent: 0.5,
    heightPercent: 0.5,
  );
}

Uint8List _solidImageBytes({
  required int width,
  required int height,
  required int value,
}) {
  final image = img.Image(width: width, height: height);
  img.fill(image, color: img.ColorRgb8(value, value, value));
  return Uint8List.fromList(img.encodePng(image));
}
