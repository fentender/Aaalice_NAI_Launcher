import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/agent_types.dart';
import '../../agent/resources/agent_chat_resource_reference_codec.dart';
import '../../agent/resources/agent_chat_resource_reference.dart';
import '../../../../infrastructure/platform/image_file_picker.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../core/utils/token_count_format.dart';
import '../../../prompt/data/models/prompt_assistant/prompt_assistant_models.dart';
import '../../../generation/utils/asset_protection_guard.dart';
import 'package:nai_launcher/shared/providers/layout_state_provider.dart';

import '../../agent_settings/providers/agent_settings_provider.dart';
import '../../agent_settings/widgets/agent_permission_mode_confirmation.dart';
import '../../../../shared/utils/clipboard_image.dart';
import '../../../../shared/utils/dropped_file_reader.dart';
import '../../../../design_system/feedback/app_toast.dart';
import '../../../../design_system/components/themed_confirm_dialog.dart';
import '../../../../design_system/components/themed_input_dialog.dart';
import '../models/agent_chat_compaction_outcome.dart';
import '../models/agent_chat_prompt_envelope.dart';
import '../models/agent_chat_slash_command.dart';
import '../providers/agent_chat_notifier.dart';
import '../services/agent_chat_inline_image_policy.dart';
import '../services/agent_chat_session_controller.dart';
import 'agent_chat_panel_controller.dart';
import 'agent_chat_panel_view_data.dart';
import 'agent_chat_resource_widgets.dart';
import 'creation_status.dart';
import 'workspace_assistant.dart';

/// Translates typed UI commands into notifier, session, model, permission and
/// attachment operations. Widgets never reach into Riverpod or panel State.
class AgentChatPanelCoordinator {
  AgentChatPanelCoordinator({
    required WidgetRef ref,
    required AgentChatPanelController controller,
    required bool Function() isMounted,
    this.prepareCanvas,
    bool restoreInputFocusAfterSending = true,
  }) : _ref = ref,
       _controller = controller,
       _isMounted = isMounted,
       _restoreInputFocusAfterSending = restoreInputFocusAfterSending;

  final WidgetRef _ref;
  final AgentChatPanelController _controller;
  final bool Function() _isMounted;
  final Future<bool> Function()? prepareCanvas;
  final bool _restoreInputFocusAfterSending;

  AgentChatResourceReference? _currentCanvasReference;
  bool _clipboardPasteInFlight = false;
  Object? _dispatchingDraft;

  set currentCanvasReference(AgentChatResourceReference? reference) =>
      _currentCanvasReference = reference;

  /// 回调在触发时才取会话状态与画布引用，命令集因此可以建一次复用。
  AgentChatPanelCommands commands(BuildContext context) {
    return AgentChatPanelCommands(
      collapse: () => _ref
          .read(layoutStateNotifierProvider.notifier)
          .setRightPanelExpanded(false),
      loadEarlierHistory: () =>
          _ref.read(agentChatNotifierProvider.notifier).loadEarlierHistory(),
      newSession: () => _newSession(context),
      selectSession: (sessionId) => _notifier.switchSession(sessionId),
      renameSession: (sessionId) => _renameSession(context, sessionId),
      deleteSession: (sessionId) => _deleteSession(context, sessionId),
      moreAction: (action) => _handleMoreAction(
        context,
        _ref.read(agentChatNotifierProvider),
        action,
      ),
      selectModel: (providerId, model) =>
          _notifier.selectChatModel(providerId, model),
      selectThinkingLevel: _notifier.setThinkingLevel,
      selectPermissionMode: (mode) => _selectPermissionMode(context, mode),
      setWebAccessEnabled: (enabled) => _ref
          .read(agentSettingsProvider.notifier)
          .setWebAccessEnabled(enabled),
      pickImages: () => _pickImages(context),
      pasteClipboardImage: () => _pasteClipboardImage(context),
      attachImageFiles: (files) => _attachImageFiles(context, files),
      attachCurrentCanvas: () =>
          _attachCurrentCanvas(context, _currentCanvasReference),
      openReferenceGallery: () => AgentChatResourcePicker.showReferenceGallery(
        context: context,
        ref: _ref,
        onSelected: _notifier.addPendingResource,
      ),
      openResourceLibrary: () => AgentChatResourcePicker.showResourceLibrary(
        context: context,
        ref: _ref,
        onSelected: _notifier.addPendingResource,
      ),
      resolveResourcePreview: _notifier.resolveResourcePreview,
      send: () => _send(context),
      sendFollowUp: () => _send(context, followUp: true),
      stop: _notifier.abort,
      dismissError: _notifier.dismissError,
      retryLastMessage: () => _retryLastMessage(context),
      resolveApproval: _notifier.resolveToolApproval,
      useSuggestion: _controller.setSuggestion,
      copyUserMessage: (message) => _copyUserMessage(context, message),
      editUserMessage: (message, messageIndex) => _editUserMessage(
        _ref.read(agentChatNotifierProvider),
        message,
        messageIndex,
      ),
      cancelUserMessageEdit: _cancelUserMessageEdit,
      copyAssistantMessage: (message) =>
          _copyAssistantMessage(context, message),
      editQueuedMessage: _editQueuedMessage,
      removeQueuedMessage: (message) async {
        await _notifier.removeQueuedMessage(message);
      },
      clearQueuedMessages: _notifier.clearQueuedMessages,
      addPendingResource: _notifier.addPendingResource,
      removePendingResource: _notifier.removePendingResource,
    );
  }

