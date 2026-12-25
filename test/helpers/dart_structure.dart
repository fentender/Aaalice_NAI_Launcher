import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';

/// 只用于明确的依赖限制。注释、字符串和排版不构成对接口的引用。
CompilationUnit dartUnit(String path) =>
    parseString(path: path, content: File(path).readAsStringSync()).unit;

Iterable<T> nodes<T extends AstNode>(AstNode root) sync* {
  if (root is T) yield root;
  for (final child in root.childEntities.whereType<AstNode>()) {
    yield* nodes<T>(child);
  }
}

Set<String> references(AstNode root) =>
    nodes<SimpleIdentifier>(root).map((id) => id.name).toSet();
