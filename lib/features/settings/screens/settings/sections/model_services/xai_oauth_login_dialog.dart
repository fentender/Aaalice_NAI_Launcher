import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../../../design_system/layouts/adaptive_form_footer.dart';
import '../../../../../../design_system/layouts/adaptive_presenter.dart';
import '../../../../../../design_system/layouts/content_sized_adaptive_form.dart';
import '../../../../../../design_system/theme/core/layered_surface_style.dart';
import '../../../../../../shared/utils/localization_extension.dart';
import '../../../../../prompt/prompt_assistant/services/prompt_assistant_service.dart';
import '../../../../../prompt/prompt_assistant/services/provider_adapters/xai/xai_oauth_client.dart';
import '../../../../../prompt/prompt_assistant/services/provider_adapters/xai/xai_oauth_session.dart';
import '../../../../../prompt/prompt_assistant/services/provider_adapters/xai/xai_oauth_token_manager.dart';

typedef XaiOAuthUriLauncher = Future<bool> Function(Uri uri);
typedef XaiOAuthDelayFn = Future<void> Function(Duration duration);

Future<bool> _defaultLaunchUri(Uri uri) =>
    launchUrl(uri, mode: LaunchMode.externalApplication);

/// 通过 RFC 8628 设备码流程登录 xAI；成功返回已授权会话，取消返回 null。
Future<XaiOAuthSession?> showXaiOAuthLoginDialog(
  BuildContext context, {
  XaiOAuthUriLauncher? launchUri,
  XaiOAuthDelayFn? delay,
}) {
  return AdaptivePresenter.showForm<XaiOAuthSession>(
    context: context,
    dialogWidth: 460,
    headerScrollsWithContent: true,
    title: context.l10n.modelServices_xaiOAuthDialogTitle,
    builder: (context, scrollController) => _XaiOAuthLoginForm(
      scrollController: scrollController,
      launchUri: launchUri ?? _defaultLaunchUri,
      delay: delay ?? Future<void>.delayed,
    ),
  );
}

class _XaiOAuthLoginForm extends ConsumerStatefulWidget {
  const _XaiOAuthLoginForm({
    required this.scrollController,
    required this.launchUri,
    required this.delay,
  });

  final ScrollController scrollController;
  final XaiOAuthUriLauncher launchUri;
  final XaiOAuthDelayFn delay;

  @override
  ConsumerState<_XaiOAuthLoginForm> createState() => _XaiOAuthLoginFormState();
}

class _XaiOAuthLoginFormState extends ConsumerState<_XaiOAuthLoginForm> {
  late final Dio _dio;
  late final XaiOAuthClient _client;
  CancelToken _cancelToken = CancelToken();
  int _flowGeneration = 0;
  XaiDeviceAuthorization? _authorization;
  String? _errorText;
  String? _openBrowserNotice;
  var _loadingCode = true;

  @override
  void initState() {
    super.initState();
    _dio = ref.read(promptAssistantDioProvider);
    _client = ref.read(xaiOAuthClientProvider);
    Future<void>.microtask(_startFlow);
  }

  @override
  void dispose() {
    _flowGeneration++;
    _cancelToken.cancel('dialog closed');
    super.dispose();
  }

  Future<void> _startFlow() async {
    final generation = ++_flowGeneration;
    _cancelToken.cancel('restarted');
    final token = CancelToken();
    _cancelToken = token;

    if (mounted) {
      setState(() {
        _loadingCode = true;
        _authorization = null;
        _errorText = null;
        _openBrowserNotice = null;
      });
    }

    final XaiDeviceAuthorization auth;
    try {
      auth = await _client.requestDeviceCode(_dio, cancelToken: token);
    } on DioException catch (error) {
      if (error.type == DioExceptionType.cancel) return;
      _setFlowError(generation, error.message ?? '$error');
      return;
    } on XaiOAuthException catch (error) {
      _setFlowError(generation, error.message);
      return;
    } catch (error) {
      _setFlowError(generation, '$error');
      return;
    }

    if (!mounted || generation != _flowGeneration) return;
    setState(() {
      _loadingCode = false;
      _authorization = auth;
    });
    unawaited(_pollUntilDone(auth, generation, token));
  }

