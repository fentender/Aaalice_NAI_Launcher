import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/desktop/core/mcp/mcp_discovery_file.dart';
import 'package:nai_launcher/desktop/core/mcp/mcp_server_constants.dart';

void main() {
  late Directory tempDir;
  late McpDiscoveryFileStore store;

  McpDiscoveryDocument document({int port = 20624}) => McpDiscoveryDocument(
    port: port,
    pid: 4242,
    startedAt: DateTime.utc(2026, 5, 7, 10, 30),
    token: 'discovery-token',
    protocolVersions: const ['2025-06-18', '2025-11-25'],
    appVersion: '4.2.1',
  );

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mcp_discovery_file_test_');
    store = McpDiscoveryFileStore(directory: tempDir);
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('write then read round-trips every field', () async {
    await store.write(document());

    final restored = await store.read();

    expect(restored, isNotNull);
    expect(restored!.schemaVersion, McpDiscoveryDocument.currentSchemaVersion);
    expect(restored.port, 20624);
    expect(
      restored.endpoint.toString(),
      'http://${McpServerDefaults.loopbackHost}:20624'
      '${McpServerDefaults.endpointPath}',
    );
    expect(restored.pid, 4242);
    expect(restored.startedAt, DateTime.utc(2026, 5, 7, 10, 30));
    expect(restored.token, 'discovery-token');
    expect(restored.protocolVersions, ['2025-06-18', '2025-11-25']);
    expect(restored.appVersion, '4.2.1');
  });

  test('write leaves no temp files behind', () async {
    await store.write(document());
    await store.write(document(port: 14020));

    final names = tempDir
        .listSync()
        .map((entity) => entity.uri.pathSegments.last)
        .toList();

    expect(names, [McpServerDefaults.discoveryFileName]);
    expect((await store.read())!.port, 14020);
  });

  test('a failed write surfaces the error and leaves no temp file', () async {
    // A directory sitting on the target path makes the final rename fail.
    await Directory(store.file.path).create();

    await expectLater(
      store.write(document()),
      throwsA(isA<FileSystemException>()),
    );

    final entries = tempDir.listSync();
    expect(entries, hasLength(1));
    expect(entries.where((entity) => entity.path.endsWith('.tmp')), isEmpty);
  });

  test('write restricts the directory and temp file to the owner', () async {
    final calls = <({String path, String mode, int size})>[];
    final guarded = McpDiscoveryFileStore(
      directory: tempDir,
      restrictToOwner: (path, mode) async {
        final candidate = File(path);
        calls.add((
          path: path,
          mode: mode,
          size: candidate.existsSync() ? candidate.lengthSync() : -1,
        ));
      },
    );

    await guarded.write(document());

    expect(calls, hasLength(2));
    expect(calls.first.path, tempDir.path);
    expect(calls.first.mode, '700');
    expect(calls.last.path, endsWith('.tmp'));
    expect(calls.last.mode, '600');
    // The token must not reach the disk before the file is owner-only.
    expect(calls.last.size, 0);
    expect((await guarded.read())!.token, 'discovery-token');
  });

  test('a refused permission change keeps the published file', () async {
    await store.write(document());
    final published = await store.file.readAsString();

    final guarded = McpDiscoveryFileStore(
      directory: tempDir,
      restrictToOwner: (path, mode) async {
        if (mode == '600') {
          throw const FileSystemException('permission change refused');
        }
      },
    );

    await expectLater(
      guarded.write(document(port: 14020)),
      throwsA(isA<FileSystemException>()),
    );

    expect(await store.file.readAsString(), published);
    expect(
      tempDir.listSync().where((entity) => entity.path.endsWith('.tmp')),
      isEmpty,
    );
  });

  test('替换文件被拒绝时旧服务仍可发现，临时文件被清理', () async {
    await store.write(document());
    final published = store.file;
    final host = Zone.current;
    final denied = FileSystemException('目标正被占用', published.path);
    final guarded = McpDiscoveryFileStore(
      directory: tempDir,
      restrictToOwner: (_, _) async {},
    );

    await expectLater(
      IOOverrides.runZoned(
        () => guarded.write(document(port: 14020)),
        createFile: (path) {
          final file = host.run(() => File(path));
          return path == published.path ? file : _BusyDestination(file, denied);
        },
      ),
      throwsA(same(denied)),
    );

    expect((await store.read())?.toJson(), document().toJson());
    expect(tempDir.listSync().map((entry) => entry.path), [published.path]);
  });

  test('reading a missing file returns null', () async {
    expect(await store.read(), isNull);
  });

  for (final (reason, content) in [
    ('损坏的 JSON', 'not json at all'),
    ('不支持的版本', jsonEncode(document().toJson()..['schema_version'] = 99)),
    ('缺少令牌', jsonEncode(document().toJson()..remove('token'))),
  ]) {
    test('发现文件$reason时明确报告格式错误', () async {
      await store.file.writeAsString(content);
      await expectLater(store.read(), throwsA(isA<FormatException>()));
    });
  }

  test('delete removes the file and tolerates a missing one', () async {
    await store.write(document());
    expect(store.file.existsSync(), isTrue);

    await store.delete();
    expect(store.file.existsSync(), isFalse);

    await store.delete();
    expect(store.file.existsSync(), isFalse);
  });
}

/// 只让最后的文件替换失败，写入和清理仍使用临时目录里的真实文件。
class _BusyDestination extends Fake implements File {
  _BusyDestination(this.file, this.error);

  final File file;
  final FileSystemException error;

  @override
  String get path => file.path;

  @override
  Future<File> create({bool recursive = false, bool exclusive = false}) async {
    await file.create(recursive: recursive, exclusive: exclusive);
    return this;
  }

  @override
  Future<File> writeAsString(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) async {
    await file.writeAsString(
      contents,
      mode: mode,
      encoding: encoding,
      flush: flush,
    );
    return this;
  }

  @override
  Future<File> rename(String newPath) async {
    expect(newPath, error.path);
    throw error;
  }

  @override
  Future<bool> exists() => file.exists();

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      file.delete(recursive: recursive);
}
