import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:nai_launcher/l10n/app_localizations.dart';
import 'package:nai_launcher/features/generation/providers/generation/image_workflow_controller.dart';
import 'package:nai_launcher/features/generation/providers/generation/generation_params_notifier.dart';
import 'package:nai_launcher/features/generation/screens/generation/widgets/img2img_panel.dart';
import 'package:nai_launcher/features/generation/widgets/image_editor/image_editor_types.dart';

import '../../../../helpers/light_theme_contrast.dart';

void main() {
  group('Img2ImgPanel', () {
    testWidgets('空面板在 320 到 1600 与 3x 文本下无溢出', (tester) async {
      for (final width in [320.0, 600.0, 840.0, 1600.0]) {
        await tester.binding.setSurfaceSize(Size(width, 900));
        final container = ProviderContainer();
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              locale: const Locale('zh'),
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: const TextScaler.linear(3)),
                child: child!,
              ),
              home: const Scaffold(body: Img2ImgPanel()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(Img2ImgPanel), findsOneWidget);
        expect(tester.takeException(), isNull, reason: 'width=$width');
        container.dispose();
      }
      await tester.binding.setSurfaceSize(null);
    });

    testWidgets('源图像上传与绘制内容在 320 和 600 宽度下整体居中', (tester) async {
      for (final width in [320.0, 600.0]) {
        await tester.binding.setSurfaceSize(Size(width, 600));
        final container = ProviderContainer();
        container
            .read(imageWorkflowControllerProvider.notifier)
            .setPanelExpanded(true);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              locale: const Locale('zh'),
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: const TextScaler.linear(3)),
                child: child!,
              ),
              home: const Scaffold(body: Img2ImgPanel()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        for (final target in const [
          (
            key: ValueKey('img2img-upload-source'),
            icon: Icons.upload_file,
            label: '上传图片',
          ),
          (
            key: ValueKey('img2img-draw-source'),
            icon: Icons.brush,
            label: '绘制草图',
          ),
        ]) {
          final card = find.byKey(target.key);
          final cardRect = tester.getRect(card);
          final iconRect = tester.getRect(
            find.descendant(of: card, matching: find.byIcon(target.icon)),
          );
          final labelRect = tester.getRect(
            find.descendant(of: card, matching: find.text(target.label)),
          );
          final contentCenter = (iconRect.left + labelRect.right) / 2;

          expect(cardRect.height, greaterThanOrEqualTo(48));
          expect(
            contentCenter,
            closeTo(cardRect.center.dx, 0.5),
            reason: '${target.label} not centered at width=$width',
          );
        }
        expect(tester.takeException(), isNull, reason: 'width=$width');
        container.dispose();
      }
      await tester.binding.setSurfaceSize(null);
    });

    testWidgets('绘制草图沿用编辑器明确选择的压缩尺寸', (tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container
          .read(generationParamsNotifierProvider.notifier)
          .updateSize(1024, 1024, persist: false);
      container
          .read(imageWorkflowControllerProvider.notifier)
          .setPanelExpanded(true);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            navigatorKey: navigator,
            locale: const Locale('zh'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: const Scaffold(
              body: SingleChildScrollView(child: Img2ImgPanel()),
            ),
          ),
        ),
      );
      final button = find.byKey(const ValueKey('img2img-draw-source'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      expect(navigator.currentState!.canPop(), isTrue);
      final bytes = img.encodePng(img.Image(width: 768, height: 768));
      navigator.currentState!.pop(
        ImageEditorResult(
          modifiedImage: bytes,
          outputWidth: 768,
          outputHeight: 768,
          compressionApplied: true,
        ),
      );
      await tester.pumpAndSettle();
      final params = container.read(generationParamsNotifierProvider);
      expect((params.width, params.height), (768, 768));
      expect(params.sourceImage, same(bytes));
    });

    testWidgets('电脑工作流下展开面板不显示旧云端调整与导演工具控件', (tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await tester.binding.setSurfaceSize(const Size(1400, 1600));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final controller = container.read(
        imageWorkflowControllerProvider.notifier,
      );
      controller.replaceSourceImage(_testImageBytes);
      controller.enterInpaintMode();
      controller.setPanelExpanded(true);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            locale: Locale('zh'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: Scaffold(body: Img2ImgPanel()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('导演工具'), findsNothing);
      expect(find.text('Focused Inpainting（聚焦重绘）'), findsNothing);
      expect(find.byType(SwitchListTile), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('浅色主题下展开面板不应出现贴在面板底色上的近白色文字', (tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final controller = container.read(
        imageWorkflowControllerProvider.notifier,
      );
      controller.replaceSourceImage(_testImageBytes);
      controller.enterInpaintMode();
      // 展开后背景图不再渲染，内容直接贴在 Card 表面上，
      // 此时任何白色文字在浅色主题下都不可读。
      controller.setPanelExpanded(true);

      await pumpPanelInLightTheme(
        tester,
        container: container,
        panel: const Img2ImgPanel(),
      );

      expectNoUnreadableLightText(tester, panelName: 'Img2ImgPanel（重绘模式）');
    });
  });
}

final Uint8List _testImageBytes = Uint8List.fromList(
  img.encodePng(img.Image(width: 8, height: 8)),
);
