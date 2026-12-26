import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../../creation/agent_chat/services/creation_command.dart'
    show artworkTarget;
import '../../../creation/presentation/generation_summary.dart';
import '../../agent/permissions/permissions.dart';
import '../../agent/private_data_guard.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../providers/agent_chat_state.dart';
import 'agent_chat_shared_widgets.dart';
import '../../../../design_system/layouts/interaction_policy.dart';
import '../../../../design_system/theme/theme_extension.dart';
import 'agent_chat_tool_widgets.dart';

/// Adapts an authoritative approval request to the approval surface shared by
/// every Agent chat host.
class AgentChatApprovalCard extends StatefulWidget {
  const AgentChatApprovalCard({
    super.key,
    required this.request,
    required this.onResolve,
  });

  final AgentToolApprovalRequest request;
  final void Function(bool approved) onResolve;

  @override
  State<AgentChatApprovalCard> createState() => _AgentChatApprovalCardState();
}

class _AgentChatApprovalCardState extends State<AgentChatApprovalCard> {
  bool _resolutionSubmitted = false;

  @override
  void didUpdateWidget(AgentChatApprovalCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.request, widget.request)) {
      _resolutionSubmitted = false;
    }
  }

  String _details(Map<String, Object?> sanitized) {
    final visible = Map<String, Object?>.of(sanitized);
    if (widget.request.hasPreparedArguments) {
      visible
        ..remove('workflow')
        ..remove('operation_revision')
        ..remove('definition_revision');
      if (visible['version'] case final Map version
          when version.containsKey('model') &&
              version.containsKey('operation') &&
              version.containsKey('revision')) {
        visible['version'] = Map.of(version)..remove('revision');
      }
    }
    if (visible.isEmpty) return '';
    late String encoded;
    try {
      encoded = const JsonEncoder.withIndent('  ').convert(visible);
    } on JsonUnsupportedObjectError {
      encoded = visible.toString();
    }
    return '${context.l10n.generation_params}\n$encoded';
  }

  Widget? _preparedReview(Map<String, Object?> args) {
    if (!widget.request.hasPreparedArguments) return null;
    final target = args['target'];
    final lockedChanges = args['locked_changes'] as Map?;
    if (args['workflow'] is! String &&
        args['operation_revision'] is! String &&
        args['definition_revision'] is! String &&
        lockedChanges == null) {
      return null;
    }
    final operation = args['operation'];
    final switchToText =
        operation == 'switch_to_text_generation_and_keep_source_image';
    final (isCanvas, scope) = switch (target) {
      'current_canvas' || 'canvas' || {'target': 'canvas'} => (true, null),
      final String name => (false, name),
      {'image': final String id} => (false, artworkTarget(id)),
      {'target': final String name} => (false, name),
      _ => (false, null),
    };
    // 队列旧快照仅有 target 作为电脑 ID，审批中的作用目标需要单独呈现。
    final summaryScope = args['computer'] is String ? scope : null;
    final summary = GenerationSummaryData.fromSnapshot({
      ...args,
      'target': summaryScope,
      'operation': switchToText ? null : operation,
      if (target is Map && args['model'] == null) 'model': target['model'],
    }, locks: lockedChanges?.keys.cast<String>().toSet());
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 4,
      children: [
        if (isCanvas)
          Text(l10n.nav_canvas)
        else if (scope != null && summaryScope == null)
          Text(scope),
        GenerationSummary(data: summary),
        if (lockedChanges != null)
          for (final MapEntry(:key, :value) in lockedChanges.entries)
            Text('$key · $value'),
      ],
    );
  }

  void _resolve(bool approved) {
    if (_resolutionSubmitted) return;
    setState(() => _resolutionSubmitted = true);
    widget.onResolve(approved);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final request = widget.request;
    final sanitized =
        _sanitizeApprovalValue(request.args) as Map<String, Object?>;
    final toolLabel = agentToolLabel(context, request.toolName);
    final permission = request.permission;
    final isDelete =
        permission?.deletesStoredData == true ||
        permission?.operation == AgentPermissionOperation.delete;
    final description = isDelete
        ? l10n.common_deleteItemConfirm(toolLabel)
        : l10n.agentChat_approvalDescription;
    final surface = AgentChatApprovalSurface(
      title: l10n.agentChat_approvalTitle(toolLabel),
      description: description,
      details: _details(sanitized),
      preparedReview: _preparedReview(sanitized),
      impact: [
        if (sanitized
            case {'image_count': final int images, 'batches': final List sizes}
            when request.hasPreparedArguments &&
                request.toolName == 'submit_generation_target')
          '${l10n.onlineGallery_imageCount(images)} · ${sizes.join(' + ')}${sanitized['defer'] == true ? ' · ${l10n.generation_defer}' : ''}',
        if (sanitized
            case {'task_count': final int count, 'batch_size': final int batch}
            when request.hasPreparedArguments &&
                request.toolName == 'enqueue_current_canvas' &&
                count > 1) ...[
          l10n.batchSize_formula(count, batch, count * batch),
          if (sanitized['start_if_empty'] == true)
            '${l10n.drop_addToQueue} → ${l10n.queue_startExecution}'
          else
            l10n.drop_addToQueue,
        ],
        if (request.hasPreparedArguments &&
            sanitized['operation'] ==
                'switch_to_text_generation_and_keep_source_image')
          l10n.agentChat_approvalKeepSource,
        if (sanitized['locked_changes'] case Map(
          isNotEmpty: true,
        ) when request.hasPreparedArguments)
          l10n.agentChat_approvalLockedChanges,
      ],
      costLabel: request.estimatedAnlas == null
          ? null
          : l10n.agentChat_approvalEstimatedAnlas(request.estimatedAnlas!),
      fileTargetLabel: request.fileTargets.isEmpty
          ? null
          : l10n.agentChat_approvalFileTarget(request.fileTargets.join('\n')),
      denyLabel: l10n.agentChat_approvalDeny,
      allowLabel: l10n.agentChat_approvalAllow,
      touchOptimized: context.interactionPolicy.shouldExposeTouchAlternatives,
      onDeny: _resolutionSubmitted ? null : () => _resolve(false),
      onAllow: _resolutionSubmitted ? null : () => _resolve(true),
    );

    return Semantics(
      enabled: !_resolutionSubmitted,
      child: FocusScope(
        canRequestFocus: !_resolutionSubmitted,
        descendantsAreFocusable: !_resolutionSubmitted,
        child: IgnorePointer(
          ignoring: _resolutionSubmitted,
          child: AnimatedOpacity(
            opacity: _resolutionSubmitted ? 0.58 : 1,
            duration: disableAnimations
                ? Duration.zero
                : Theme.of(context).appTheme.fastDuration,
            curve: Theme.of(context).appTheme.standardCurve,
            child: surface,
          ),
        ),
      ),
    );
  }
}