  AgentChatNotifier get _notifier =>
      _ref.read(agentChatNotifierProvider.notifier);

  Future<bool> _prepareTarget() async {
    final prepare = prepareCanvas;
    if (prepare == null) return true;
    final session = _ref.read(agentChatNotifierProvider).activeSessionId;
    if (!await prepare() || !_isMounted()) return false;
    return _ref.read(agentChatNotifierProvider).activeSessionId == session;
  }

  Future<void> _send(BuildContext context, {bool followUp = false}) async {
    if (_dispatchingDraft != null) return;
    final call = _dispatchingDraft = Object();
    void release() {
      if (identical(_dispatchingDraft, call)) _dispatchingDraft = null;
    }

    try {
      if (!await _prepareTarget() || !context.mounted) return;
      await _sendDraft(context, followUp: followUp, release: release);
    } finally {
      release();
    }
  }

  Future<void> _sendDraft(
    BuildContext context, {
    required bool followUp,
    required VoidCallback release,
  }) async {
    final chat = _notifier;
    final starting = _ref.read(agentChatNotifierProvider);
    final session = starting.activeSessionId;
    final target = chat.activeTarget;
    final draft = _controller.inputController.text;
    final images = _controller.pendingImages;
    bool sessionCurrent() =>
        _isMounted() &&
        context.mounted &&
        chat.activeTarget == target &&
        _ref.read(agentChatNotifierProvider).activeSessionId == session;
    bool current() =>
        sessionCurrent() &&
        _controller.inputController.text == draft &&
        listEquals(_controller.pendingImages, images);
    // 菜单被 Esc 关掉后直接回车的兜底：整条输入就是一个会话命令时执行它，
    // 而不是把 `/new` 当普通消息发出去。
    final sessionAction = _controller.pendingImages.isEmpty
        ? resolveSessionCommand(_controller.inputController.text.trim())
        : null;
    if (sessionAction != null) {
      await _notifier.clearComposerText();
      if (!_isMounted() || !context.mounted) return;
      await _handleMoreAction(
        context,
        _ref.read(agentChatNotifierProvider),
        sessionAction,
      );
      return;
    }
    final canSend = await chat.validatePendingResourcesForSend();
    if (!context.mounted || !current()) return;
    if (!canSend) {
      AppToast.error(context, context.l10n.agentChat_resourceUnavailable);
      return;
    }
    final text = draft.trim();
    final content = _controller.buildInlineUserContent(text, images);
    if (content.isEmpty && starting.pendingResources.isEmpty) {
      if (context.mounted) {
        AppToast.info(context, context.l10n.agentChat_sendEmptyHint);
      }
      return;
    }
    final entryId = _controller.editingUserMessageEntryId;
    final state = _ref.read(agentChatNotifierProvider);
    final imageCount = content.whereType<UserImageContent>().length;
    if ((prepareCanvas != null || chat.activeTarget == newImageTarget) &&
        imageCount != 0) {
      final routeCurrent = chat.captureComposerRoute();
      final approved = await AssetProtectionGuard.confirmExternalImageSend(
        context: context,
        ref: _ref,
        targetName: state.routeLabel.isEmpty
            ? context.l10n.settings_agent
            : state.routeLabel,
        imageCount: imageCount,
      );
      if (!context.mounted || !approved || !current() || !routeCurrent()) {
        return;
      }
    }
    var accepted = false;
    Future<void> accept() async {
      accepted = true;
      await chat.consumeComposerDraft(session, draft, images);
      release();
    }

    AgentChatRewindCheckpoint? checkpoint;
    if (target == newImageTarget &&
        entryId != null &&
        entryId != chat.lastVisibleUserEntry?.id) {
      return;
    }
    if (entryId != null && entryId == _notifier.lastVisibleUserEntry?.id) {
      if (await _notifier.prepareEditedSend() && _isMounted()) {
        if (!current()) return;
        checkpoint = await _notifier.beginEditedMessageRewind(entryId);
      }
      if (!_isMounted()) return;
      if (!sessionCurrent()) {
        if (checkpoint != null) {
          await _notifier.restoreEditedMessageRewind(checkpoint);
        }
        return;
      }
      if (checkpoint == null &&
          (target == newImageTarget ||
              entryId == _notifier.lastVisibleUserEntry?.id)) {
        return;
      }
    }
    if (checkpoint == null) _controller.finishEditingUserMessage();
    _controller.followLatest();
    final pending = _ref.read(agentChatNotifierProvider).pendingResources;
    final sent = await _sendContent(
      text,
      content,
      followUp: followUp,
      sessionCurrent: sessionCurrent,
      current: () =>
          sessionCurrent() &&
          (accepted ||
              current() &&
                  listEquals(
                    _ref.read(agentChatNotifierProvider).pendingResources,
                    pending,
                  )),
      onAccepted: accept,
    );
    if (!_isMounted()) return;
    if (!accepted && !sent && checkpoint != null) {
      await _notifier.restoreEditedMessageRewind(checkpoint);
      if (!_isMounted()) return;
      _controller.restoreDraft(text, images);
    } else if (accepted) {
      _controller.finishEditingUserMessage();
    }
    if (_restoreInputFocusAfterSending) _controller.inputFocus.requestFocus();
  }

