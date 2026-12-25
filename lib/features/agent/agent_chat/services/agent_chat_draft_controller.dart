import 'dart:convert';

import '../../agent/agent.dart';
import '../../agent/harness/harness_messages.dart';
import '../../agent/harness/harness_types.dart';
import '../../agent/harness/skills.dart';
import '../../agent/private_data_guard.dart';
import '../../agent/resources/agent_chat_resource_draft_store.dart';
import '../../agent/resources/agent_chat_resource_reference.dart';
import '../../agent/resources/agent_chat_resource_reference_codec.dart';
import '../../../../infrastructure/storage/local_storage_service.dart';
import '../../../../core/utils/app_logger.dart';
import '../models/agent_chat_prompt_envelope.dart';
import '../providers/agent_chat_state.dart';
import 'agent_resource_resolver.dart';

class AgentChatSessionDraft {
  const AgentChatSessionDraft({
    required this.resources,
    required this.composerText,
  });

  final List<AgentChatResourceReference> resources;
  final String composerText;
}

/// Owns persistence and availability checks for composer and resource drafts.
class AgentChatDraftController {
  AgentChatDraftController({
    required AgentChatResourceDraftStore resourceStore,
    required LocalStorageService localStorage,
    required AgentChatState Function() readState,
    required void Function(AgentChatState state) writeState,
    required AgentResourceResolver Function() createResourceResolver,
    required bool Function() isMounted,
  }) : _resourceStore = resourceStore,
       _localStorage = localStorage,
       _readState = readState,
       _writeState = writeState,
       _createResourceResolver = createResourceResolver,
       _isMounted = isMounted;

  final AgentChatResourceDraftStore _resourceStore;
  final LocalStorageService _localStorage;
  final AgentChatState Function() _readState;
  final void Function(AgentChatState) _writeState;
  final AgentResourceResolver Function() _createResourceResolver;
  final bool Function() _isMounted;

  Future<void>? _composerDraftSaveFuture;
  final _pendingComposerWrites = <String, String>{};
  final _sessionsWithResources = <String>{};

  Future<AgentChatSessionDraft> loadSession(String sessionId) async {
    final resources = await _resourceStore.load(sessionId);
    _observeResourceDraft(sessionId, resources);
    return AgentChatSessionDraft(
      resources: resources,
      composerText: readComposerText(sessionId),
    );
  }

  String readComposerText(String sessionId) =>
      _pendingComposerWrites[sessionId] ??
      _localStorage.getSetting<String>(
        'agent_chat_composer_draft:$sessionId',
        defaultValue: '',
      ) ??
      '';

  bool hasResourceDraft(String sessionId) =>
      _sessionsWithResources.contains(sessionId);

  Future<void> deleteSession(String sessionId) {
    _sessionsWithResources.remove(sessionId);
    return _resourceStore.deleteSession(sessionId);
  }

  Future<void> savePendingResources(
    String sessionId,
    List<AgentChatResourceReference> resources,
  ) {
    _observeResourceDraft(sessionId, resources);
    return _resourceStore.save(sessionId, resources);
  }

  void _observeResourceDraft(
    String sessionId,
    List<AgentChatResourceReference> resources,
  ) {
    if (resources.isEmpty) {
      _sessionsWithResources.remove(sessionId);
    } else {
      _sessionsWithResources.add(sessionId);
    }
  }

  Future<void> addPendingResource(AgentChatResourceReference reference) async {
    AgentChatResourceReferenceCodec.encodeJson(reference);
    final current = _readState();
    if (current.activeSessionId.isEmpty ||
        current.pendingResources.contains(reference)) {
      return;
    }
    final resources = [...current.pendingResources, reference];
    _writeState(current.copyWith(pendingResources: resources));
    await savePendingResources(current.activeSessionId, resources);
  }

  Future<void> removePendingResource(int index) async {
    final current = _readState();
    if (index < 0 || index >= current.pendingResources.length) return;
    final resources = [...current.pendingResources]..removeAt(index);
    final removedKey = AgentChatResourceReferenceCodec.encodeJson(
      current.pendingResources[index],
    );
    final unavailable = {...current.unavailableResourceKeys}
      ..remove(removedKey);
    _writeState(
      current.copyWith(
        pendingResources: resources,
        unavailableResourceKeys: unavailable,
      ),
    );
    await savePendingResources(current.activeSessionId, resources);
  }

  Future<void> clearPendingResources() async {
    final current = _readState();
    if (current.pendingResources.isEmpty) return;
    _writeState(
      current.copyWith(
        pendingResources: const [],
        unavailableResourceKeys: const {},
      ),
    );
    await savePendingResources(current.activeSessionId, const []);
  }

  void setComposerText(String value) {
    final current = _readState();
    if (value == current.composerText) return;
    _writeState(current.copyWith(composerText: value));
    final session = current.activeSessionId;
    if (session.isEmpty) return;
    _pendingComposerWrites[session] = value;
    _composerDraftSaveFuture ??= _saveComposerDraftLoop();
  }

  Future<void> _saveComposerDraftLoop() async {
    try {
      while (_pendingComposerWrites.isNotEmpty) {
        final MapEntry(key: session, value: text) =
            _pendingComposerWrites.entries.first;
        await _localStorage.setSetting(
          'agent_chat_composer_draft:$session',
          text,
        );
        if (_pendingComposerWrites[session] == text) {
          _pendingComposerWrites.remove(session);
        }
      }
    } finally {
      _composerDraftSaveFuture = null;
    }
  }

