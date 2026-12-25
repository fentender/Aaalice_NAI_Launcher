import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/dart_structure.dart';

void main() {
  test('presentation code does not derive input modality from the OS', () {
    final violations = <String>[];
    final candidates = RegExp(
      r'TargetPlatform|platform|hasPrecisePointer|hasTouchInput',
    );

    for (final file in [
      'lib/app',
      'lib/features',
      'lib/shared',
    ].expand(_dartFilesUnder)) {
      if (file.path.endsWith(
        'adaptive${Platform.pathSeparator}'
        'interaction_policy.dart',
      )) {
        continue;
      }
      final source = file.readAsStringSync();
      if (!candidates.hasMatch(source)) continue;
      final unit = parseString(content: source, path: file.absolute.path).unit;
      if (_readsOsInputModality(unit) ||
          (_readsPlatformIdentity(unit) &&
              !_mayReadPlatformIdentity(file.path))) {
        violations.add(file.path);
      }
    }

    expect(
      violations,
      isEmpty,
      reason:
          'UI input modality must come from InteractionPolicyScope, not the '
          'operating system:\n${violations.join('\n')}',
    );
  });

  test('platform capabilities do not expose OS-derived input getters', () {
    final unit = dartUnit(
      'lib/infrastructure/platform/platform_capabilities.dart',
    );
    final exposed = nodes<MethodDeclaration>(unit)
        .where((method) => method.isGetter)
        .map((method) => method.name.lexeme)
        .where(_inputFields.contains);
    expect(exposed, isEmpty);
  });

  test('识别直接读取和赋给局部变量后读取的输入类型', () {
    for (final source in [
      'final hover = PlatformCapabilities.current.hasTouchInput;',
      '''
final capabilities = PlatformCapabilities.current;
final hover = capabilities.hasPrecisePointer;
''',
    ]) {
      expect(
        _readsOsInputModality(parseString(content: source).unit),
        isTrue,
        reason: source,
      );
    }
  });

  test('识别系统平台、主题平台和平台类型参数，忽略示例文字', () {
    for (final source in [
      'final hover = defaultTargetPlatform == TargetPlatform.windows;',
      'final rich = theme.platform;',
      'bool supportsHover(TargetPlatform platform) => platform == TargetPlatform.windows;',
      'bool supportsHover({required TargetPlatform? platform}) => platform == TargetPlatform.windows;',
    ]) {
      expect(
        _readsPlatformIdentity(parseString(content: source).unit),
        isTrue,
        reason: source,
      );
    }
    final sample = parseString(
      content: '''
// final hover = PlatformCapabilities.current.hasTouchInput;
final hint = "defaultTargetPlatform theme.platform";
''',
    ).unit;
    expect(_readsOsInputModality(sample), isFalse);
    expect(_readsPlatformIdentity(sample), isFalse);
  });
}

bool _readsPlatformIdentity(CompilationUnit unit) =>
    references(unit).contains('defaultTargetPlatform') ||
    nodes<PrefixedIdentifier>(
      unit,
    ).any((read) => read.name == 'theme.platform') ||
    nodes<PropertyAccess>(
      unit,
    ).any((read) => read.toSource().endsWith('.theme.platform')) ||
    nodes<NamedType>(unit).any((type) => type.name.lexeme == 'TargetPlatform');

bool _mayReadPlatformIdentity(String path) {
  final normalized = path.replaceAll('\\', '/');
  return normalized.endsWith(
        'design_system/components/themed_text_selection_toolbar.dart',
      ) ||
      normalized.endsWith(
        'features/agent/agent_chat/services/application_context_toolbox.dart',
      );
}

const _inputFields = {'hasTouchInput', 'hasPrecisePointer'};

bool _readsOsInputModality(CompilationUnit unit) {
  const current = 'PlatformCapabilities.current';
  final aliases = {
    current,
    for (final declaration in nodes<VariableDeclaration>(unit))
      if (declaration.initializer?.toSource() == current)
        declaration.name.lexeme,
    for (final assignment in nodes<AssignmentExpression>(unit))
      if (assignment.rightHandSide.toSource() == current)
        assignment.leftHandSide.toSource(),
  };
  for (final read in nodes<SimpleIdentifier>(unit)) {
    if (!_inputFields.contains(read.name)) continue;
    final owner = switch (read.parent) {
      PrefixedIdentifier(:final prefix) => prefix.name,
      PropertyAccess(:final realTarget) => realTarget.toSource(),
      _ => null,
    };
    if (aliases.contains(owner)) return true;
  }
  return false;
}

Iterable<File> _dartFilesUnder(String path) sync* {
  for (final entity in Directory(path).listSync(recursive: true)) {
    if (entity is File && entity.path.endsWith('.dart')) {
      yield entity;
    }
  }
}