  Future<bool> _sendContent(
    String text,
    List<UserContent> content, {
    bool followUp = false,
    required bool Function() sessionCurrent,
    required bool Function() current,
    required Future<void> Function() onAccepted,
  }) async {
    if (!current()) return false;
    final chat = _notifier;
    if (chat.activeTarget == newImageTarget && chat.canBindNewCanvasRequest) {
      final session = _ref.read(agentChatNotifierProvider).activeSessionId;
      final replies = _ref.read(canvasAssistantRepliesProvider.notifier);
      final sent = await sendCanvasInstruction(
        _ref,
        text,
        content,
        status: (reply) => replies.setReply(session, reply),
        scopeCurrent: sessionCurrent,
        stillCurrent: current,
        onAccepted: onAccepted,
      );
      if (sent != null || !current()) return sent ?? false;
    }
    return chat.sendContent(
      content,
      followUp: followUp,
      onAccepted: onAccepted,
    );
  }

  Future<void> _pickImages(BuildContext context) async {
    final session = _ref.read(agentChatNotifierProvider).activeSessionId;
    final target = _notifier.activeTarget;
    final result = await pickImageFiles(allowMultiple: true, withData: true);
    if (result == null || !_isMounted()) return;
    final files = <DroppedFileData>[];
    for (final file in result.files) {
      // 读字节之前先按文件大小挡掉，避免把超限文件整个读进内存。
      if (file.size > AgentChatInlineImagePolicy.maxBytes) {
        if (!_isMounted() || !context.mounted) return;
        _showImageRejection(
          context,
          file.name,
          AgentChatInlineImageRejection.tooLarge,
        );
        continue;
      }
      final bytes = await _readImageBytes(file);
      if (!_isMounted()) return;
      if (bytes == null) continue;
      files.add(DroppedFileData(fileName: file.name, bytes: bytes));
    }
    if (!context.mounted ||
        _notifier.activeTarget != target ||
        _ref.read(agentChatNotifierProvider).activeSessionId != session) {
      return;
    }
    _admitImages(context, files);
  }

  /// 剪贴板没有可附加的图片时返回 false，由输入框继续执行文本粘贴。
  Future<bool> _pasteClipboardImage(BuildContext context) async {
    if (_clipboardPasteInFlight) return false;
    _clipboardPasteInFlight = true;
    final session = _ref.read(agentChatNotifierProvider).activeSessionId;
    final target = _notifier.activeTarget;
    try {
      final file = await _ref.read(clipboardFileReaderProvider)(
        logTag: 'AgentChatPaste',
        priority: ClipboardContentPriority.text,
      );
      if (file == null) return false;
      if (_isMounted() &&
          context.mounted &&
          _notifier.activeTarget == target &&
          _ref.read(agentChatNotifierProvider).activeSessionId == session) {
        _admitImages(context, [file]);
      }
      return true;
    } finally {
      _clipboardPasteInFlight = false;
    }
  }

