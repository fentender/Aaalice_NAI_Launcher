import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../agent/agent.dart';
import '../../agent/context_usage.dart';
import '../../agent/harness/harness_messages.dart';
import '../../agent/harness/session/session.dart';
import '../../agent/harness/session/session_context.dart';
import '../../agent/harness/session/session_jsonl.dart';
import '../../agent/harness/session/session_types.dart' as session_types;
import '../../agent/resources/agent_chat_resource_reference.dart';
import '../../agent/resources/agent_chat_resource_reference_codec.dart';
import '../../memory/agent_memory_toolbox.dart';
import '../../../../core/constants/storage_keys.dart';
import '../../../../infrastructure/storage/local_storage_service.dart';
import '../../../../core/utils/app_logger.dart';
import '../../../generation/data/models/inpaint/inpaint_draft.dart';
import '../models/agent_chat_prompt_envelope.dart';
import '../providers/agent_chat_session_view.dart';
import '../providers/agent_chat_state.dart';
import '../models/agent_chat_turn_timeline.dart';
import 'agent_chat_draft_controller.dart';
import 'agent_chat_session_naming.dart';
import 'agent_chat_session_recovery.dart';
import 'agent_chat_session_summary_cache.dart';
import 'agent_chat_thinking_selections.dart';

class AgentChatRewindCheckpoint {
  const AgentChatRewindCheckpoint({
    required this.sessionId,
    required this.originalLeafId,
    required this.message,
    required this.resources,
  });

  final String sessionId;
  final String? originalLeafId;
  final UserMessage message;
  final List<AgentChatResourceReference> resources;
}

class AgentChatSessionController {
  // The durable session and Agent context remain complete. The UI restores a
  // bounded window and prepends further pages on demand so a large JSONL does
  // not become one synchronous transcript projection/frame.
  static const recentHistoryEntryLimit = 48;
  static const historyPageEntryLimit = 48;
  static const historyRecordLimit = 800;
  AgentChatSessionController({
    required JsonlSessionRepo repository,
    required LocalStorageService localStorage,
    required AgentChatDraftController draftController,
    required String workspaceDir,
    required Future<Agent> Function() buildAgent,
    required Future<String> Function() buildSystemPrompt,
    required AgentChatState Function() readState,
    required void Function(AgentChatState state) writeState,
    required bool Function() isMounted,
    this.reasoningFormatIdFor,
  }) : _repository = repository,
       _summaryCache = AgentChatSessionSummaryCache(repository: repository),
       _localStorage = localStorage,
       _draftController = draftController,
       _workspaceDir = workspaceDir,
       _buildAgent = buildAgent,
       _buildSystemPrompt = buildSystemPrompt,
       _readState = readState,
       _writeState = writeState,
       _isMounted = isMounted;

  final JsonlSessionRepo _repository;
  final AgentChatSessionSummaryCache _summaryCache;
  final LocalStorageService _localStorage;
  final AgentChatDraftController _draftController;
  final String _workspaceDir;
  final Future<Agent> Function() _buildAgent;
  final Future<String> Function() _buildSystemPrompt;
  final AgentChatState Function() _readState;
  final void Function(AgentChatState) _writeState;
  final bool Function() _isMounted;
  final String? Function(Model)? reasoningFormatIdFor;

  Agent? agent;
  Session? session;
  Map<(String, String), ChatThinkingSelection> _thinkingSelections = {};
  Usage totalUsage = const Usage();
  final List<session_types.MessageEntry> _visibleEntries = [];
  final List<session_types.LaneRecord> _visibleRecords = [];
  String? _activeTurnId;
  String? _activeAssistantEntryId;
  session_types.OperationStartedRecord? _openOperation;
  AgentMessage? _pendingRunPrompt;
  final Set<String> _finishedTurnIds = {};
  final Set<String> _finishingTurnIds = {};
  final Set<String> _endingTurnIds = {};
  final Map<Message, String> _pendingAcceptedMessageEntryIds = Map.identity();
  final Map<String, String> _pendingToolResultEntryIds = {};
  Future<void> _operationMutation = Future.value();

  String? get activeTurnId => _activeTurnId;
  session_types.MessageEntry? get lastVisibleUserEntry => _visibleEntries
      .reversed
      .where((entry) => isVisualUserMessage(entry.message))
      .firstOrNull;

  bool get hasSuspendedRun =>
      _activeTurnId == null &&
      _openOperation?.intent.kind == session_types.RunIntentKind.run;

  bool get hasSuspendedCanvasRun =>
      hasSuspendedRun &&
      _openOperation!.intent.originalPrompt.any(_isCanvasRequest);

