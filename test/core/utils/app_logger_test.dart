import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart' show Level, LogEvent, OutputEvent;
import 'package:nai_launcher/core/utils/app_logger.dart';

import '../../helpers/isolated_app_log_directory.dart';

/// 日志系统全面测试
///
/// 测试内容：
/// 1. 日志文件创建
/// 2. 日志内容写入
/// 3. 缺失日志目录的创建
/// 4. 正式/测试环境区分
/// 5. 文件命名规则
void main() {
  group('日志系统测试', () {
    late Directory tempDir;

    setUp(() async {
      // 创建临时目录用于测试
      tempDir = createIsolatedAppLogDirectory('log_test_');
    });

    tearDown(() async {
      // 清理临时目录
      await deleteIsolatedAppLogDirectory(tempDir);
    });

    for (final (testing, prefix) in [(false, 'app'), (true, 'test')]) {
      test('初始化为 $prefix 环境创建带毫秒时间戳的日志文件', () async {
        await AppLogger.initialize(isTestEnvironment: testing);

        final file = File(AppLogger.currentLogFile!);
        expect(await file.exists(), isTrue);
        expect(file.parent.path, tempDir.path);
        expect(
          file.uri.pathSegments.last,
          matches(RegExp('^${prefix}_' r'\d{8}_\d{6}_\d{3}\.log$')),
        );
      });
    }

    test('日志内容正确写入文件', () async {
      await AppLogger.initialize(isTestEnvironment: true);

      // 写入各种级别的日志
      AppLogger.d('调试信息', 'TestTag');
      AppLogger.i('普通信息', 'TestTag');
      AppLogger.w('警告信息', 'TestTag');
      AppLogger.e('错误信息', Exception('测试异常'), StackTrace.current, 'TestTag');

      // 等待写入完成
      await AppLogger.flush();

      // 读取日志文件内容
      final logFile = AppLogger.currentLogFile;
      final content = await File(logFile!).readAsString();

      // 验证内容包含所有日志
      expect(content, contains('调试信息'));
      expect(content, contains('普通信息'));
      expect(content, contains('警告信息'));
      expect(content, contains('错误信息'));
      expect(content, contains('[TestTag]'));
    });

    test('文本、异常对象和认证日志中的网址统一脱敏后落盘', () async {
      await AppLogger.initialize(isTestEnvironment: true);

      AppLogger.w(
        'warning https://warn-user:warn-pass@example.test/warning?ex=123#frag',
      );
      AppLogger.e(
        'request failed',
        HttpException(
          'closed',
          uri: Uri.parse(
            'https://error-user:error-pass@example.test/error?hm=456#frag',
          ),
        ),
      );
      AppLogger.auth(
        'connect https://auth-user:auth-pass@example.test/auth?login=bob#frag',
      );
      await AppLogger.flush();

      final content = await File(AppLogger.currentLogFile!).readAsString();
      expect(content, contains('https://example.test/warning'));
      expect(content, contains('https://example.test/error'));
      expect(content, contains('https://example.test/auth'));
      for (final privateText in [
        '?',
        '#frag',
        'warn-user',
        'warn-pass',
        'error-user',
        'error-pass',
        'auth-user',
        'auth-pass',
        'ex=',
        'hm=',
        'bob',
      ]) {
        expect(content, isNot(contains(privateText)));
      }
    });

    test('错误日志之后紧跟的日志不会丢失', () async {
      await AppLogger.initialize(isTestEnvironment: true);

      AppLogger.e('错误信息', Exception('测试异常'), null, 'TestTag');
      AppLogger.i('紧跟错误的日志', 'TestTag');
      await AppLogger.flush();

      final content = await File(AppLogger.currentLogFile!).readAsString();
      expect(content, contains('紧跟错误的日志'));
    });

    test('网络日志格式正确', () async {
      await AppLogger.initialize(isTestEnvironment: true);

      // 记录网络请求
      AppLogger.network(
        'GET',
        'https://api.example.com/test',
        data: {'key': 'value'},
      );

      await AppLogger.flush();

      final logFile = AppLogger.currentLogFile;
      final content = await File(logFile!).readAsString();

      expect(content, contains('[HTTP] GET https://api.example.com/test'));
    });

    test('认证日志脱敏处理正确', () async {
      await AppLogger.initialize(isTestEnvironment: true);

      // 记录认证日志（包含敏感信息）
      AppLogger.auth(
        '用户登录',
        email: 'test@example.com',
        success: true,
      );

      await AppLogger.flush();

      final logFile = AppLogger.currentLogFile;
      final content = await File(logFile!).readAsString();

      // 验证邮箱已脱敏
      expect(content, contains('te***@example.com'));
      expect(content, isNot(contains('test@example.com')));
    });

    test('加密日志脱敏处理正确', () async {
      await AppLogger.initialize(isTestEnvironment: true);

      AppLogger.crypto(
        '生成密钥',
        email: 'user@example.com',
        keyLength: 256,
        success: true,
      );

      await AppLogger.flush();

      final logFile = AppLogger.currentLogFile;
      final content = await File(logFile!).readAsString();

      expect(content, contains('us***@example.com'));
      expect(content, contains('keyLength: 256'));
    });

    test('getLogFiles返回按时间倒序排列', () async {
      // 日志目录已隔离，需预置一个更旧的日志才有可比较的两个文件
      final olderLog = File(
        '${tempDir.path}${Platform.pathSeparator}test_20000101_000000_000.log',
      );
      await olderLog.writeAsString('旧日志内容');
      await olderLog.setLastModified(DateTime(2000));

      await AppLogger.initialize(isTestEnvironment: true);

      // 获取日志文件列表
      final files = await AppLogger.getLogFiles();

      // 验证是按时间倒序排列（最新的在前）
      expect(
        files.map((file) => file.path),
        [AppLogger.currentLogFile, olderLog.path],
      );
    });

    test('首次开启日志会创建缺失的目录并在其中写入文件', () async {
      final logs = Directory('${tempDir.path}${Platform.pathSeparator}logs');
      AppLogger.debugSetLogDirectoryForTesting(logs.path);
      expect(await logs.exists(), isFalse);

      await AppLogger.initialize(isTestEnvironment: true);

      expect(AppLogger.logDirectory, logs.path);
      final file = File(AppLogger.currentLogFile!);
      expect(file.parent.path, logs.path);
      expect(await file.exists(), isTrue);
    });

    test('长文本自动截断', () async {
      await AppLogger.initialize(isTestEnvironment: true);

      // 记录一个很长的响应
      final longText = 'x' * 1000;
      AppLogger.network(
        'GET',
        'https://api.example.com/data',
        response: longText,
      );

      await AppLogger.flush();

      final logFile = AppLogger.currentLogFile;
      final content = await File(logFile!).readAsString();

      // 验证包含截断标记
      expect(content, contains('... (truncated)'));
    });
  });

  group('FileOutput', () {
    late Directory tempDir;
    late File logFile;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('file_output_test_');
      logFile = File('${tempDir.path}${Platform.pathSeparator}test_output.log');
    });

    tearDown(() async {
      await tempDir.delete(recursive: true);
    });

    test('init 完成时日志文件已经创建', () async {
      final output = FileOutput(file: logFile);

      await output.init();

      expect(output.isOpen, isTrue);
      expect(logFile.existsSync(), isTrue);
      await output.destroy();
    });

    test('flush 进行中写入的日志按顺序落盘', () async {
      final output = FileOutput(file: logFile);
      await output.init();

      output.output(_event('第一行'));
      final inFlight = output.flush();
      output.output(_event('第二行'));
      await inFlight;
      await output.flush();

      expect(await logFile.readAsString(), '第一行\n第二行\n');
      await output.destroy();
    });

    test('重复 init 与 flush 进行中 destroy 都会释放文件句柄', () async {
      final output = FileOutput(file: logFile);
      await output.init();
      await output.init();

      output.output(_event('最后一行'));
      unawaited(output.flush());
      await output.destroy();

      expect(await logFile.readAsString(), '最后一行\n');
      logFile.deleteSync();
      expect(logFile.existsSync(), isFalse);
    });

    test('无法打开文件时不抛错且 isOpen 为 false', () async {
      final output = FileOutput(
        file: File(
          '${tempDir.path}${Platform.pathSeparator}missing'
          '${Platform.pathSeparator}test_output.log',
        ),
      );

      await output.init();
      output.output(_event('无处可写'));
      await output.flush();
      await output.destroy();

      expect(output.isOpen, isFalse);
    });
  });
}

OutputEvent _event(String line) =>
    OutputEvent(LogEvent(Level.info, line), [line]);
