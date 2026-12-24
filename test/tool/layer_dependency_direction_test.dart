import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('基础设施与数据层独立于页面，生成执行独立于队列、助手和作品', () {
    final violations = <String>[];
    for (final file in Directory(
      'lib',
    ).listSync(recursive: true).whereType<File>()) {
      final path = file.path.replaceAll('\\', '/');
      if (!path.endsWith('.dart') ||
          path.endsWith('.g.dart') ||
          path.endsWith('.freezed.dart')) {
        continue;
      }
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
      final source = file.readAsStringSync();
      for (final directive in _directive.allMatches(source)) {
        final uri = directive.group(1)!;
        final target = uri.startsWith('package:nai_launcher/')
            ? uri.replaceFirst('package:nai_launcher/', 'lib/')
            : Uri.parse(path).resolve(uri).path;
        if (!target.startsWith('lib/')) continue;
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
}

bool _isRoutingImplementation(String path) =>
    path.startsWith('lib/app/routing/') &&
    path != 'lib/app/routing/app_routes.dart' &&
    path != 'lib/app/routing/app_navigation.dart';

final _directive = RegExp(
  r'''^\s*(?:import|export)\s+['"]([^'"]+)['"]''',
  multiLine: true,
);
final _presentation = RegExp(
  r'/(presentation|screens|widgets|adaptive|themes)/',
);
final _callers = RegExp(r'^lib/features/(queue|agent|artwork)/');
