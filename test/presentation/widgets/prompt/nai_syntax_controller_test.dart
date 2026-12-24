import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/features/prompt/widgets/prompt/nai_syntax_controller.dart';

void main() {
  group('NaiSyntaxController official emphasis parity', () {
    testWidgets('highlights complete multi-word numerical emphasis', (
      tester,
    ) async {
      final controller = NaiSyntaxController(
        text:
            '1.2::white hair::, '
            '1.2::torn nun habit::, '
            '1.2::white ear fluff::',
      );
      addTearDown(controller.dispose);

      final children = await _buildTextSpanChildren(tester, controller);

      expect(
        _highlightedTexts(children),
        equals([
          '1.2::white hair',
          '::',
          '1.2::torn nun habit',
          '::',
          '1.2::white ear fluff',
          '::',
        ]),
      );
      expect(_plainText(children), equals(', , '));
      expect(_rgb(children[0].style!.backgroundColor!), 0xED5807);
      expect(_rgb(children[1].style!.backgroundColor!), 0x7ACC29);
    });

    testWidgets('keeps incomplete numerical emphasis active through spaces', (
      tester,
    ) async {
      final controller = NaiSyntaxController(text: '2::stomach bulge:');
      addTearDown(controller.dispose);

      final children = await _buildTextSpanChildren(tester, controller);

      expect(_highlightedTexts(children), equals(['2::stomach bulge:']));
      expect(_plainText(children), isEmpty);
    });

    testWidgets('resets numerical emphasis at a bare double colon', (
      tester,
    ) async {
      final controller = NaiSyntaxController(text: '2::stomach::, plain');
      addTearDown(controller.dispose);

      final children = await _buildTextSpanChildren(tester, controller);

      expect(_highlightedTexts(children), equals(['2::stomach', '::']));
      expect(_plainText(children), equals(', plain'));
      expect(_rgb(children[1].style!.backgroundColor!), 0x7ACC29);
    });

    testWidgets('applies nested brackets as cumulative actions', (
      tester,
    ) async {
      final controller = NaiSyntaxController(text: '{{tag}} plain');
      addTearDown(controller.dispose);

      final children = await _buildTextSpanChildren(tester, controller);

      expect(
        children.map((span) => span.text).toList(),
        equals(['{', '{tag', '}', '} plain']),
      );
      expect(_highlightedTexts(children), equals(['{', '{tag', '}']));
      final outerColor = children[0].style!.backgroundColor!;
      final nestedColor = children[1].style!.backgroundColor!;
      expect(children[2].style!.backgroundColor, outerColor);
      expect(nestedColor.a, greaterThan(outerColor.a));
    });

    testWidgets('does not treat unmatched brackets as syntax errors', (
      tester,
    ) async {
      final controller = NaiSyntaxController(text: '{unclosed tag');
      addTearDown(controller.dispose);

      final children = await _buildTextSpanChildren(tester, controller);

      expect(_highlightedTexts(children), equals(['{unclosed tag']));
      expect(controller.syntaxErrors, isEmpty);
    });

    testWidgets('bare double colon clears bracket emphasis', (tester) async {
      final controller = NaiSyntaxController(text: '{rain ::plain');
      addTearDown(controller.dispose);

      final children = await _buildTextSpanChildren(tester, controller);

      expect(_highlightedTexts(children), equals(['{rain ', '::']));
      expect(_plainText(children), equals('plain'));
      expect(_rgb(children[1].style!.backgroundColor!), 0x7ACC29);
      expect(controller.syntaxErrors, isEmpty);
    });

    testWidgets('accepts numerical emphasis without a leading zero', (
      tester,
    ) async {
      final controller = NaiSyntaxController(text: '.5::coat');
      addTearDown(controller.dispose);

      final children = await _buildTextSpanChildren(tester, controller);

      expect(_highlightedTexts(children), equals(['.5::coat']));
      expect(_rgb(children.single.style!.backgroundColor!), 0x079CED);
    });

    testWidgets('disables numerical emphasis for models before V4', (
      tester,
    ) async {
      final controller = NaiSyntaxController(
        text: '2::plain, {strong}',
        numericEmphasisEnabled: false,
      );
      addTearDown(controller.dispose);

      final children = await _buildTextSpanChildren(tester, controller);

      expect(_highlightedTexts(children), equals(['{strong']));
      expect(_plainText(children), equals('2::plain, }'));
    });

    testWidgets('highlights every pipe independently of emphasis setting', (
      tester,
    ) async {
      final controller = NaiSyntaxController(
        text: '<alias>|character||random',
        highlightEnabled: false,
      );
      addTearDown(controller.dispose);

      final children = await _buildTextSpanChildren(tester, controller);
      final pipeSpans = children
          .where((span) => span.style?.fontWeight == FontWeight.w800)
          .toList();

      expect(pipeSpans.map((span) => span.text).toList(), equals(['|', '||']));
      expect(
        pipeSpans.every((span) => span.style?.backgroundColor == null),
        isTrue,
      );
      expect(
        children.every((span) => span.style?.backgroundColor == null),
        isTrue,
      );
    });

    testWidgets('styles a disabled fragment without leaking its emphasis', (
      tester,
    ) async {
      final controller = NaiSyntaxController(
        text: '/*disabled:1.2::glasses*/, plain, {red hair}',
      );
      addTearDown(controller.dispose);

      final children = await _buildTextSpanChildren(tester, controller);
      final disabledSpans = children
          .where((span) => span.style?.decoration == TextDecoration.lineThrough)
          .toList();

      expect(
        disabledSpans.map((span) => span.text).join(),
        '/*disabled:1.2::glasses*/',
      );
      expect(
        disabledSpans.every((span) => span.style?.backgroundColor == null),
        isTrue,
      );
      expect(_highlightedTexts(children), ['{red hair']);
      expect(controller.syntaxErrors, isEmpty);
    });

    testWidgets('keeps disabled styling when search highlighting overlaps', (
      tester,
    ) async {
      const text = 'girl, /*disabled:red hair*/';
      final start = text.indexOf('red hair');
      final controller = NaiSyntaxController(text: text)
        ..updateSearchHighlights(
          matches: [TextRange(start: start, end: start + 'red hair'.length)],
          activeMatchIndex: 0,
        );
      addTearDown(controller.dispose);

      final children = await _buildTextSpanChildren(tester, controller);
      final match = children.singleWhere((span) => span.text == 'red hair');

      expect(match.style?.decoration, TextDecoration.lineThrough);
      expect(match.style?.backgroundColor, isNotNull);
    });

    testWidgets('reports malformed numeric weight placement', (tester) async {
      final controller = NaiSyntaxController(
        text: '1.2 ::coat, ::1.5 glasses',
      );
      addTearDown(controller.dispose);

      await _buildTextSpanChildren(tester, controller);

      expect(controller.syntaxErrors, [
        '权重数字与 :: 之间不能有空格：1.2 ::',
        '数值权重应写在 :: 前：::1.5',
      ]);
    });
  });

  group('IME composing', () {
    late BuildContext hostContext;

    Future<void> pumpHost(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              hostContext = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
    }

    List<TextSpan> render(
      NaiSyntaxController controller, {
      bool withComposing = true,
    }) => controller
        .buildTextSpan(
          context: hostContext,
          style: const TextStyle(fontSize: 14),
          withComposing: withComposing,
        )
        .children!
        .cast<TextSpan>()
        .toList();

    NaiSyntaxController compose(String text, TextRange composing) {
      final controller = NaiSyntaxController(text: text);
      addTearDown(controller.dispose);
      controller.value = controller.value.copyWith(composing: composing);
      return controller;
    }

    testWidgets('underlines the pre-edit text without dropping colouring', (
      tester,
    ) async {
      await pumpHost(tester);
      // '2::stomach::, plain' — the IME is composing over the trailing word.
      final controller = compose(
        '2::stomach::, plain',
        const TextRange(start: 14, end: 19),
      );

      expect(_describe(render(controller)), const [
        ('2::stomach', true, false),
        ('::', true, false),
        (', ', false, false),
        ('plain', false, true),
      ]);
    });

    testWidgets('keeps the background when composing inside a coloured span', (
      tester,
    ) async {
      await pumpHost(tester);
      final controller = compose(
        '2::stomach::, plain',
        const TextRange(start: 3, end: 8),
      );

      expect(_describe(render(controller)), const [
        ('2::', true, false),
        ('stoma', true, true),
        ('ch', true, false),
        ('::', true, false),
        (', plain', false, false),
      ]);
    });

    testWidgets('adds no underline when composing is not requested', (
      tester,
    ) async {
      await pumpHost(tester);
      final controller = compose(
        '2::stomach::, plain',
        const TextRange(start: 14, end: 19),
      );

      expect(_describe(render(controller, withComposing: false)), const [
        ('2::stomach', true, false),
        ('::', true, false),
        (', plain', false, false),
      ]);
    });

    testWidgets('a moving pre-edit range does not re-parse the text', (
      tester,
    ) async {
      await pumpHost(tester);
      final controller = compose(
        '2::stomach::, plain',
        const TextRange(start: 14, end: 19),
      );
      render(controller);

      final first = render(controller);
      controller.value = controller.value.copyWith(
        composing: const TextRange(start: 15, end: 19),
      );
      final second = render(controller);

      // Spans outside the pre-edit range are handed through untouched, so a
      // rebuilt identity here would mean composing had entered the cache key.
      expect(identical(second.first, first.first), isTrue);
      expect(_describe(second).last, const ('lain', false, true));
    });
  });
}

List<(String, bool, bool)> _describe(List<TextSpan> spans) => [
  for (final span in spans)
    (
      span.text!,
      span.style?.backgroundColor != null,
      span.style?.decoration == TextDecoration.underline,
    ),
];

Future<List<TextSpan>> _buildTextSpanChildren(
  WidgetTester tester,
  NaiSyntaxController controller,
) async {
  late TextSpan span;
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) {
          span = controller.buildTextSpan(
            context: context,
            style: const TextStyle(fontSize: 14),
            withComposing: false,
          );
          return const SizedBox.shrink();
        },
      ),
    ),
  );
  return span.children!.cast<TextSpan>().toList();
}

List<String> _highlightedTexts(List<TextSpan> spans) {
  return spans
      .where((span) => span.style?.backgroundColor != null)
      .map((span) => span.text!)
      .toList();
}

String _plainText(List<TextSpan> spans) {
  return spans
      .where((span) => span.style?.backgroundColor == null)
      .map((span) => span.text!)
      .join();
}

int _rgb(Color color) => color.toARGB32() & 0x00FFFFFF;