  Future<void> restoreLastSession() async {
    final sessions = await _repository.list();
    if (sessions.isEmpty) {
      await _createAndActivateSession();
      return;
    }
    final savedId = _localStorage.getSetting<String>(
      StorageKeys.agentChatActiveSession,
    );
    final selected = sessions.where((item) => item.id == savedId).firstOrNull;
    await _activateSession(await _repository.open(selected ?? sessions.first));
  }

  Future<List<AgentChatSessionSummary>> listSessions() async {
    try {
      return await _summaryCache.list();
    } catch (error) {
      AppLogger.w('list sessions failed: $error', 'AgentChat');
      return const [];
    }
  }

  /// 手动整理期间可能切换会话。非活动会话需要重新打开，避免向旧分支
  /// 写入，或重新创建已删除的文件。切回原会话后以新实例为准。
  Future<Session?> compactionDestination(Session source) async {
    if (identical(source, session)) return source;
    final metadata = await source.getMetadata();
    if (!_isMounted() || _readState().activeSessionId == metadata.id) {
      return null;
    }
    final reopened = await _repository.open(metadata);
    if (!_isMounted() || _readState().activeSessionId == metadata.id) {
      return null;
    }
    return reopened;
  }

  Future<void> activateSession(String sessionId) async {
    final metadata = (await _repository.list())
        .where((item) => item.id == sessionId)
        .firstOrNull;
    if (metadata == null) {
      throw session_types.SessionError(
        session_types.SessionErrorCode.notFound,
        'Session not found: $sessionId',
      );
    }
    await _activateSession(await _repository.open(metadata));
  }

  Future<void> _activateSession(Session nextSession) async {
    await agent?.waitForIdle();
    final sessionId = (await nextSession.getMetadata()).id;
    final suspendedOperations = await nextSession.findOpenOperations(
      'main',
      limit: 2,
    );
    if (suspendedOperations.length > 1) {
      throw session_types.SessionError(
        session_types.SessionErrorCode.storage,
        'Lane main has at least two open operations',
      );
    }
    final nextAgent = await _buildAgent();
    final entries = await nextSession.findEntriesOnBranch(
      const session_types.EntryQuery(
        order: session_types.EntryOrder.oldestFirst,
      ),
    );
    final context = buildSessionContext(entries);
    final restoredMessages = _restoreLegacyReadImageDetails(context.messages);
    final usage = calculateAgentChatSessionUsage(entries);
    final latestRequestUsage = restoredMessages.reversed
        .whereType<AssistantMessage>()
        .map((message) => message.usage)
        .whereType<Usage>()
        .firstOrNull;
    final contextUsage = resolveAgentContextUsage(
      restoredMessages,
      contextWindow: _readState().contextUsage.contextWindow,
    );
    nextAgent.state.messages = projectRequestUsage(restoredMessages);
    final selections = restoreChatThinkingSelections(
      entries,
      nextAgent.state.model,
    );
    final model = nextAgent.state.model;
    nextAgent.setSystemPrompt(await _buildSystemPrompt());

    final recentEntries = (await nextSession.findEntriesOnBranch(
      const session_types.EntryQuery(
        type: 'message',
        order: session_types.EntryOrder.newestFirst,
        limit: recentHistoryEntryLimit,
      ),
    )).whereType<session_types.MessageEntry>().toList().reversed.toList();
    final recentRecords = await nextSession.findRecords(
      const session_types.RecordQuery(
        lane: 'main',
        order: session_types.EntryOrder.newestFirst,
        limit: historyRecordLimit,
      ),
    );
    _visibleEntries
      ..clear()
      ..addAll(recentEntries);
    _visibleRecords
      ..clear()
      ..addAll(recentRecords);
    _activeTurnId = null;
    _activeAssistantEntryId = null;
    _openOperation = suspendedOperations.firstOrNull;
    _pendingRunPrompt = null;
    _finishedTurnIds
      ..clear()
      ..addAll(
        recentRecords.whereType<session_types.OperationFinishedRecord>().map(
          (record) => record.runId,
        ),
      );
    _finishingTurnIds.clear();
    _endingTurnIds.clear();
    _pendingAcceptedMessageEntryIds.clear();
    _pendingToolResultEntryIds.clear();
    final timelinePage = _buildVisibleTimelinePage(
      hasEarlier: entries.length > recentEntries.length,
    );

    session = nextSession;
    agent = nextAgent;
    _thinkingSelections = selections;
    final selected = thinkingLevelFor(model);
    nextAgent.state.thinkingLevel = selected ?? ThinkingLevel.off;
    totalUsage = usage;

    await _localStorage.setSetting(
      StorageKeys.agentChatActiveSession,
      sessionId,
    );
    final draft = await _draftController.loadSession(sessionId);
    _writeState(
      _readState().copyWith(
        activeSessionId: sessionId,
        messages: timelinePage.messages,
        turns: timelinePage.turns,
        hasEarlierTurns: timelinePage.hasEarlier,
        historyCursor: timelinePage.earlierCursor,
        clearHistoryCursor: timelinePage.earlierCursor == null,
        clearPrependAnchorEntryId: true,
        activities: const [],
        clearStreamingMessage: true,
        error: '',
        queuedMessages: const [],
        workPhase: AgentChatWorkPhase.idle,
        sessions: await listSessions(),
        totalUsage: usage,
        lastRequestUsage: latestRequestUsage,
        clearLastRequestUsage: latestRequestUsage == null,
        contextUsage: contextUsage,
        thinkingLevel: selected,
        useModelDefault: selected == null,
        pendingResources: draft.resources,
        composerText: draft.composerText,
      ),
    );
    await _draftController.refreshPendingResourceAvailability();
  }

