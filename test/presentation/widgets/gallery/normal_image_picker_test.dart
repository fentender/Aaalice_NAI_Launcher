import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/features/artwork/screens/generation/normal_image_picker.dart';
import 'package:nai_launcher/features/library/widgets/image_picker_card/image_picker_result.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';

void main() {
  final image = ImagePickerResult(
    fileName: 'sample.png',
    bytes: base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEgQH/Uf4c0wAAAABJRU5ErkJggg==',
    ),
  );

  for (final purpose in NormalImagePurpose.values) {
    testWidgets('保留 ${purpose.name} 的默认用途，允许明确选择双用', (tester) async {
      final returned = <NormalImageSelection?>[];
      await tester.pumpWidget(
        _Host(purpose: purpose, image: image, onReturned: returned.add),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      final single = returned.single!;
      final assistant = purpose == NormalImagePurpose.assistant;
      expect(single.images, [image]);
      expect(single.sendToAssistant, assistant);
      expect(single.generationUse, assistant ? null : NormalImageUse.source);

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.text(assistant ? 'Use for generation' : 'Send to AI'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(returned.last!.sendToAssistant, isTrue);
      expect(returned.last!.generationUse, NormalImageUse.source);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('取消不会返回图片，未公开的生成用途保持禁用', (tester) async {
    final returned = <NormalImageSelection?>[];
    await tester.pumpWidget(
      _Host(
        purpose: NormalImagePurpose.assistant,
        image: image,
        generationUses: const [],
        onReturned: returned.add,
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    final generation = find.widgetWithText(
      CheckboxListTile,
      'Use for generation',
    );
    expect(tester.widget<CheckboxListTile>(generation).onChanged, isNull);
    expect(find.text('Source image'), findsNothing);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(returned, [null]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('人物参考补图只返回指定用途', (tester) async {
    final returned = <NormalImageSelection?>[];
    await tester.pumpWidget(
      _Host(
        purpose: NormalImagePurpose.generation,
        image: image,
        generationUses: const [NormalImageUse.character],
        allowAssistant: false,
        onReturned: returned.add,
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Send to AI'), findsNothing);
    expect(find.text('Character reference'), findsOneWidget);
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(returned.single!.generationUse, NormalImageUse.character);
    expect(returned.single!.sendToAssistant, isFalse);
    expect(returned.single!.images, [image]);
  });
}

class _Host extends StatelessWidget {
  const _Host({
    required this.purpose,
    required this.image,
    required this.onReturned,
    this.generationUses = const [NormalImageUse.source],
    this.allowAssistant = true,
  });

  final NormalImagePurpose purpose;
  final ImagePickerResult image;
  final ValueChanged<NormalImageSelection?> onReturned;
  final List<NormalImageUse> generationUses;
  final bool allowAssistant;

  @override
  Widget build(BuildContext context) => MaterialApp(
    locale: const Locale('en'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          child: const Text('Open'),
          onPressed: () async => onReturned(
            await showNormalImagePicker(
              context,
              initialPurpose: purpose,
              generationUses: generationUses,
              images: [image],
              allowMultiple: false,
              allowAssistant: allowAssistant,
            ),
          ),
        ),
      ),
    ),
  );
}
