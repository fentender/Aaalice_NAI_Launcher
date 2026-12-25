import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/dart_structure.dart';

// 实际执行顺序由 app_bootstrap_test 的阶段完成信号验证。
// 这里只检查真实启动入口把哪些依赖接到了首屏和后台阶段。
AstNode _phase(CompilationUnit unit, String name) {
  final argument = nodes<NamedArgument>(
    unit,
  ).singleWhere((argument) => argument.name.lexeme == name).argumentExpression;
  if (argument is SimpleIdentifier) {
    return nodes<FunctionDeclaration>(unit)
        .singleWhere((function) => function.name.lexeme == argument.name)
        .functionExpression;
  }
  return argument;
}

void main() {
  test('首屏只打开惰性历史盒，交互数据在主页阶段读取，相簿导入留到后台', () {
    final tasks = dartUnit(
      'lib/app/bootstrap/startup_initialization_provider.dart',
    );
    final critical = _phase(tasks, 'initializeCriticalServices');
    final shell = _phase(tasks, 'initializeMainShellData');
    final deferred = _phase(tasks, 'runDeferredDataMaintenance');
    final historyCalls = nodes<MethodInvocation>(critical)
        .where(
          (call) =>
              {'openBox', 'openLazyBox'}.contains(call.methodName.name) &&
              references(call.argumentList).contains('historyBox'),
        )
        .map((call) => call.methodName.name);
    expect(historyCalls, ['openLazyBox']);

    expect(
      references(shell),
      containsAll([
        'randomTagLibraryDataProvider',
        'randomPresetNotifierProvider',
        'tagLibraryNotifierProvider',
        'officialWordlistDataProvider',
        'rightPanelExpanded',
        'chatVisibleAtStartup',
        'agentChatNotifierProvider',
        'tagGroupCacheServiceProvider',
        'onlineGalleryNotifierProvider',
        'ensureGenerationHistoryRestored',
      ]),
    );
    const importAlbums = 'GalleryAlbumImportCoordinator';
    expect(references(critical), isNot(contains(importAlbums)));
    expect(references(shell), isNot(contains(importAlbums)));
    expect(references(deferred), contains(importAlbums));

    final startup = {
      ...references(tasks),
      ...references(dartUnit('lib/app/bootstrap/warmup_provider.dart')),
    };
    expect(
      startup.intersection({
        'IsolateMetadataService',
        'getTotalImageCount',
        'testNovelAIConnection',
        'pendingFonts',
        'startPostWarmupTasks',
        'initializeInteractiveReadiness',
      }),
      isEmpty,
    );
  });

  test('只读取生成或聊天状态不能触发历史加载', () {
    final generation = dartUnit(
      'lib/features/generation/providers/image_generation_provider.dart',
    );
    final build = nodes<MethodDeclaration>(
      generation,
    ).singleWhere((method) => method.name.lexeme == 'build');
    expect(
      references(build.body),
      isNot(contains('ensureGenerationHistoryRestored')),
    );

    final agent = dartUnit(
      'lib/features/agent/agent_chat/providers/agent_chat_notifier.dart',
    );
    final factory = nodes<VariableDeclaration>(
      agent,
    ).singleWhere((node) => node.name.lexeme == 'agentChatNotifierProvider');
    final immediate = nodes<NamedArgument>(factory)
        .singleWhere(
          (argument) => argument.name.lexeme == 'initializeImmediately',
        )
        .argumentExpression;
    expect((immediate as BooleanLiteral).value, isFalse);
  });

  test('预热完成后通过空闲调度进入维护，清理缓存和临时图片', () {
    final bootstrap = dartUnit('lib/app/bootstrap/bootstrap.dart');
    final afterWarmup = _phase(bootstrap, 'onWarmupComplete');
    final functions = {
      for (final f in bootstrap.declarations.whereType<FunctionDeclaration>())
        f.name.lexeme: f.functionExpression.body,
    };
    // 允许在回调中直接执行，也允许将独立任务提取为具名函数。
    Iterable<AstNode> withHelpers(AstNode entry) sync* {
      yield entry;
      for (final name in references(entry)) {
        if (functions[name] case final body?) yield body;
      }
    }

    final scheduled = withHelpers(afterWarmup).toList();
    final idle = [
      for (final body in scheduled)
        for (final call in nodes<MethodInvocation>(body))
          if (call.methodName.name == 'runWhenIdle' &&
              references(call).contains('InteractiveWorkGate'))
            ...withHelpers(call.argumentList),
    ];
    expect(scheduled.expand(references), isNot(contains('Timer')));
    expect(
      idle.expand(references),
      containsAll([
        'runDeferredDataMaintenance',
        'L2CacheCleaner',
        'checkAndClean',
        'TempImageService',
        'cleanupOldTempFiles',
      ]),
    );
  });
}