  ThinkingLevel? thinkingLevelFor(Model model) {
    final selection = _thinkingSelections[(model.provider, model.id)];
    if (selection == null) return null;
    return selection.formatId == reasoningFormatIdFor?.call(model)
        ? selection.level
        : null;
  }

  Future<void> recordThinkingLevel(
    Session currentSession,
    Model model,
    ChatThinkingSelection? selection,
  ) => _mutateOperation(() async {
    await appendChatThinkingSelection(currentSession, model, selection);
    if (identical(session, currentSession)) {
      final route = (model.provider, model.id);
      if (selection == null) {
        _thinkingSelections.remove(route);
      } else {
        _thinkingSelections[route] = selection;
      }
    }
  });

  AgentChatTimelinePage _buildVisibleTimelinePage({
    required bool hasEarlier,
    String? prependAnchorEntryId,
  }) => buildAgentChatTimelinePage(
    entries: List.unmodifiable(_visibleEntries),
    records: List.unmodifiable(_visibleRecords),
    hasEarlier: hasEarlier,
    prependAnchorEntryId: prependAnchorEntryId,
    activeTurnId: _activeTurnId,
  );

  void _publishVisibleTimeline({String? prependAnchorEntryId}) {
    final page = _buildVisibleTimelinePage(
      hasEarlier: _readState().hasEarlierTurns,
      prependAnchorEntryId: prependAnchorEntryId,
    );
    _writeState(
      _readState().copyWith(
        messages: page.messages,
        turns: page.turns,
        historyCursor: page.earlierCursor,
        clearHistoryCursor: page.earlierCursor == null,
        prependAnchorEntryId: prependAnchorEntryId,
        clearPrependAnchorEntryId: prependAnchorEntryId == null,
      ),
    );
  }

  /// Prepends one bounded branch page. The returned anchor is the entry that
  /// occupied the top of the previous window, allowing stable scroll restore.
  Future<void> loadEarlierHistory() async {
    final currentSession = session;
    final cursor = _readState().historyCursor;
    if (currentSession == null ||
        cursor == null ||
        _readState().historyLoading) {
      return;
    }
    _writeState(_readState().copyWith(historyLoading: true));
    final anchor = _visibleEntries.firstOrNull?.id;
    try {
      final older = (await currentSession.findEntriesOnBranch(
        session_types.EntryQuery(
          type: 'message',
          order: session_types.EntryOrder.newestFirst,
          limit: historyPageEntryLimit,
          cursor: session_types.EntryCursor(afterSeq: cursor.beforeSeq),
        ),
      )).whereType<session_types.MessageEntry>().toList().reversed.toList();
      final oldestSeq = older.firstOrNull?.seq;
      final records = oldestSeq == null
          ? const <session_types.LaneRecord>[]
          : await currentSession.findRecords(
              session_types.RecordQuery(
                lane: 'main',
                order: session_types.EntryOrder.newestFirst,
                limit: historyRecordLimit,
                cursor: session_types.EntryCursor(afterSeq: cursor.beforeSeq),
              ),
            );
      final existingIds = _visibleEntries.map((entry) => entry.id).toSet();
      _visibleEntries.insertAll(
        0,
        older.where((entry) => !existingIds.contains(entry.id)),
      );
      final recordIds = _visibleRecords.map((record) => record.id).toSet();
      _visibleRecords.addAll(
        records.where((record) => !recordIds.contains(record.id)),
      );
      final hasEarlier = older.length == historyPageEntryLimit;
      final page = _buildVisibleTimelinePage(
        hasEarlier: hasEarlier,
        prependAnchorEntryId: anchor,
      );
      _writeState(
        _readState().copyWith(
          messages: page.messages,
          turns: page.turns,
          hasEarlierTurns: hasEarlier,
          historyCursor: page.earlierCursor,
          clearHistoryCursor: page.earlierCursor == null,
          prependAnchorEntryId: anchor,
        ),
      );
    } finally {
      if (_isMounted()) {
        _writeState(_readState().copyWith(historyLoading: false));
      }
    }
  }

