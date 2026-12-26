import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import 'agent_memory.dart';

final agentMemoryStoreAtProvider = Provider.family<AgentMemoryStore, String>(
  (_, path) => AgentMemoryStore(Directory(path)),
);

final agentMemoryStoreProvider = FutureProvider<AgentMemoryStore>((ref) async {
  final support = await getApplicationSupportDirectory();
  return ref.watch(agentMemoryStoreAtProvider(support.path));
});

/// 单条操作在 SQLite 事务内完成。数据库按需打开，完成后立即释放。
class AgentMemoryStore {
  AgentMemoryStore(Directory support)
    : directory = Directory(directoryPath(support));

  static String directoryPath(Directory support) =>
      p.join(support.path, 'agent-long-term-memory');

  final Directory directory;
  final _changes = ValueNotifier(0);
  ValueListenable<int> get changes => _changes;

  List<MemoryEntry> list(String query, {Iterable<MemoryOwner>? owners}) {
    final scopes = owners?.toList();
    if (scopes?.isEmpty == true) return const [];
    final filter = scopes == null
        ? ''
        : 'AND (${scopes.map((_) => '(scope = ? AND owner = ?)').join(' OR ')})';
    return _withDatabase((db) {
      final entries = db.select(
        '''
        SELECT * FROM memory WHERE content IS NOT NULL $filter
          AND instr(lower(topic || ' ' || content || ' ' || label), lower(?)) > 0
        ORDER BY CASE source WHEN 'userEdited' THEN 0 WHEN 'explicit' THEN 1 ELSE 2 END,
          modified DESC, id
        ${scopes == null ? '' : 'LIMIT 8'}
        ''',
        [
          if (scopes != null)
            for (final owner in scopes) ...[owner.scope.name, owner.key],
          query.trim(),
        ],
      );
      return entries.map(_entry).toList(growable: false);
    });
  }

  MemoryEntry? read(String id, {Iterable<MemoryOwner>? owners}) =>
      _withDatabase((db) => _read(db, id, owners));

  List<MemoryEntry> recall(
    List<MemoryVersion> versions,
    List<MemoryOwner> owners,
  ) => versions.isEmpty
      ? const []
      : _withDatabase(
          (db) => [
            for (final version in versions)
              if (_read(db, version.id, owners) case final entry?
                  when entry.version == version)
                entry,
          ],
        );

  ({MemoryEntry entry, bool saved}) save({
    required MemoryOwner owner,
    required MemoryCategory category,
    required MemorySource source,
    required String topic,
    required String content,
  }) {
    topic = memoryText(topic, limit: 100);
    content = memoryText(content, limit: 1200);
    final topicKey = _fingerprint(topic);
    final valueKey = _fingerprint(content);
    final result = _write((db) {
      final rows = db.select(
        '''
        SELECT * FROM memory WHERE scope = ? AND owner = ? AND category = ?
          AND (topic_key = ? OR value_key = ?)
        ORDER BY content IS NOT NULL, topic_key != ?
        ''',
        [
          owner.scope.name,
          owner.key,
          category.name,
          topicKey,
          valueKey,
          topicKey,
        ],
      );
      if (rows.where((row) => row['content'] != null).firstOrNull
          case final row?) {
        final existing = _entry(row);
        if (row['value_key'] != valueKey) {
          throw const MemoryRejection(
            'memory_exists',
            'This topic already exists. Search and read its latest revision before correcting it.',
          );
        }
        if (source == MemorySource.explicit &&
            existing.source == MemorySource.learned) {
          return (
            entry: _replace(db, existing, topic, content, source),
            saved: true,
          );
        }
        return (entry: existing, saved: false);
      }
      if (rows.isNotEmpty && source != MemorySource.explicit) {
        throw const MemoryRejection(
          'memory_removed',
          'The user removed this memory.',
        );
      }
      final id = const Uuid().v4();
      db.execute(
        '''
        INSERT INTO memory VALUES (?, 1, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ''',
        [
          id,
          owner.scope.name,
          owner.key,
          owner.label,
          category.name,
          source.name,
          topic,
          content,
          topicKey,
          valueKey,
          DateTime.now().millisecondsSinceEpoch,
        ],
      );
      return (entry: _read(db, id, null)!, saved: true);
    });
    if (result.saved) _changes.value++;
    return result;
  }

