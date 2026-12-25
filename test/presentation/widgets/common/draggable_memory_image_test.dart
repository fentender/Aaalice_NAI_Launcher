import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:nai_launcher/features/generation/data/models/image/image_stream_chunk.dart';
import 'package:nai_launcher/shared/image/decoded_memory_image.dart';
import 'package:nai_launcher/features/library/widgets/image_card/draggable_memory_image.dart';
import 'package:nai_launcher/features/library/widgets/image_card/image_card_stream_preview.dart';
import 'package:nai_launcher/features/library/widgets/image_card/selectable_image_card.dart';
import 'package:nai_launcher/design_system/components/transparency_background.dart';
import 'package:super_drag_and_drop/super_drag_and_drop.dart';

void main() {
  group('DraggableMemoryImage', () {
    testWidgets(
      'should not register drag widget when prepared file is required but unavailable',
      (tester) async {
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: DraggableMemoryImage(
                  imageBytes: Uint8List.fromList(const [1, 2, 3]),
                  requirePreparedDragFile: true,
                  child: const Text('preview'),
                ),
              ),
            ),
          ),
        );

        expect(find.text('preview'), findsOneWidget);
        expect(find.byType(DragItemWidget), findsNothing);
      },
    );
  });

  group('SelectableImageCard hover gating', () {
    testWidgets(
      'keeps the completion preview until the completed image draws a frame',
      (tester) async {
        final imageBytes = Uint8List.fromList(
          img.encodePng(img.Image(width: 40, height: 40)),
        );
        final previewBytes = base64Decode(_oneByOnePngBase64);

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 160,
                  height: 160,
                  child: SelectableImageCard(
                    imageBytes: imageBytes,
                    completionPreview: StreamPreviewFrame(bytes: previewBytes),
                    underlay: const TransparencyBackgroundLayer(
                      style: TransparencyBackgrounds.checker,
                    ),
                    enableSelection: false,
                  ),
                ),
              ),
            ),
          ),
        );

        final contentFinder = find.byKey(
          const ValueKey('selectable-image-content'),
        );
        expect(contentFinder, findsOneWidget);
        expect(find.byType(DecodedMemoryImage), findsOneWidget);
        expect(find.byType(ImageCardStreamPreview), findsOneWidget);
        expect(find.byType(TransparencyBackgroundLayer), findsNothing);

        await tester.pump(const Duration(seconds: 2));

        expect(find.byType(ImageCardStreamPreview), findsOneWidget);
        expect(find.byType(TransparencyBackgroundLayer), findsNothing);

        // 解码只在真实事件循环里推进，pump 之间必须放行 runAsync。
        for (var attempt = 0; attempt < 50; attempt++) {
          if (find.byType(TransparencyBackgroundLayer).evaluate().isNotEmpty) {
            break;
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }

        expect(find.byType(ImageCardStreamPreview), findsNothing);
        expect(find.byType(TransparencyBackgroundLayer), findsOneWidget);
        expect(contentFinder, findsOneWidget);
        expect(find.byType(DecodedMemoryImage), findsOneWidget);
      },
    );

    testWidgets('reuses stream preview when the same card becomes completed', (
      tester,
    ) async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 160,
                height: 160,
                child: SelectableImageCard(
                  isGenerating: true,
                  progress: 0.9,
                  currentImage: 1,
                  totalImages: 1,
                  streamPreview: base64Decode(_oneByOnePngBase64),
                  imageWidth: 1,
                  imageHeight: 1,
                ),
              ),
            ),
          ),
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 160,
                height: 160,
                child: SelectableImageCard(
                  imageBytes: base64Decode(_oneByOnePngBase64),
                  enableSelection: false,
                ),
              ),
            ),
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey('selectable-image-content')),
        findsOneWidget,
      );
      expect(find.byType(DecodedMemoryImage), findsOneWidget);
      expect(find.byType(ImageCardStreamPreview), findsOneWidget);
    });

    testWidgets(
      'keeps the preview visible with bottom preview progress until drag preparation is ready',
      (tester) async {
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 160,
                  height: 160,
                  child: SelectableImageCard(
                    imageBytes: base64Decode(_oneByOnePngBase64),
                    index: 0,
                    enableSelection: false,
                    dragPreparationReady: false,
                  ),
                ),
              ),
            ),
          ),
        );

        var preview = tester.widget<DecodedMemoryImage>(
          find.byType(DecodedMemoryImage).first,
        );
        expect(preview.decodeScale, equals(1.0));
        expect(
          find.byKey(const ValueKey('drag-preparation-progress')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('drag-preparation-circular-progress')),
          findsNothing,
        );
        final progressFinder = find.byKey(
          const ValueKey('drag-preparation-preview-progress-ring'),
        );
        final percentageFinder = find.byKey(
          const ValueKey('drag-preparation-preview-progress-percent'),
        );
        final indexBadgeFinder = find.byKey(
          const ValueKey('selectable-image-index-badge-offstage'),
          skipOffstage: false,
        );
        expect(progressFinder, findsOneWidget);
        expect(percentageFinder, findsOneWidget);
        expect(find.text('96%'), findsOneWidget);
        expect(find.text('1'), findsNothing);
        expect(indexBadgeFinder, findsOneWidget);
        expect(tester.widget<Offstage>(indexBadgeFinder).offstage, isTrue);
        expect(
          tester
              .widget<AnimatedOpacity>(
                find.byKey(
                  const ValueKey('drag-preparation-preview-overlay-opacity'),
                ),
              )
              .opacity,
          equals(1),
        );
        expect(
          tester
              .widget<AnimatedOpacity>(
                find.byKey(
                  const ValueKey('drag-preparation-preview-overlay-opacity'),
                ),
              )
              .duration,
          equals(const Duration(milliseconds: 140)),
        );
        expect(
          tester.widget<CircularProgressIndicator>(progressFinder).value,
          equals(0.96),
        );

        final progressTopLeft = tester.getTopLeft(progressFinder);
        final cardTopLeft = tester.getTopLeft(find.byType(SelectableImageCard));
        final cardBottomRight = tester.getBottomRight(
          find.byType(SelectableImageCard),
        );
        expect(progressTopLeft.dx, lessThan(cardTopLeft.dx + 40));
        expect(progressTopLeft.dy, greaterThan(cardBottomRight.dy - 40));

        final oldProgressFinder = find.byKey(
          const ValueKey('drag-preparation-circular-progress'),
        );
        expect(oldProgressFinder, findsNothing);
        final previewElementBefore = tester.element(
          find.byType(DecodedMemoryImage).first,
        );

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 160,
                  height: 160,
                  child: SelectableImageCard(
                    imageBytes: base64Decode(_oneByOnePngBase64),
                    index: 0,
                    enableSelection: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(tester.widget<Offstage>(indexBadgeFinder).offstage, isTrue);
        expect(
          tester
              .widget<AnimatedOpacity>(
                find.byKey(
                  const ValueKey('drag-preparation-preview-overlay-opacity'),
                ),
              )
              .opacity,
          equals(0),
        );

        await tester.pumpAndSettle();

        preview = tester.widget<DecodedMemoryImage>(
          find.byType(DecodedMemoryImage).first,
        );
        expect(preview.decodeScale, equals(1.0));
        expect(
          tester.element(find.byType(DecodedMemoryImage).first),
          same(previewElementBefore),
        );
        expect(progressFinder, findsOneWidget);
        expect(percentageFinder, findsOneWidget);
        expect(find.text('1'), findsOneWidget);
        expect(indexBadgeFinder, findsOneWidget);
        expect(tester.widget<Offstage>(indexBadgeFinder).offstage, isFalse);
        expect(
          tester
              .widget<AnimatedOpacity>(
                find.byKey(
                  const ValueKey('drag-preparation-preview-overlay-opacity'),
                ),
              )
              .opacity,
          equals(0),
        );
      },
    );

    testWidgets(
      'should not expose hover action bar when hover effects disabled',
      (tester) async {
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 160,
                  height: 160,
                  child: SelectableImageCard(
                    imageBytes: base64Decode(_oneByOnePngBase64),
                    enableSelection: false,
                    hoverEffectsEnabled: false,
                    shareWarmupEnabled: false,
                    onUpscale: () {},
                  ),
                ),
              ),
            ),
          ),
        );

        final gesture = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        addTearDown(gesture.removePointer);
        await gesture.addPointer();
        await gesture.moveTo(
          tester.getCenter(find.byType(SelectableImageCard)),
        );
        await tester.pumpAndSettle();

        expect(find.byTooltip('放大'), findsNothing);
      },
    );
  });
}

const _oneByOnePngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO6qv0YAAAAASUVORK5CYII=';