  void prepareRunPrompt(AgentMessage prompt) {
    final openOperation = _openOperation;
    if (openOperation != null) {
      throw session_types.SessionError(
        session_types.SessionErrorCode.storage,
        'Cannot start a chat run while ${openOperation.intent.kind.name} '
        'operation ${openOperation.id} is suspended',
      );
    }
    _pendingRunPrompt = prompt;
  }

  Future<AgentChatSuspendedRecovery> restoreSuspendedRun() async {
    final currentSession = session;
    final operation = _openOperation;
    if (currentSession == null ||
        operation == null ||
        operation.intent.kind != session_types.RunIntentKind.run) {
      return const AgentChatSuspendedRecovery();
    }
    final recovery = await AgentChatSessionRecovery.restore(
      session: currentSession,
      operation: operation,
    );
    for (final entry in recovery.transcriptEntries) {
      _pendingAcceptedMessageEntryIds.remove(entry.message);
      _visibleEntries.add(entry);
    }
    for (final queued in [
      ...recovery.steeringMessages,
      ...recovery.followUpMessages,
    ]) {
      _pendingAcceptedMessageEntryIds[queued.message] = queued.entryId;
    }
    if (recovery.transcriptEntries.isNotEmpty) {
      _publishVisibleTimeline();
    }
    return recovery;
  }

  Future<void> acceptQueuedPrompt(
    AgentMessage prompt,
    session_types.QueueKind queue, {
    required void Function() enqueue,
  }) => _mutateOperation(() async {
    final currentSession = session;
    final operation = _openOperation;
    if (currentSession == null ||
        operation == null ||
        operation.intent.kind != session_types.RunIntentKind.run) {
      throw StateError('No open chat run can accept queued input');
    }
    if (_endingTurnIds.contains(operation.id)) {
      throw StateError('The chat run is already ending');
    }
    final record = await AgentChatSessionRecovery.acceptPrompt(
      session: currentSession,
      operation: operation,
      prompt: prompt,
      queue: queue,
    );
    _visibleRecords.add(record);
    if (_endingTurnIds.contains(operation.id)) {
      final cancellation = await currentSession.appendRecord(
        session_types.QueueCancelledRecord(
          id: currentSession.idGenerator(),
          lane: 'main',
          entryId: record.target.id,
          runId: operation.id,
        ),
      );
      _visibleRecords.add(cancellation);
      _publishVisibleTimeline();
      throw StateError('The chat run ended before queued input was accepted');
    }
    _pendingAcceptedMessageEntryIds[prompt] = record.target.id;
    enqueue();
    _publishVisibleTimeline();
  });

  Future<void> cancelQueuedPrompt(AgentMessage prompt) =>
      _mutateOperation(() async {
        final currentSession = session;
        final operation = _openOperation;
        final entryId = _pendingAcceptedMessageEntryIds[prompt];
        if (currentSession == null || operation == null || entryId == null) {
          return;
        }
        final record = await currentSession.appendRecord(
          session_types.QueueCancelledRecord(
            id: currentSession.idGenerator(),
            lane: 'main',
            entryId: entryId,
            runId: operation.id,
          ),
        );
        _pendingAcceptedMessageEntryIds.remove(prompt);
        _visibleRecords.add(record);
        _publishVisibleTimeline();
      });

  Future<String?> startTurn() => _mutateOperation(_startTurn);

  Future<String?> _startTurn() async {
    final currentSession = session;
    if (currentSession == null) return null;
    final activeTurnId = _activeTurnId;
    if (activeTurnId != null) return activeTurnId;

    // Pi restore semantics treat one unfinished operation as suspended, and
    // resume continues that operation instead of accepting a second start.
    final openOperation = _openOperation;
    if (openOperation != null) {
      if (openOperation.intent.kind != session_types.RunIntentKind.run) {
        throw session_types.SessionError(
          session_types.SessionErrorCode.storage,
          'Cannot resume ${openOperation.intent.kind.name} as a chat run',
        );
      }
      _activeTurnId = openOperation.id;
      _activeAssistantEntryId = null;
      _publishVisibleTimeline();
      return openOperation.id;
    }

    final id = currentSession.idGenerator();
    final sourceLeafId = await currentSession.getLeafId();
    final prompt = _pendingRunPrompt;
    _pendingRunPrompt = null;
    final initialMessages = prompt == null
        ? const <session_types.MessageEntry>[]
        : <session_types.MessageEntry>[
            session_types.MessageEntry(
              id: currentSession.idGenerator(),
              message: prompt,
            ),
          ];
    final record =
        await currentSession.appendRecord(
              session_types.OperationStartedRecord(
                id: id,
                lane: 'main',
                sourceLeafId: sourceLeafId,
                intent: session_types.RunIntent(
                  kind: session_types.RunIntentKind.run,
                  originalPrompt: prompt == null ? const [] : [prompt],
                  initialMessages: initialMessages,
                ),
              ),
            )
            as session_types.OperationStartedRecord;
    for (final entry in initialMessages) {
      _pendingAcceptedMessageEntryIds[entry.message] = entry.id;
    }
    _openOperation = record;
    _activeTurnId = id;
    _activeAssistantEntryId = null;
    _visibleRecords.add(record);
    _publishVisibleTimeline();
    return id;
  }

