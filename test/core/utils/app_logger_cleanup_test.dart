import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:nai_launcher/core/utils/app_logger.dart';

import '../../helpers/isolated_app_log_directory.dart';

void main() {
  test('启动时按修改时间轮换正式与测试日志，并保留其他文件', () async {
    final directory = createIsolatedAppLogDirectory('log_rotation_');
    addTearDown(() => deleteIsolatedAppLogDirectory(directory));

    Future<File> seed(String name, int day) async {
      final file = File('${directory.path}${Platform.pathSeparator}$name');
      await file.writeAsString(name);
      await file.setLastModified(DateTime.utc(2024, 1, day));
      return file;
    }

    // 文件名、写入顺序和修改时间刻意不同，避免把按名字或目录枚举排序当成正确结果。
    final second = await seed('test_20230104_120000.log', 4);
    await seed('app_20230105_120000.log', 2);
    final newest = await seed('app_20230101_120000.log', 5);
    await seed('test_20230103_120000.log', 3);
    final other = await seed('other.log', 6);
    final note = await seed('data.txt', 1);

    await AppLogger.initialize(isTestEnvironment: true);

    final current = AppLogger.currentLogFile!;
    final listed = await AppLogger.getLogFiles();
    expect(listed.map((file) => file.path), [
      current,
      newest.path,
      second.path,
    ]);
    // 读取接口有数量上限，需同时检查磁盘，才能发现只隐藏旧文件却未清理的故障。
    expect(
      await directory.list().map((file) => file.path).toList(),
      unorderedEquals([
        current,
        newest.path,
        second.path,
        other.path,
        note.path,
      ]),
    );
    expect(await other.readAsString(), 'other.log');
    expect(await note.readAsString(), 'data.txt');
  });

  group('日志级别门禁', () {
    tearDown(() {
      AppLogger.debugSetMinimumLevelForTesting(null);
    });

    test('低于最低级别的惰性调试日志不会构建消息', () async {
      await AppLogger.initialize(
        isTestEnvironment: true,
        enableFileLogging: false,
      );
      AppLogger.debugSetMinimumLevelForTesting(Level.warning);

      var messageBuilt = false;
      AppLogger.d(() {
        messageBuilt = true;
        return 'expensive debug message';
      }, 'AppLoggerTest');

      expect(messageBuilt, isFalse);
    });

    test('达到最低级别的惰性警告日志会构建消息', () async {
      await AppLogger.initialize(
        isTestEnvironment: true,
        enableFileLogging: false,
      );
      AppLogger.debugSetMinimumLevelForTesting(Level.warning);

      var messageBuilt = false;
      AppLogger.w(() {
        messageBuilt = true;
        return 'warning message';
      }, 'AppLoggerTest');

      expect(messageBuilt, isTrue);
    });
  });
}
