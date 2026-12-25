import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_structure.dart';

enum _Rule {
  directory('目录选择经 pickDirectoryPath 处理主窗口与防重入'),
  image('图片选择经 pickImageFiles 关闭 Android 图片压缩'),
  decode('同一调用只限一条解码边，避免非方形图片被压扁'),
  slider('滑块通过 NamedSlider 或 ThemedSlider 提供读屏名称和读数');

  const _Rule(this.reason);
  final String reason;
}

const _owners = {
  _Rule.directory: 'lib/infrastructure/platform/directory_picker.dart',
  _Rule.image: 'lib/infrastructure/platform/image_file_picker.dart',
  _Rule.slider: 'lib/design_system/components/themed_slider.dart',
};

void main() {
  final offenders = {for (final rule in _Rule.values) rule: <String>[]};
  setUpAll(() {
    final candidates = RegExp(
      r'\b(Slider|FileType|cacheHeight|getDirectoryPath)\b',
    );
    for (final owner in _owners.values) {
      expect(File(owner).existsSync(), isTrue, reason: owner);
    }
    for (final file in Directory(
      'lib',
    ).listSync(recursive: true).whereType<File>()) {
      final path = file.path.replaceAll(r'\', '/');
      if (!path.endsWith('.dart')) continue;
      final source = file.readAsStringSync();
      if (!candidates.hasMatch(source)) continue;
      final generated =
          path.endsWith('.g.dart') || path.endsWith('.freezed.dart');
      for (final (rule, line) in _violations(source)) {
        if (generated && rule != _Rule.slider) continue;
        if (path == _owners[rule]) continue;
        offenders[rule]!.add('$path:$line');
      }
    }
  });

  for (final rule in _Rule.values) {
    test(rule.reason, () => expect(offenders[rule], isEmpty));
  }

  test('跨行、带注释、嵌套实参的直接调用仍能定位到具体行', () {
    expect(
      _violations(r'''
void pick() {
  picker.
    getDirectoryPath(dialogTitle: 'x');
  pickFiles(type: FileType /*选图*/ .image);
  Image.memory(bytes, cacheWidth: size(a, b),
    cacheHeight: h);
  Image.memory(bytes, cacheHeight: h, fit: BoxFit.cover, cacheWidth: w);
  LocalFileImage.withCacheSize(path, cacheWidth: size(a, b), cacheHeight: size);
  Slider();
  final slider = Slider.adaptive();
  return const Slider
      ();
}
'''),
      [
        (_Rule.directory, 3),
        (_Rule.image, 4),
        (_Rule.decode, 6),
        (_Rule.decode, 7),
        (_Rule.decode, 8),
        (_Rule.slider, 9),
        (_Rule.slider, 10),
        (_Rule.slider, 11),
      ],
    );
  });

  test('忽略注释、字符串、同名后缀和不同调用分别指定的解码边', () {
    expect(
      _violations(r'''
void render() {
  // picker.getDirectoryPath(); Slider();
  /* FileType.image */
  print("Slider() FileType.image .getDirectoryPath() cacheHeight:1");
  pickDirectoryPath(dialogTitle: 'x');
  pickFiles(type: FileType.custom);
  pickFiles(type: FileType.imageLike);
  Outer(cacheHeight: h, child: Image.memory(bytes, cacheWidth: w));
  LocalFileImage.withCacheSize(path, cacheHeight: h);
  ResizeImage(provider, width: w, height: h);
  NamedSlider(); ThemedSlider(); DlssParameterSlider(); _MosaicSlider();
  find.byType(Slider);
  tester.widget<Slider>(finder);
}
'''),
      isEmpty,
    );
  });
}

Iterable<(_Rule, int)> _violations(String source) sync* {
  final parsed = parseString(content: source);
  int line(int offset) => parsed.lineInfo.getLocation(offset).lineNumber;

  for (final node in nodes<AstNode>(parsed.unit)) {
    if (node is SimpleIdentifier && node.name == 'image') {
      final dot = node.token.previous;
      if (dot?.lexeme == '.' && dot?.previous?.lexeme == 'FileType') {
        yield (_Rule.image, line(node.offset));
      }
    }
    if (node is! ArgumentList) continue;
    final name = node.beginToken.previous!;
    final dot = name.previous;
    if (name.lexeme == 'getDirectoryPath' &&
        const {'.', '?.', '..', '?..'}.contains(dot?.lexeme)) {
      yield (_Rule.directory, line(name.offset));
    }
    if (name.lexeme == 'Slider' ||
        (name.lexeme == 'adaptive' &&
            dot?.lexeme == '.' &&
            dot?.previous?.lexeme == 'Slider')) {
      yield (_Rule.slider, line(name.offset));
    }

    final named = node.arguments.whereType<NamedArgument>();
    final height = named
        .where((arg) => arg.name.lexeme == 'cacheHeight')
        .firstOrNull;
    if (height != null && named.any((arg) => arg.name.lexeme == 'cacheWidth')) {
      yield (_Rule.decode, line(height.offset));
    }
  }
}