  Future<void> _attachImageFiles(
    BuildContext context,
    List<DroppedFileData> files,
  ) async {
    if (!_isMounted() || !context.mounted) return;
    _admitImages(context, files);
  }

  void _admitImages(BuildContext context, Iterable<DroppedFileData> files) {
    for (final file in files) {
      switch (AgentChatInlineImagePolicy.check(file.bytes)) {
        case AgentChatInlineImageAccepted(:final mimeType):
          _controller.addPendingImage(
            PendingAgentChatImage(
              name: file.fileName,
              bytes: file.bytes,
              mimeType: mimeType,
            ),
          );
        case AgentChatInlineImageRejected(:final reason):
          _showImageRejection(context, file.fileName, reason);
      }
    }
    _controller.inputFocus.requestFocus();
  }

  void _showImageRejection(
    BuildContext context,
    String fileName,
    AgentChatInlineImageRejection reason,
  ) {
    final l10n = context.l10n;
    AppToast.error(context, switch (reason) {
      AgentChatInlineImageRejection.tooLarge => l10n.agentChat_imageTooLarge(
        fileName,
        AgentChatInlineImagePolicy.maxMegabytes,
      ),
      AgentChatInlineImageRejection.unsupportedFormat =>
        l10n.agentChat_unsupportedImageFormat(fileName),
    });
  }

  Future<void> _attachCurrentCanvas(
    BuildContext context,
    AgentChatResourceReference? reference,
  ) async {
    if (reference == null) return;
    final session = _ref.read(agentChatNotifierProvider).activeSessionId;
    final unavailableMessage = context.l10n.agentChat_resourceUnavailable;
    final canvasLabel = context.l10n.agentChat_currentCanvas;
    try {
      if (!await _notifier
          .resolveResourcePreview(reference)
          .then((value) => value?.bytes?.isNotEmpty == true)) {
        throw StateError(unavailableMessage);
      }
      if (!_isMounted() ||
          _currentCanvasReference?.resourceId != reference.resourceId ||
          _ref.read(agentChatNotifierProvider).activeSessionId != session) {
        return;
      }
      await _notifier.addPendingResource(
        AgentChatResourceReference(
          kind: reference.kind,
          source: reference.source,
          resourceId: reference.resourceId,
          display: {'name': canvasLabel},
        ),
      );
      if (_isMounted()) _controller.inputFocus.requestFocus();
    } on Object catch (error) {
      if (_isMounted() && context.mounted) {
        AppToast.error(
          context,
          context.l10n.agentChat_addResourceFailed('$error'),
        );
      }
    }
  }

  Future<void> _copyUserMessage(
    BuildContext context,
    UserMessage message,
  ) async {
    await Clipboard.setData(
      ClipboardData(text: _editableTextForUserMessage(message)),
    );
    if (_isMounted() && context.mounted) {
      AppToast.info(context, context.l10n.common_copied);
    }
  }

  Future<void> _editUserMessage(
    AgentChatState state,
    Message sourceMessage,
    int messageIndex,
  ) async {
    final lastUserIndex = state.messages.lastIndexWhere(isVisualUserMessage);
    final safe =
        state.status != AgentChatRunStatus.running &&
        !state.sessionTransitioning &&
        state.queuedMessages.isEmpty &&
        state.pendingResources.isEmpty &&
        messageIndex == lastUserIndex;
    if (!safe) return;
    final entry = _notifier.lastVisibleUserEntry;
    if (entry == null || !identical(entry.message, sourceMessage)) return;
    final UserMessage message;
    final references = <AgentChatResourceReference>[];
    final envelope = asAgentPromptEnvelope(sourceMessage);
    if (sourceMessage is UserMessage) {
      message = sourceMessage;
    } else if (envelope != null) {
      message = visibleUserMessage(sourceMessage)!;
      final details = envelope.details;
      final encoded = details is Map ? details['references'] : null;
      if (encoded is List) {
        for (final value in encoded) {
          if (value is Map) {
            references.add(
              AgentChatResourceReferenceCodec.decodeJsonMap(
                Map<String, dynamic>.from(value),
              ),
            );
          }
        }
      }
    } else {
      return;
    }
    final draft = _draftForUserMessage(message);
    if (draft == null || !_isMounted()) return;
    for (final reference in references) {
      await _notifier.addPendingResource(reference);
    }
    await _notifier.validatePendingResourcesForSend();
    if (!_isMounted()) return;
    _controller.beginEditingUserMessage(entry.id, draft.text, draft.images);
    _controller.inputFocus.requestFocus();
  }