  Future<void> finishTurn({
    required String turnId,
    required session_types.OperationOutcomeKind outcome,
    String? error,
  }) {
    _endingTurnIds.add(turnId);
    return _mutateOperation(
      () => _finishTurn(turnId: turnId, outcome: outcome, error: error),
    ).whenComplete(() => _endingTurnIds.remove(turnId));
  }

  Future<void> _finishTurn({
    required String turnId,
    required session_types.OperationOutcomeKind outcome,
    String? error,
  }) async {
    final currentSession = session;
    if (currentSession == null ||
        _finishedTurnIds.contains(turnId) ||
        !_finishingTurnIds.add(turnId)) {
      return;
    }
    try {
      final durableFinish = await currentSession.findRecords(
        session_types.RecordQuery(
          lane: 'main',
          type: 'operation_finished',
          runId: turnId,
          limit: 1,
        ),
      );
      if (durableFinish.isNotEmpty) {
        _finishedTurnIds.add(turnId);
        final record = durableFinish.single;
        if (_visibleRecords.every((candidate) => candidate.id != record.id)) {
          _visibleRecords.add(record);
        }
        if (_activeTurnId == turnId) {
          _activeTurnId = null;
          _activeAssistantEntryId = null;
        }
        if (_openOperation?.id == turnId) {
          _openOperation = null;
          _pendingAcceptedMessageEntryIds.clear();
        }
        _publishVisibleTimeline();
        return;
      }
      final record = await currentSession.appendRecord(
        session_types.OperationFinishedRecord(
          id: currentSession.idGenerator(),
          lane: 'main',
          runId: turnId,
          outcome: outcome,
          error: error == null ? null : (code: 'agent_error', message: error),
        ),
      );
      _finishedTurnIds.add(turnId);
      _visibleRecords.add(record);
      if (_activeTurnId == turnId) {
        _activeTurnId = null;
        _activeAssistantEntryId = null;
      }
      if (_openOperation?.id == turnId) {
        _openOperation = null;
        _pendingAcceptedMessageEntryIds.clear();
      }
      _publishVisibleTimeline();
    } finally {
      _finishingTurnIds.remove(turnId);
    }
  }

  Future<void> recordToolStarted({
    required String toolCallId,
    required String toolName,
    required Map<String, dynamic> args,
  }) async {
    final currentSession = session;
    final turnId = _activeTurnId;
    final assistantEntryId = _activeAssistantEntryId;
    if (currentSession == null || turnId == null || assistantEntryId == null) {
      return;
    }
    final assistant = await currentSession.getEntry(assistantEntryId);
    final toolIndex =
        assistant is session_types.MessageEntry &&
            assistant.message is AssistantMessage
        ? (assistant.message as AssistantMessage).toolCalls.indexWhere(
            (call) => call.id == toolCallId,
          )
        : -1;
    final resultEntryId = currentSession.idGenerator();
    _pendingToolResultEntryIds[toolCallId] = resultEntryId;
    final record = await currentSession.appendRecord(
      session_types.ToolStartedRecord(
        id: currentSession.idGenerator(),
        lane: 'main',
        runId: turnId,
        assistantEntryId: assistantEntryId,
        toolIndex: toolIndex < 0 ? 0 : toolIndex,
        toolCallId: toolCallId,
        toolName: toolName,
        effectiveArgs: args,
        resultEntryId: resultEntryId,
        replay: session_types.ReplayMode.never,
      ),
    );
    _visibleRecords.add(record);
    _publishVisibleTimeline();
  }

  List<AgentMessage> _restoreLegacyReadImageDetails(
    List<AgentMessage> messages,
  ) {
    final readPaths = <String, String>{};
    for (final message in messages) {
      if (message is AssistantMessage) {
        for (final call in message.toolCalls) {
          final path = call.arguments['path'];
          if (call.name == 'read' && path is String && path.isNotEmpty) {
            readPaths[call.id] = path;
          }
        }
        continue;
      }
      if (message is! ToolResultMessage ||
          message.toolName != 'read' ||
          message.isError ||
          !message.text.startsWith('Read image file [') ||
          _hasPersistedImageFiles(message.details)) {
        continue;
      }
      final path = readPaths[message.toolCallId];
      if (path == null) continue;
      final absolutePath = p.normalize(
        p.isAbsolute(path) ? path : p.join(_workspaceDir, path),
      );
      if (File(absolutePath).existsSync()) {
        message.details = <String, dynamic>{
          'files': [absolutePath],
        };
      }
    }
    return messages;
  }