  Future<void> clearComposerText() async {
    setComposerText('');
    await _composerDraftSaveFuture;
  }

  Future<void> refreshPendingResourceAvailability({
    bool resolveExternal = false,
  }) async {
    final current = _readState();
    if (!_isMounted() || current.pendingResources.isEmpty) {
      if (_isMounted() && current.unavailableResourceKeys.isNotEmpty) {
        _writeState(current.copyWith(unavailableResourceKeys: const {}));
      }
      return;
    }
    final unavailable = <String>{};
    for (final reference in current.pendingResources) {
      var exists = true;
      try {
        final resolver = _createResourceResolver();
        exists = resolveExternal
            ? await resolver.exists(reference)
            : await resolver.existsWithoutExternalResolution(reference);
      } catch (error, stackTrace) {
        exists = false;
        AppLogger.e(
          'Failed to resolve an Agent resource reference',
          error,
          stackTrace,
          'AgentResource',
        );
      }
      if (!exists) {
        unavailable.add(AgentChatResourceReferenceCodec.encodeJson(reference));
      }
    }
    if (_isMounted()) {
      final latest = _readState();
      if (latest.activeSessionId == current.activeSessionId &&
          identical(latest.pendingResources, current.pendingResources)) {
        _writeState(latest.copyWith(unavailableResourceKeys: unavailable));
      }
    }
  }

  Future<bool> validatePendingResourcesForSend() async {
    final started = _readState();
    await refreshPendingResourceAvailability(resolveExternal: true);
    if (!_isMounted()) return false;
    final current = _readState();
    if (current.activeSessionId != started.activeSessionId ||
        !identical(current.pendingResources, started.pendingResources)) {
      return false;
    }
    if (current.unavailableResourceKeys.isEmpty) return true;
    _writeState(
      current.copyWith(
        error: 'Remove unavailable resource references before sending.',
      ),
    );
    return false;
  }

  Future<ResolvedAgentResource?> resolveResourcePreview(
    AgentChatResourceReference reference,
  ) => _createResourceResolver().resolve(reference);

  /// 把只给模型看的前缀块包在用户消息前面：技能指令在前，资源清单在后。
  HarnessCustomMessage promptEnvelope(
    UserMessage userMessage, {
    List<AgentChatResourceReference> references = const [],
    HarnessSkill? skill,
    String? creationContext,
  }) {
    final prefix = <UserContent>[
      if (creationContext != null) UserTextContent(creationContext),
    ];
    if (skill != null) {
      prefix.add(
        UserTextContent(formatSkillInvocation(_redacted(skill), null)),
      );
    }
    if (references.isNotEmpty) {
      prefix.add(UserTextContent(_resourceReferenceBlock(references)));
    }
    return HarnessCustomMessage(
      customType: agentPromptEnvelopeType,
      display: true,
      blockContent: [...prefix, ...userMessage.content],
      details: {
        'visibleContentOffset': prefix.length,
        if (references.isNotEmpty)
          'references': [
            for (final reference in references)
              AgentChatResourceReferenceCodec.encodeJsonMap(reference),
          ],
        if (skill != null) 'skill': {'name': skill.name},
      },
      timestamp: userMessage.timestamp,
    );
  }

  String _resourceReferenceBlock(List<AgentChatResourceReference> references) {
    final unavailable = _readState().unavailableResourceKeys;
    final payload = {
      'schemaVersion': 1,
      'references': [
        for (final reference in references)
          {
            'resource_ref': AgentChatResourceReferenceCodec.encodeJsonMap(
              reference,
            ),
            'available': !unavailable.contains(
              AgentChatResourceReferenceCodec.encodeJson(reference),
            ),
          },
      ],
    };
    return '<agent-resource-references>\n${jsonEncode(payload)}\n'
        '</agent-resource-references>\n'
        'Resolve available references through their owning application '
        'tools. Pass only the selected entry\'s resource_ref object to a '
        'resource_ref argument (or those objects in resource_refs). Never '
        'pass this envelope, the references list, or the available flag. '
        'Do not use references marked unavailable.';
  }

  /// 与 read_skill 一致地抹掉正文里的绝对路径；location 保持原样，模型要靠它
  /// 解析技能目录下的相对引用。
  HarnessSkill _redacted(HarnessSkill skill) => HarnessSkill(
    name: skill.name,
    description: skill.description,
    content: PrivateDataGuard.redactAbsolutePaths(skill.content),
    filePath: skill.filePath,
    disableModelInvocation: skill.disableModelInvocation,
  );

  Future<void> consumePendingResources(
    List<AgentChatResourceReference> consumed,
  ) async {
    if (consumed.isEmpty) return;
    final current = _readState();
    final remaining = [
      for (final reference in current.pendingResources)
        if (!consumed.contains(reference)) reference,
    ];
    _writeState(
      current.copyWith(
        pendingResources: remaining,
        unavailableResourceKeys: {
          for (final reference in remaining)
            AgentChatResourceReferenceCodec.encodeJson(reference),
        }.intersection(current.unavailableResourceKeys),
      ),
    );
    await savePendingResources(current.activeSessionId, remaining);
  }
}
