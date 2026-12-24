import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nai_launcher/core/constants/storage_keys.dart';
import 'package:nai_launcher/infrastructure/storage/secure_storage_service.dart';

void main() {
  late _Storage backend;
  late SecureStorageService service;
  late Map<String, String> store;

  setUp(() async {
    backend = _Storage();
    store = <String, String>{};
    when(
      () => backend.write(
        key: any(named: 'key'),
        value: any(named: 'value'),
      ),
    ).thenAnswer((invocation) async {
      final key = invocation.namedArguments[#key] as String;
      final value = invocation.namedArguments[#value] as String?;
      if (value == null) {
        store.remove(key);
      } else {
        store[key] = value;
      }
    });
    when(() => backend.read(key: any(named: 'key'))).thenAnswer((invocation) async {
      final key = invocation.namedArguments[#key] as String;
      return store[key];
    });
    when(() => backend.delete(key: any(named: 'key'))).thenAnswer((invocation) async {
      final key = invocation.namedArguments[#key] as String;
      store.remove(key);
    });
    service = SecureStorageService(storage: backend);
    await service.deletePromptAssistantApiKey('xai');
    await service.deletePromptAssistantXaiOAuthSession('xai');
  });

  test('xAI OAuth 会话与 API Key 使用独立安全存储键且互不覆盖', () async {
    await service.savePromptAssistantApiKey('xai', 'xai-static-key');
    await service.savePromptAssistantXaiOAuthSession(
      'xai',
      '{"accessToken":"tok-1","refreshToken":"ref-1"}',
    );

    expect(
      store['${StorageKeys.promptAssistantApiKeyPrefix}xai'],
      'xai-static-key',
    );
    expect(
      store['${StorageKeys.promptAssistantXaiOAuthPrefix}xai'],
      '{"accessToken":"tok-1","refreshToken":"ref-1"}',
    );
    expect(await service.getPromptAssistantApiKey('xai'), 'xai-static-key');
    expect(
      await service.getPromptAssistantXaiOAuthSession('xai'),
      '{"accessToken":"tok-1","refreshToken":"ref-1"}',
    );

    await service.deletePromptAssistantXaiOAuthSession('xai');
    expect(await service.getPromptAssistantXaiOAuthSession('xai'), isNull);
    expect(await service.getPromptAssistantApiKey('xai'), 'xai-static-key');
  });

  test('写入失败时不污染内存缓存并向上抛出异常', () async {
    when(
      () => backend.write(
        key: '${StorageKeys.promptAssistantXaiOAuthPrefix}xai',
        value: any(named: 'value'),
      ),
    ).thenThrow(StateError('write failed'));

    await expectLater(
      service.savePromptAssistantXaiOAuthSession('xai', '{"accessToken":"a"}'),
      throwsStateError,
    );
    expect(await service.getPromptAssistantXaiOAuthSession('xai'), isNull);
  });
}

class _Storage extends Mock implements FlutterSecureStorage {}