  bool _hasPersistedImageFiles(dynamic details) {
    if (details is! Map || details['files'] is! List) return false;
    return (details['files'] as List).any(
      (file) => file is String && file.isNotEmpty,
    );
  }

  Future<void> _createAndActivateSession() async {
    await _activateSession(await _repository.create());
  }

  Future<T> _mutateOperation<T>(Future<T> Function() action) async {
    final previous = _operationMutation;
    final released = Completer<void>();
    _operationMutation = released.future;
    await previous;
    try {
      return await action();
    } finally {
      released.complete();
    }
  }

  Future<void> _runTransition(
    Future<void> Function() action, {
    required bool loadsContent,
  }) async {
    final current = _readState();
    if (!canManageAgentChatSessions(current)) return;
    _writeState(
      current.copyWith(
        sessionTransitioning: true,
        sessionContentLoading: loadsContent,
      ),
    );
    try {
      await action();
    } finally {
      if (_isMounted()) {
        _writeState(
          _readState().copyWith(
            sessionTransitioning: false,
            sessionContentLoading: false,
          ),
        );
      }
    }
  }

  Future<void> newSession() =>
      _runTransition(_createAndActivateSession, loadsContent: true);

  Future<void> switchSession(String sessionId) {
    final current = _readState();
    if (sessionId.isEmpty || sessionId == current.activeSessionId) {
      return Future.value();
    }
    return _runTransition(() => activateSession(sessionId), loadsContent: true);
  }

  Future<AgentChatRewindCheckpoint?> beginRewindLastUserMessage({
    String? expectedEntryId,
    (Model, ChatThinkingSelection?)? keepThinkingSelection,
    bool protectCanvasSubmission = false,
  }) async {
    AgentChatRewindCheckpoint? pendingCheckpoint;
    AgentChatRewindCheckpoint? completedCheckpoint;
    try {
      await _runTransition(() async {
        final currentSession = session;
        final sessionId = _readState().activeSessionId;
        if (currentSession == null || sessionId.isEmpty) return;
        final entries = await currentSession.findEntriesOnBranch(
          const session_types.EntryQuery(
            order: session_types.EntryOrder.oldestFirst,
          ),
        );
        final originalLeafId = (await currentSession.getLanes())
            .where((lane) => lane.lane == 'main')
            .firstOrNull
            ?.leafId;
        session_types.MessageEntry? target;
        for (final entry in entries.reversed) {
          if (entry is session_types.MessageEntry &&
              isVisualUserMessage(entry.message)) {
            target = entry;
            break;
          }
        }
        if (target == null) return;
        if (expectedEntryId != null && target.id != expectedEntryId) return;
        if ((protectCanvasSubmission || _isCanvasRequest(target.message)) &&
            (hasSuspendedRun ||
                await _canvasSubmissionMayHaveRun(
                  currentSession,
                  entries,
                  target,
                ))) {
          _writeState(
            _readState().copyWith(error: '已保留原请求和工具回执。请先核对生成队列，再决定是否另发一批。'),
          );
          return;
        }
        final restoredResources = <AgentChatResourceReference>[];
        final targetMessage = target.message;
        // target selected by isVisualUserMessage, so this always resolves.
        final rewoundMessage = visibleUserMessage(targetMessage)!;
        if (targetMessage is HarnessCustomMessage) {
          final details = targetMessage.details;
          if (details is Map && details['references'] is List) {
            for (final value in details['references'] as List) {
              if (value is Map) {
                restoredResources.add(
                  AgentChatResourceReferenceCodec.decodeJsonMap(
                    Map<String, dynamic>.from(value),
                  ),
                );
              }
            }
          }
        }
        if (protectCanvasSubmission && expectedEntryId != null) {
          restoredResources
            ..clear()
            ..addAll(_readState().pendingResources);
        }
        pendingCheckpoint = AgentChatRewindCheckpoint(
          sessionId: sessionId,
          originalLeafId: originalLeafId,
          message: rewoundMessage,
          resources: restoredResources,
        );
        await currentSession.moveLane('main', target.parentId);
        await activateSession(sessionId);
        if (keepThinkingSelection case (
          final model,
          final selection,
        ) when thinkingLevelFor(model) != selection?.level) {
          await recordThinkingLevel(session!, model, selection);
        }
        await _restorePendingResources(sessionId, restoredResources);
        completedCheckpoint = pendingCheckpoint;
      }, loadsContent: true);
    } catch (error) {
      final rollbackCheckpoint = pendingCheckpoint;
      if (rollbackCheckpoint != null) {
        try {
          await restoreRewindCheckpoint(rollbackCheckpoint);
        } catch (rollbackError) {
          AppLogger.w(
            'rewind rollback failed after $error: $rollbackError',
            'AgentChat',
          );
        }
      }
      AppLogger.w('rewind last user message failed: $error', 'AgentChat');
    }
    return completedCheckpoint;
  }