  MemoryEntry update(
    MemoryVersion version, {
    required String topic,
    required String content,
    required MemorySource source,
    Iterable<MemoryOwner>? owners,
  }) {
    topic = memoryText(topic, limit: 100);
    content = memoryText(content, limit: 1200);
    final entry = _write((db) {
      final before = _requireVersion(db, version, owners);
      if (source == MemorySource.learned &&
          before.source != MemorySource.learned) {
        throw const MemoryRejection(
          'memory_user_owned',
          'A learned memory cannot replace a user-confirmed memory.',
        );
      }
      final collision = db.select(
        '''
        SELECT content, value_key FROM memory WHERE scope = ? AND owner = ? AND category = ?
          AND id != ? AND (topic_key = ? OR value_key = ?)
        ''',
        [
          before.owner.scope.name,
          before.owner.key,
          before.category.name,
          version.id,
          _fingerprint(topic),
          _fingerprint(content),
        ],
      );
      if (collision.any(
        (row) =>
            row['content'] != null ||
            source == MemorySource.learned &&
                row['value_key'] == _fingerprint(content),
      )) {
        throw const MemoryRejection(
          'duplicate_memory',
          'This memory duplicates another entry.',
        );
      }
      if (_fingerprint(before.topic) != _fingerprint(topic) ||
          _fingerprint(before.content) != _fingerprint(content)) {
        _retainRemovedIdentity(db, before);
      }
      return _replace(db, before, topic, content, source);
    });
    _changes.value++;
    return entry;
  }

  void delete(MemoryVersion version, {Iterable<MemoryOwner>? owners}) {
    _write((db) {
      _requireVersion(db, version, owners);
      db.execute(
        '''
        UPDATE memory SET revision = revision + 1, content = NULL, topic = NULL,
          label = '' WHERE id = ?
        ''',
        [version.id],
      );
    });
    _changes.value++;
  }

  MemoryEntry? _read(Database db, String id, Iterable<MemoryOwner>? owners) {
    final row = db.select(
      'SELECT * FROM memory WHERE id = ? AND content IS NOT NULL',
      [id],
    ).firstOrNull;
    if (row == null) return null;
    final entry = _entry(row);
    return owners == null ||
            owners.any(
              (owner) =>
                  owner.scope == entry.owner.scope &&
                  owner.key == entry.owner.key,
            )
        ? entry
        : null;
  }

  MemoryEntry _requireVersion(
    Database db,
    MemoryVersion version,
    Iterable<MemoryOwner>? owners,
  ) {
    final entry = _read(db, version.id, owners);
    if (entry?.version != version) {
      throw const MemoryRejection(
        'memory_unavailable',
        'Memory is missing, out of scope or changed. Read its current revision.',
      );
    }
    return entry!;
  }

  MemoryEntry _replace(
    Database db,
    MemoryEntry before,
    String topic,
    String content,
    MemorySource source,
  ) {
    db.execute(
      '''
      UPDATE memory SET revision = revision + 1, topic = ?, content = ?,
        source = ?, topic_key = ?, value_key = ?, modified = ? WHERE id = ?
      ''',
      [
        topic,
        content,
        source.name,
        _fingerprint(topic),
        _fingerprint(content),
        DateTime.now().millisecondsSinceEpoch,
        before.version.id,
      ],
    );
    return _read(db, before.version.id, null)!;
  }

  void _retainRemovedIdentity(Database db, MemoryEntry before) {
    db.execute(
      '''
      INSERT INTO memory SELECT ?, revision, scope, owner, '', category,
        source, NULL, NULL, topic_key, value_key, modified FROM memory WHERE id = ?
      ''',
      [const Uuid().v4(), before.version.id],
    );
  }

  T _write<T>(T Function(Database) operation) => _withDatabase((db) {
    db.execute('BEGIN IMMEDIATE');
    try {
      final value = operation(db);
      db.execute('COMMIT');
      return value;
    } finally {
      if (!db.autocommit) db.execute('ROLLBACK');
    }
  });

  T _withDatabase<T>(T Function(Database) operation) {
    directory.createSync(recursive: true);
    final db = sqlite3.open(p.join(directory.path, 'memory.sqlite'));
    try {
      db.execute('PRAGMA secure_delete = ON');
      db.execute('PRAGMA busy_timeout = 1000');
      db.execute('''
        CREATE TABLE IF NOT EXISTS memory (
          id TEXT PRIMARY KEY, revision INTEGER NOT NULL, scope TEXT NOT NULL,
          owner TEXT NOT NULL, label TEXT NOT NULL, category TEXT NOT NULL,
          source TEXT NOT NULL, topic TEXT, content TEXT,
          topic_key TEXT NOT NULL, value_key TEXT NOT NULL, modified INTEGER NOT NULL
        )
        ''');
      db.execute(
        'CREATE INDEX IF NOT EXISTS memory_scope ON memory(scope, owner, category)',
      );
      return operation(db);
    } finally {
      db.dispose();
    }
  }

  static String _fingerprint(String value) => sha256
      .convert(utf8.encode(value.toLowerCase().replaceAll(RegExp(r'\s+'), ' ')))
      .toString();

  static MemoryEntry _entry(Row row) => MemoryEntry(
    version: (id: row['id'] as String, revision: row['revision'] as int),
    owner: (
      scope: MemoryScope.values.byName(row['scope'] as String),
      key: row['owner'] as String,
      label: row['label'] as String,
    ),
    category: MemoryCategory.values.byName(row['category'] as String),
    source: MemorySource.values.byName(row['source'] as String),
    topic: row['topic'] as String,
    content: row['content'] as String,
  );
}
