import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_structure.dart';

void main() {
  final dependencies = <String, Set<String>>{};
  final duplicatedSearch = <String>[];

  setUpAll(() {
    for (final file in Directory(
      'lib',
    ).listSync(recursive: true).whereType<File>()) {
      final path = file.path.replaceAll(r'\', '/');
      if (!path.endsWith('.dart') ||
          path.endsWith('.g.dart') ||
          path.endsWith('.freezed.dart')) {
        continue;
      }
      final source = file.readAsStringSync();
      final unit = parseString(content: source, path: file.absolute.path).unit;
      dependencies[path] = _dependencies(path, unit).toSet();
      if (_appPresentation.hasMatch(path) &&
          source.contains('prefixIcon') &&
          nodes<NamedArgument>(unit).any(_nativeSearch)) {
        duplicatedSearch.add(path);
      }
    }
    expect(dependencies, isNotEmpty);
  });

  test('依赖包含条件导出的各分支，忽略注释和字符串里的示例', () {
    final unit = parseString(
      content: '''
/*
import 'screens/example.dart';
*/
import 'package:nai_launcher/shared/api.dart' as api;
export 'stub.dart' if (dart.library.io) 'native.dart';
final example = "import 'example.dart';";
''',
    ).unit;
    expect(_dependencies('lib/core/service.dart', unit), [
      'lib/shared/api.dart',
      'lib/core/stub.dart',
      'lib/core/native.dart',
    ]);
  });

  test('基础设施与数据层独立于页面，生成执行独立于队列、助手和作品', () {
    final violations = <String>[];
    for (final MapEntry(key: path, value: targets) in dependencies.entries) {
      final core = path.startsWith('lib/core/');
      final infrastructure = path.startsWith('lib/infrastructure/');
      final foundation =
          core ||
          infrastructure ||
          path.startsWith('lib/shared/') ||
          path.startsWith('lib/design_system/');
      final data =
          path.contains('/data/') ||
          core ||
          infrastructure ||
          path.startsWith('lib/mobile/core/') ||
          path.startsWith('lib/desktop/core/') ||
          path.contains('/database/');
      final execution = path.startsWith('lib/features/generation/providers/');
      final business =
          path.startsWith('lib/features/') || path.startsWith('lib/desktop/');
      if (!foundation && !business && !data && !execution) continue;
      for (final target in targets) {
        if (business && _isRoutingImplementation(target) ||
            foundation && target.startsWith('lib/features/') ||
            data &&
                (_presentation.hasMatch(target) ||
                    (business || foundation) &&
                        target.startsWith('lib/app/composition/')) ||
            execution && _callers.hasMatch(target)) {
          violations.add('$path -> $target');
        }
      }
    }
    expect(violations, isEmpty);
  });

  test('主题、通用组件和业务逻辑保持各自依赖方向', () {
    final violations = <String>[];
    for (final MapEntry(key: path, value: targets) in dependencies.entries) {
      final theme = path.startsWith('lib/design_system/theme/');
      final design = path.startsWith('lib/design_system/');
      final shared = path.startsWith('lib/shared/');
      final businessLogic = _businessLogic.hasMatch(path);
      for (final target in targets) {
        if (shared && target.startsWith('lib/design_system/') ||
            design && target.startsWith('lib/app/') ||
            theme &&
                target.startsWith('lib/design_system/') &&
                !target.startsWith('lib/design_system/theme/') ||
            businessLogic && _featurePresentation.hasMatch(target)) {
          violations.add('$path -> $target');
        }
      }
    }
    expect(violations, isEmpty);
  });

  test('常规搜索入口使用公共搜索控件，禁止另写前缀搜索图标', () {
    expect(
      duplicatedSearch,
      isEmpty,
      reason: '带搜索图标的常规检索框应使用 CollectionSearchField。',
    );
  });
}

Iterable<String> _dependencies(String path, CompilationUnit unit) sync* {
  final base = Uri.parse(path);
  for (final directive in unit.directives.whereType<NamespaceDirective>()) {
    for (final literal in [
      directive.uri,
      for (final condition in directive.configurations) condition.uri,
    ]) {
      final uri = literal.stringValue!;
      if (uri.startsWith('package:nai_launcher/')) {
        yield uri.replaceFirst('package:nai_launcher/', 'lib/');
      } else if (!Uri.parse(uri).hasScheme) {
        final target = base.resolve(uri).path;
        if (target.startsWith('lib/')) yield target;
      }
    }
  }
}

bool _nativeSearch(NamedArgument argument) =>
    argument.name.lexeme == 'prefixIcon' &&
    _nativeSearchDecoration.hasMatch(argument.argumentExpression.toSource());

bool _isRoutingImplementation(String path) =>
    path.startsWith('lib/app/routing/') &&
    path != 'lib/app/routing/app_routes.dart' &&
    path != 'lib/app/routing/app_navigation.dart';

final _presentation = RegExp(
  r'/(presentation|screens|widgets|adaptive|themes)/',
);
final _callers = RegExp(r'^lib/features/(queue|agent|artwork)/');
final _businessLogic = RegExp(
  r'^lib/features/[^/]+/(?:(?!screens/|widgets/|presentation/)[^/]+/)*'
  r'(application|domain|providers|data|services)/',
);
final _featurePresentation = RegExp(
  r'^lib/(?:features/[^/]+|desktop|mobile)/(?:[^/]+/)*'
  r'(?:screens|widgets|dialogs)/',
);
final _appPresentation = RegExp(r'^lib/(app|features|desktop|mobile)/');
final _nativeSearchDecoration = RegExp(
  r'^(?:const\s+)?Icon\(\s*Icons\.search(?:_[a-z]+)?\b',
);