  void _cancelUserMessageEdit() {
    _controller.cancelEditingUserMessage();
    unawaited(_notifier.clearPendingResources());
  }

  Future<void> _editQueuedMessage(AgentQueuedMessage queued) async {
    final removed = await _notifier.removeQueuedMessage(queued);
    if (removed == null || !_isMounted()) return;
    final userMessage = visibleUserMessage(removed);
    final envelope = asAgentPromptEnvelope(removed);
    if (envelope != null) {
      final details = envelope.details;
      final references = details is Map ? details['references'] : null;
      if (references is List) {
        for (final value in references) {
          if (value is Map) {
            await _notifier.addPendingResource(
              AgentChatResourceReferenceCodec.decodeJsonMap(
                Map<String, dynamic>.from(value),
              ),
            );
          }
        }
      }
    }
    if (userMessage == null || !_isMounted()) return;
    final draft = _draftForUserMessage(userMessage);
    if (draft == null) return;
    _controller.restoreDraft(draft.text, draft.images);
    _controller.inputFocus.requestFocus();
  }

  Future<void> _copyAssistantMessage(
    BuildContext context,
    AssistantMessage message,
  ) async {
    await Clipboard.setData(ClipboardData(text: message.text));
    if (_isMounted() && context.mounted) {
      AppToast.info(context, context.l10n.common_copied);
    }
  }

  Future<void> _retryLastMessage(BuildContext context) async {
    if (!await _prepareTarget() || !_isMounted()) return;
    _controller.followLatest();
    final chat = _notifier;
    if (chat.activeTarget != newImageTarget) {
      await chat.retryLastMessage();
      return;
    }
    final session = _ref.read(agentChatNotifierProvider).activeSessionId;
    bool current() =>
        _isMounted() &&
        context.mounted &&
        chat.activeTarget == newImageTarget &&
        _ref.read(agentChatNotifierProvider).activeSessionId == session;
    await chat.retryLastMessage(
      send: (message, onAccepted) async {
        if (!current()) return false;
        final routeCurrent = chat.captureComposerRoute();
        final images = message.content.whereType<UserImageContent>().length;
        if (images > 0) {
          final state = _ref.read(agentChatNotifierProvider);
          final approved = await AssetProtectionGuard.confirmExternalImageSend(
            context: context,
            ref: _ref,
            targetName: state.routeLabel.isEmpty
                ? context.l10n.settings_agent
                : state.routeLabel,
            imageCount: images,
          );
          if (!approved || !current() || !routeCurrent()) return false;
        }
        return _sendContent(
          message.text,
          message.content,
          sessionCurrent: current,
          current: () => current() && routeCurrent(),
          onAccepted: onAccepted,
        );
      },
    );
  }

  _AgentChatMessageDraft? _draftForUserMessage(UserMessage message) {
    final images = <PendingAgentChatImage>[];
    for (final block in message.content) {
      if (block is! UserImageContent) continue;
      final source = block.image.source;
      final bytes = source.bytes;
      final mimeType = source.mimeType;
      if (bytes == null || mimeType == null || mimeType.isEmpty) return null;
      final imageNumber = images.length + 1;
      final extension = switch (mimeType) {
        'image/jpeg' => 'jpg',
        'image/svg+xml' => 'svg',
        _ => mimeType.split('/').last,
      };
      images.add(
        PendingAgentChatImage(
          name: 'image$imageNumber.$extension',
          bytes: bytes,
          mimeType: mimeType,
        ),
      );
    }
    return _AgentChatMessageDraft(
      text: _editableTextForUserMessage(message),
      images: images,
    );
  }

  String _editableTextForUserMessage(UserMessage message) {
    final buffer = StringBuffer();
    var imageNumber = 0;
    for (final block in message.content) {
      if (block is UserTextContent) {
        buffer.write(block.text);
      } else if (block is UserImageContent) {
        imageNumber++;
        final current = buffer.toString();
        if (current.isNotEmpty && !RegExp(r'\s$').hasMatch(current)) {
          buffer.write(' ');
        }
        buffer.write('[image$imageNumber]');
      }
    }
    return buffer.toString();
  }

