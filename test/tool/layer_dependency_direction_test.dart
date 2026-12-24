import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('基础设施与数据层独立于页面，生成执行独立于队列、助手和作品', () {
    final violations = <String>[];
    for (final (path, source) in _appSources()) {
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
      for (final target in _dependencies(path, source)) {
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
    for (final (path, source) in _appSources()) {
      final theme = path.startsWith('lib/design_system/theme/');
      final design = path.startsWith('lib/design_system/');
      final shared = path.startsWith('lib/shared/');
      final businessLogic = _businessLogic.hasMatch(path);
      for (final target in _dependencies(path, source)) {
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

  test('常规搜索入口共用搜索控件的图标、焦点和清除', () {
    final duplicatedSearch = <String>[];
    for (final (path, source) in _appSources()) {
      if (_appPresentation.hasMatch(path) &&
          _nativeSearchDecoration.hasMatch(source)) {
        duplicatedSearch.add(path);
      }
    }
    expect(
      duplicatedSearch,
      isEmpty,
      reason: '带搜索图标的常规检索框应使用 CollectionSearchField。',
    );
  });
}

Iterable<(String, String)> _appSources() sync* {
  for (final file in Directory(
    'lib',
  ).listSync(recursive: true).whereType<File>()) {
    final path = file.path.replaceAll('\\', '/');
    if (path.endsWith('.dart') &&
        !path.endsWith('.g.dart') &&
        !path.endsWith('.freezed.dart')) {
      yield (path, file.readAsStringSync());
    }
  }
}

Iterable<String> _dependencies(String path, String source) sync* {
  final base = Uri.parse(path);
  for (final directive in _directive.allMatches(source)) {
    for (final match in _quotedUri.allMatches(directive.group(0)!)) {
      final uri = match.group(1)!;
      final target = uri.startsWith('package:nai_launcher/')
          ? uri.replaceFirst('package:nai_launcher/', 'lib/')
          : base.resolve(uri).path;
      if (target.startsWith('lib/')) yield target;
    }
  }
}

bool _isRoutingImplementation(String path) =>
    path.startsWith('lib/app/routing/') &&
    path != 'lib/app/routing/app_routes.dart' &&
    path != 'lib/app/routing/app_navigation.dart';

final _directive = RegExp(r'^\s*(?:import|export)\s+[^;]+;', multiLine: true);
final _quotedUri = RegExp(r'''['"]([^'"]+)['"]''');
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
  r'prefixIcon\s*:\s*(?:const\s+)?Icon\(\s*Icons\.search(?:_[a-z]+)?\b',
);