  Future<UserMessage?> rewindLastUserMessage() async =>
      (await beginRewindLastUserMessage())?.message;

  // 仅识别应用写入、不可编辑的目标前缀，用于收紧恢复和回退权限。
  bool _isCanvasRequest(AgentMessage message) {
    final envelope = asAgentPromptEnvelope(message);
    if (envelope == null || agentPromptEnvelopeVisibleOffset(envelope) == 0) {
      return false;
    }
    final prefix = envelope.content.first;
    if (prefix is! UserTextContent) return false;
    const label = 'Target data: ';
    final line = prefix.text.split('\n').first;
    if (!line.startsWith(label)) return false;
    try {
      return switch (jsonDecode(line.substring(label.length))) {
        {'target': 'canvas'} => true,
        _ => false,
      };
    } on FormatException {
      return false;
    }
  }

  Future<bool> _canvasSubmissionMayHaveRun(
    Session current,
    List<session_types.SessionEntry> entries,
    session_types.MessageEntry target,
  ) async {
    const submissions = {
      'submit_generation_target',
      'enqueue_current_canvas',
      'run_local_generation',
      'upscale_image',
      'start_generation_queue',
      'resume_generation_queue',
      'retry_failed_generation_queue_task',
      'retry_all_failed_generation_queue_tasks',
    };
    bool definitelyNotSubmitted(ToolResultMessage? result, String name) {
      if (result == null || !result.isError || result.toolName != name) {
        return false;
      }
      // 旧会话中的固定回执来自工具查找；调用未进入准备或执行。
      if (result.text == 'Tool $name not found') return true;
      if (result.details case {'accepted': false, 'code': final String code}) {
        return code != 'generation_cancelled';
      }
      return switch (result.details) {
        {'code': 'canvas_submission_blocked'} => true,
        _ => false,
      };
    }

    final records = await current.findRecords(
      const session_types.RecordQuery(
        lane: 'main',
        order: session_types.EntryOrder.newestFirst,
      ),
    );
    String? runId;
    for (final record in records) {
      if (record is session_types.OperationStartedRecord &&
          record.intent.initialMessages.any((entry) => entry.id == target.id)) {
        runId = record.id;
        break;
      }
      if (record is session_types.QueueEnqueuedRecord &&
          record.target.id == target.id) {
        runId = record.runId;
        break;
      }
    }
    if (runId != null) {
      final cancelled = records
          .whereType<session_types.AbortRequestedRecord>()
          .any((record) => record.runId == runId);
      for (final record
          in records.whereType<session_types.ToolStartedRecord>()) {
        if (record.runId != runId || !submissions.contains(record.toolName)) {
          continue;
        }
        if (cancelled) return true;
        final entry = await current.getEntry(record.resultEntryId);
        final result = entry is session_types.MessageEntry
            ? entry.message
            : null;
        if (result is! ToolResultMessage ||
            result.toolCallId != record.toolCallId ||
            !definitelyNotSubmitted(result, record.toolName)) {
          return true;
        }
      }
      return false;
    }
    final tail = entries
        .skipWhile((entry) => entry.id != target.id)
        .skip(1)
        .whereType<session_types.MessageEntry>()
        .map((entry) => entry.message)
        .toList();
    for (final message in tail.whereType<AssistantMessage>()) {
      for (final call in message.toolCalls.where(
        (call) => submissions.contains(call.name),
      )) {
        final result = tail
            .whereType<ToolResultMessage>()
            .where((result) => result.toolCallId == call.id)
            .firstOrNull;
        if (!definitelyNotSubmitted(result, call.name)) return true;
      }
    }
    return false;
  }

  Future<void> restoreRewindCheckpoint(
    AgentChatRewindCheckpoint checkpoint,
  ) async {
    await _runTransition(() async {
      final currentSession = session;
      if (currentSession == null ||
          _readState().activeSessionId != checkpoint.sessionId) {
        return;
      }
      await currentSession.moveLane('main', checkpoint.originalLeafId);
      await activateSession(checkpoint.sessionId);
      await _restorePendingResources(
        checkpoint.sessionId,
        checkpoint.resources,
      );
    }, loadsContent: true);
  }

