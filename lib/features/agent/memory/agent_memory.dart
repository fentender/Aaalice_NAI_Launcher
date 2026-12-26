import '../agent/private_data_guard.dart';

enum MemoryScope { user, model, project }

enum MemoryCategory { preference, modelExperience, projectSetting, feedback }

enum MemorySource { explicit, learned, userEdited }

typedef MemoryOwner = ({MemoryScope scope, String key, String label});
typedef MemoryVersion = ({String id, int revision});

class MemoryEntry {
  const MemoryEntry({
    required this.version,
    required this.owner,
    required this.category,
    required this.source,
    required this.topic,
    required this.content,
  });

  final MemoryVersion version;
  final MemoryOwner owner;
  final MemoryCategory category;
  final MemorySource source;
  final String topic;
  final String content;

  Map<String, dynamic> reference() => {
    'id': version.id,
    'revision': version.revision,
    'scope': owner.scope.name,
    'category': category.name,
    'source': source.name,
    'topic': topic,
  };
}

class MemoryRejection implements Exception {
  const MemoryRejection(this.code, this.message);

  final String code;
  final String message;
}

String memoryText(String value, {required int limit}) {
  final text = value.trim();
  if (text.isEmpty || text.length > limit) {
    throw MemoryRejection('invalid_memory_text', 'Use 1–$limit characters.');
  }
  // 自然语言标签也交给现有的字面凭证识别，识别时不改动最终保存的正文。
  final credentialText = text.replaceAllMapped(
    _credentialLabel,
    (match) => '${match[1]}_${match[2]}',
  );
  if (PrivateDataGuard.detect(credentialText) != null ||
      _privateAssignment.hasMatch(text) ||
      RegExp(
        r'[\w.+-]+@[\w.-]+\.[a-z]{2,}',
        caseSensitive: false,
      ).hasMatch(text)) {
    throw const MemoryRejection(
      'private_memory_text',
      'Summarize without credentials, personal contact details or private paths.',
    );
  }
  return text;
}

final _credentialLabel = RegExp(
  r'\b(api|access|refresh|client|private)\s+(key|token|secret)\b',
  caseSensitive: false,
);

final _privateAssignment = RegExp(
  r'(密码|口令|配对码|验证码|密钥|身份证号|手机号)\s*(?:[:：=]|是|为)\s*[\w+/.-]{4,}',
);