  Future<void> _pollUntilDone(
    XaiDeviceAuthorization auth,
    int generation,
    CancelToken token,
  ) async {
    var intervalSeconds = auth.intervalSeconds;
    while (mounted && generation == _flowGeneration && !token.isCancelled) {
      await widget.delay(Duration(seconds: intervalSeconds));
      if (!mounted || generation != _flowGeneration || token.isCancelled) {
        return;
      }
      if (!auth.expiresAt.isAfter(DateTime.now().toUtc())) {
        _setFlowError(generation, context.l10n.modelServices_xaiOAuthExpired);
        return;
      }
      try {
        final result = await _client.pollDeviceToken(
          _dio,
          deviceCode: auth.deviceCode,
          cancelToken: token,
        );
        if (!mounted || generation != _flowGeneration || token.isCancelled) {
          return;
        }
        switch (result) {
          case XaiDevicePollPending():
            continue;
          case XaiDevicePollSlowDown():
            intervalSeconds += 5;
            continue;
          case XaiDevicePollAuthorized(:final session):
            Navigator.of(context).pop(session);
            return;
        }
      } on DioException catch (error) {
        if (error.type == DioExceptionType.cancel) return;
        _setFlowError(generation, error.message ?? '$error');
        return;
      } on XaiOAuthException catch (error) {
        if (!mounted || generation != _flowGeneration) return;
        final l10n = context.l10n;
        final message = switch (error.code) {
          XaiOAuthErrorCode.expiredToken => l10n.modelServices_xaiOAuthExpired,
          XaiOAuthErrorCode.accessDenied => l10n.modelServices_xaiOAuthDenied,
          _ => error.message,
        };
        _setFlowError(generation, message);
        return;
      } catch (error) {
        _setFlowError(generation, '$error');
        return;
      }
    }
  }

  void _setFlowError(int generation, String message) {
    if (!mounted || generation != _flowGeneration) return;
    setState(() {
      _loadingCode = false;
      _errorText = message;
    });
  }

  Future<void> _copyUserCode(String userCode) async {
    final l10n = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    await Clipboard.setData(ClipboardData(text: userCode));
    if (!mounted) return;
    messenger?.showSnackBar(
      SnackBar(content: Text(l10n.modelServices_xaiOAuthCodeCopied)),
    );
  }

  Future<void> _openBrowser(XaiDeviceAuthorization auth) async {
    final l10n = context.l10n;
    bool opened;
    try {
      opened = await widget.launchUri(auth.launchUri);
    } catch (_) {
      opened = false;
    }
    if (!mounted) return;
    setState(() {
      _openBrowserNotice = opened
          ? null
          : l10n.modelServices_xaiOAuthOpenFailed(auth.verificationUri);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final auth = _authorization;

    return ContentSizedAdaptiveForm(
      key: const ValueKey('xai-oauth-login-form'),
      scrollController: widget.scrollController,
      content: [
        if (_loadingCode)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_errorText != null) ...[
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: theme.colorScheme.errorContainer.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              _errorText!,
              key: const ValueKey('xai-oauth-error-text'),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onErrorContainer,
              ),
            ),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton.tonalIcon(
              key: const ValueKey('xai-oauth-retry-button'),
              onPressed: _startFlow,
              icon: const Icon(Icons.refresh_rounded),
              label: Text(l10n.modelServices_xaiOAuthRetry),
            ),
          ),
        ] else if (auth != null) ...[
          Text(
            l10n.modelServices_xaiOAuthDialogHint,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: controlSurfaceColor(theme.colorScheme),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SelectableText(
                  auth.userCode,
                  key: const ValueKey('xai-oauth-user-code'),
                  textAlign: TextAlign.center,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.w700,
                    letterSpacing: 2,
                  ),
                ),
                const SizedBox(height: 6),
                SelectableText(
                  auth.verificationUri,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                key: const ValueKey('xai-oauth-open-browser'),
                onPressed: () => _openBrowser(auth),
                icon: const Icon(Icons.open_in_new_rounded),
                label: Text(l10n.modelServices_xaiOAuthOpenBrowser),
              ),
              FilledButton.tonalIcon(
                key: const ValueKey('xai-oauth-copy-code'),
                onPressed: () => _copyUserCode(auth.userCode),
                icon: const Icon(Icons.copy_rounded),
                label: Text(l10n.modelServices_xaiOAuthCopyCode),
              ),
            ],
          ),
          if (_openBrowserNotice case final notice?) ...[
            const SizedBox(height: 10),
            Text(
              notice,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  l10n.modelServices_xaiOAuthWaiting,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ],
      ],
      footer: const AdaptiveFormFooter(
        key: ValueKey('xai-oauth-footer'),
      ),
    );
  }
}