Object? _sanitizeApprovalValue(Object? value, [String? fieldName]) {
  if (value is Uint8List || value is ByteBuffer || value is ByteData) {
    return '[binary omitted]';
  }
  if (value == null || value is bool || value is num) return value;
  if (value is String) {
    if (_isSensitiveField(fieldName) ||
        PrivateDataGuard.detect(value) == 'credential') {
      return '[redacted]';
    }
    if (_isPathField(fieldName)) return '[local path]';
    if (_looksLikeEmbeddedBinary(value)) return '[binary omitted]';
    return PrivateDataGuard.redactAbsolutePaths(value);
  }
  if (value is Map) {
    return <String, Object?>{
      for (final entry in value.entries)
        entry.key.toString(): _sanitizeApprovalValue(
          entry.value,
          entry.key.toString(),
        ),
    };
  }
  if (value is Iterable) {
    return [for (final item in value) _sanitizeApprovalValue(item, fieldName)];
  }
  return _sanitizeApprovalValue(value.toString(), fieldName);
}

bool _isSensitiveField(String? fieldName) {
  final normalized = fieldName?.toLowerCase().replaceAll(
    RegExp('[^a-z0-9]'),
    '',
  );
  if (normalized == null) return false;
  return normalized.contains('token') ||
      normalized.contains('secret') ||
      normalized.contains('password') ||
      normalized.contains('credential') ||
      normalized.contains('authorization') ||
      normalized == 'auth' ||
      normalized == 'cookie' ||
      normalized == 'key' ||
      normalized == 'apikey' ||
      normalized == 'accesskey' ||
      normalized == 'privatekey' ||
      normalized.contains('signature');
}

bool _isPathField(String? fieldName) {
  final normalized = fieldName?.toLowerCase().replaceAll(
    RegExp('[^a-z0-9]'),
    '',
  );
  if (normalized == null) return false;
  return normalized == 'path' ||
      normalized.endsWith('path') ||
      normalized.endsWith('filepath') ||
      normalized == 'directory' ||
      normalized.endsWith('directory');
}

bool _looksLikeEmbeddedBinary(String value) {
  final normalized = value.trimLeft().toLowerCase();
  if (normalized.startsWith('data:') && normalized.contains(';base64,')) {
    return true;
  }
  return value.length > 1024 &&
      RegExp(r'^[A-Za-z0-9+/=_\s-]+$').hasMatch(value);
}