  Future<Uint8List?> _readImageBytes(PlatformFile file) async {
    if (file.bytes != null) return file.bytes;
    final path = file.path;
    if (path == null || path.isEmpty) return null;
    return File(path).readAsBytes();
  }

  Future<void> _selectPermissionMode(
    BuildContext context,
    AgentPermissionMode mode,
  ) async {
    final confirmed = await confirmAgentPermissionModeChange(
      context: context,
      ref: _ref,
      from: _ref.read(agentSettingsProvider).settings.chat.permissionMode,
      to: mode,
    );
    if (!confirmed || !_isMounted()) return;
    await _notifier.setPermissionMode(mode);
  }

  Future<void> _renameSession(BuildContext context, String sessionId) async {
    final l10n = context.l10n;
    final summary = _ref
        .read(agentChatNotifierProvider)
        .sessions
        .where((session) => session.id == sessionId)
        .firstOrNull;
    final name = await ThemedInputDialog.show(
      context: context,
      title: l10n.common_rename,
      labelText: l10n.agentChat_renameHint,
      initialValue: summary == null || summary.name.isEmpty
          ? null
          : summary.name,
    );
    if (name == null || !_isMounted()) return;
    await _notifier.renameSession(sessionId, name);
  }

  Future<void> _deleteSession(BuildContext context, String sessionId) async {
    final l10n = context.l10n;
    final summary = _ref
        .read(agentChatNotifierProvider)
        .sessions
        .where((session) => session.id == sessionId)
        .firstOrNull;
    final confirmed = await ThemedConfirmDialog.showDelete(
      context: context,
      itemName: summary == null || summary.name.isEmpty
          ? l10n.agentChat_untitled
          : summary.name,
    );
    if (!confirmed || !_isMounted()) return;
    await _notifier.deleteSession(sessionId);
  }

  Future<void> _newSession(BuildContext context) async {
    final state = _ref.read(agentChatNotifierProvider);
    if (!state.initialized) {
      await _notifier.ensureInitialized();
      if (!_isMounted() || !context.mounted) return;
    }
    if (!_ref.read(agentChatNotifierProvider).routeReady) {
      AppToast.info(context, context.l10n.agentChat_newChatNeedSetup);
      return;
    }
    await _notifier.newSession();
  }

  Future<void> _handleMoreAction(
    BuildContext context,
    AgentChatState state,
    AgentChatMoreAction action,
  ) async {
    switch (action) {
      case AgentChatMoreAction.newSession:
        await _newSession(context);
      case AgentChatMoreAction.rename:
        await _renameSession(context, state.activeSessionId);
      case AgentChatMoreAction.compact:
        final outcome = await _notifier.compactNow();
        if (!_isMounted() ||
            !context.mounted ||
            _ref.read(agentChatNotifierProvider).activeSessionId !=
                state.activeSessionId) {
          return;
        }
        _reportCompaction(context, outcome);
      case AgentChatMoreAction.delete:
        await _deleteSession(context, state.activeSessionId);
    }
  }

  /// 压缩不改变可见记录，没有提示用户就无从判断这次点击是否生效。
  void _reportCompaction(
    BuildContext context,
    AgentChatCompactionOutcome outcome,
  ) {
    final l10n = context.l10n;
    switch (outcome) {
      case AgentChatCompactionDone(:final tokensBefore, :final tokensAfter):
        AppToast.info(
          context,
          l10n.agentChat_compactDone(
            formatTokenCount(tokensBefore),
            formatTokenCount(tokensAfter),
          ),
        );
      case AgentChatCompactionSkipped(:final reason):
        AppToast.info(context, switch (reason) {
          AgentChatCompactionSkipReason.busy => l10n.agentChat_compactBusy,
          AgentChatCompactionSkipReason.unavailable =>
            l10n.agentChat_compactUnavailable,
          AgentChatCompactionSkipReason.nothingToCompact =>
            l10n.agentChat_compactNotNeeded,
        });
      case AgentChatCompactionFailed(:final message):
        AppToast.error(context, l10n.agentChat_compactFailed(message));
      case AgentChatCompactionCancelled():
        break;
    }
  }
}

class _AgentChatMessageDraft {
  const _AgentChatMessageDraft({required this.text, required this.images});

  final String text;
  final List<PendingAgentChatImage> images;
}