  Future<void> _restorePendingResources(
    String sessionId,
    List<AgentChatResourceReference> resources,
  ) async {
    _writeState(_readState().copyWith(pendingResources: resources));
    await _draftController.savePendingResources(sessionId, resources);
    await _draftController.refreshPendingResourceAvailability();
  }

  Future<bool> deleteSession(String sessionId) async {
    if (sessionId.isEmpty) return false;
    final deletesActive = sessionId == _readState().activeSessionId;
    var deleted = false;
    await _runTransition(() async {
      final sessions = await _repository.list();
      final target = sessions.where((item) => item.id == sessionId).firstOrNull;
      if (target == null) return;
      await _repository.delete(target);
      await _draftController.deleteSession(sessionId);
      if (!deletesActive) {
        _writeState(_readState().copyWith(sessions: await listSessions()));
      } else {
        await restoreLastSession();
      }
      deleted = true;
    }, loadsContent: deletesActive);
    return deleted;
  }

  Future<void> renameSession(String sessionId, String name) {
    final trimmed = name.trim();
    if (sessionId.isEmpty || trimmed.isEmpty) return Future.value();
    return _runTransition(() async {
      try {
        final metadata = (await _repository.list()).firstWhere(
          (item) => item.id == sessionId,
        );
        final target = await _repository.open(metadata);
        await target.setName(trimmed);
        _writeState(_readState().copyWith(sessions: await listSessions()));
      } catch (error) {
        AppLogger.w('rename session failed: $error', 'AgentChat');
      }
    }, loadsContent: false);
  }

  Future<void> recordManualInpaintDraftUpdate(
    String ownerSessionId,
    InpaintDraft draft,
  ) async {
    final activeSessionId = _readState().activeSessionId;
    final targetSessionId = ownerSessionId.isEmpty
        ? activeSessionId
        : ownerSessionId;
    final message = HarnessCustomMessage(
      customType: 'manualInpaintDraftStatus',
      display: false,
      textContent:
          '[Manual inpaint draft update]\n'
          'Draft ID: ${draft.id}\n'
          'Status: ${draft.status.name}\n'
          'Use get_manual_inpaint_draft to inspect the persisted draft.',
      details: {
        'draftId': draft.id,
        'status': draft.status.name,
        'estimatedAnlas': draft.estimatedAnlas,
      },
      timestamp: DateTime.now().millisecondsSinceEpoch,
    );
    if (targetSessionId == activeSessionId) {
      final currentAgent = agent;
      if (currentAgent == null) return;
      currentAgent.state.messages = [...currentAgent.state.messages, message];
      _writeState(
        _readState().copyWith(messages: [..._readState().messages, message]),
      );
      await persistMessage(message);
      return;
    }
    try {
      final metadata = (await _repository.list()).firstWhere(
        (item) => item.id == targetSessionId,
      );
      final target = await _repository.open(metadata);
      await target.appendMessage(message);
      if (_isMounted()) {
        _writeState(_readState().copyWith(sessions: await listSessions()));
      }
    } on Object catch (error) {
      AppLogger.w(
        'Persist manual inpaint draft update failed: $error',
        'AgentChat',
      );
    }
  }

  Future<void> autoNameSession() async {
    final currentSession = session;
    if (currentSession == null) return;
    try {
      final existing = await currentSession.getName();
      if (existing != null && existing.trim().isNotEmpty) return;
      final name = await AgentChatSessionNaming.fromHistory(currentSession);
      if (name.isEmpty) return;
      await currentSession.setName(name);
      _writeState(_readState().copyWith(sessions: await listSessions()));
    } catch (error) {
      AppLogger.w('auto name session failed: $error', 'AgentChat');
    }
  }

  Future<session_types.MessageEntry?> persistMessage(Message message) async {
    final currentSession = session;
    if (currentSession == null) return null;
    if (message is AssistantMessage && !isReplayableAssistantMessage(message)) {
      return null;
    }
    try {
      final preferredId =
          _pendingAcceptedMessageEntryIds.remove(message) ??
          (message is ToolResultMessage
              ? _pendingToolResultEntryIds.remove(message.toolCallId)
              : null);
      final entry =
          await currentSession.appendEntry(
                session_types.MessageEntry(
                  id: preferredId ?? currentSession.idGenerator(),
                  message: AgentMemoryToolbox.omitMemoryArguments(message),
                ),
                'main',
              )
              as session_types.MessageEntry;
      _visibleEntries.add(entry);
      if (message is AssistantMessage) {
        _activeAssistantEntryId = entry.id;
      }
      _publishVisibleTimeline();
      return entry;
    } catch (error) {
      AppLogger.w('persist message failed: $error', 'AgentChat');
      return null;
    }
  }
}
