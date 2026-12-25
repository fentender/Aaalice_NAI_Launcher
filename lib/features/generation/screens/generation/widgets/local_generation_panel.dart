import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../../shared/utils/localization_extension.dart';
import '../../../../../infrastructure/gateway/image_peer.dart';
import '../../../../../design_system/layouts/adaptive_presenter.dart';
import '../../../../../design_system/layouts/content_sized_adaptive_form.dart';
import '../../../providers/generation/local_generation_controller.dart';
import '../../../../queue/providers/queue_execution_provider.dart';
import '../../../providers/image_generation_provider.dart';
import '../../../../../design_system/feedback/app_toast.dart';
import '../../../../../design_system/components/elevated_card.dart';
import 'generation_param_sections.dart';
import 'computer_progress.dart';
import 'image_pair_scanner.dart';

class LocalGenerationButton extends ConsumerWidget {
  const LocalGenerationButton({super.key});

  static void open(BuildContext context, WidgetRef ref) {
    final controller = ref.read(localGenerationProvider);
    final settings = controller.restore();
    AdaptivePresenter.showForm<void>(
      context: context,
      title: context.l10n.localImage_title,
      dialogWidth: 540,
      expandCompact: true,
      builder: (_, scroll) => _LocalGenerationPanel(
        controller: controller,
        settings: settings,
        scroll: scroll,
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return IconButton(
      icon: const Icon(Icons.computer_rounded),
      tooltip: context.l10n.localImage_title,
      onPressed: () => open(context, ref),
    );
  }
}

class _LocalGenerationPanel extends ConsumerStatefulWidget {
  const _LocalGenerationPanel({
    required this.controller,
    required this.settings,
    required this.scroll,
  });

  final LocalGenerationController controller;
  final Future<void> settings;
  final ScrollController? scroll;

  @override
  ConsumerState<_LocalGenerationPanel> createState() =>
      _LocalGenerationPanelState();
}

class _LocalGenerationPanelState extends ConsumerState<_LocalGenerationPanel> {
  final _address = TextEditingController();
  final _code = TextEditingController();
  bool _editing = false;
  bool _ready = false;

  LocalGenerationController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    widget.settings.then((_) {
      if (!mounted) return;
      if (!_controller.paired) {
        _address.text = Platform.isWindows && _controller.address.isEmpty
            ? 'http://127.0.0.1:8191'
            : _controller.address;
        _code.text = _controller.code;
      }
      setState(() => _ready = true);
    });
  }

  @override
  void dispose() {
    _address.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _scan() async {
    final pair = await Navigator.of(context).push<ImagePair>(
      MaterialPageRoute(builder: (_) => const ImagePairScanner()),
    );
    if (pair == null || !mounted) return;
    await _controller.connect(pair.address, pair.code);
    if (mounted) setState(() => _editing = false);
  }

  Future<void> _connect() async {
    final url = Uri.tryParse(_address.text.trim());
    final code = _code.text.trim();
    if (url == null ||
        !['http', 'https'].contains(url.scheme) ||
        url.host.isEmpty ||
        url.userInfo.isNotEmpty ||
        url.hasQuery ||
        url.hasFragment ||
        code.isEmpty) {
      AppToast.warning(context, context.l10n.localImage_invalid);
      return;
    }
    await _controller.connect(url.toString(), code);
    if (mounted) setState(() => _editing = false);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final tracking = !_ready || _controller.busy || _controller.hasJob;
        final l = context.l10n;
        return ContentSizedAdaptiveForm(
          scrollController: widget.scroll,
          content: [
            if (tracking) const LocalCanvasTaskStatus(),
            if (_controller.phase == LocalPhase.offline ||
                _controller.phase == LocalPhase.failed ||
                _controller.error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: SelectableText(
                  _controller.phase == LocalPhase.offline
                      ? l.localImage_offline
                      : !_controller.connected
                      ? l.localImage_invalid
                      : _controller.error ?? l.localImage_failed,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (!tracking) _connection(),
          ],
        );
      },
    );
  }

  Widget _connection() {
    final l = context.l10n;
    final editing = _editing || !_controller.connected;
    return ElevatedCard(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          if (editing) ...[
            if (Platform.isAndroid) ...[
              FilledButton.icon(
                onPressed: _scan,
                icon: const Icon(Icons.qr_code_scanner),
                label: Text(l.localImage_scan),
              ),
              if (_controller.paired)
                OutlinedButton(
                  onPressed: () async {
                    await _controller.connect(
                      _controller.address,
                      _controller.code,
                    );
                    if (mounted) setState(() => _editing = false);
                  },
                  child: Text(l.localImage_reconnect),
                ),
              Text(l.localImage_manual),
            ],
            TextField(
              controller: _address,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: l.settings_comfyUiServerUrl,
                hintText: 'http://192.168.1.10:8191',
              ),
            ),
            TextField(
              controller: _code,
              obscureText: true,
              enableSuggestions: false,
              autocorrect: false,
              decoration: InputDecoration(labelText: l.localImage_code),
            ),
            FilledButton(
              onPressed: _connect,
              child: Text(l.localImage_connect),
            ),
          ] else ...[
            Material(
              type: MaterialType.transparency,
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  _controller.paired ? l.localImage_pc : _controller.address,
                ),
                subtitle: _controller.paired
                    ? Text(switch (_controller.relayed) {
                        true => l.localImage_relay,
                        false => l.localImage_direct,
                        null => l.localImage_paired,
                      })
                    : null,
                leading: const Icon(Icons.computer),
                trailing: const Icon(Icons.edit_outlined),
                onTap: () => setState(() => _editing = true),
              ),
            ),
            if (_controller.models.isEmpty) Text(l.localImage_empty),
            TextButton.icon(
              icon: const Icon(Icons.refresh),
              label: Text(l.common_refresh),
              onPressed: _controller.refresh,
            ),
          ],
        ],
      ),
    );
  }
}

class LocalCanvasTaskStatus extends ConsumerWidget {
  const LocalCanvasTaskStatus({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final computer = ref.watch(localGenerationProvider);
    final l = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const AgentComputerProgress(),
        if (computer.progress case final task?)
          ComputerProgressBar(task)
        else if (computer.busy) ...[
          const LinearProgressIndicator(),
          Text(switch (computer.phase) {
            LocalPhase.pending => l.comfyWorkflow_queued,
            LocalPhase.running => l.comfyWorkflow_processing,
            LocalPhase.downloading => l.comfyWorkflow_downloading,
            LocalPhase.saving => l.common_saving,
            LocalPhase.submitting =>
              computer.uploadingImage
                  ? l.comfyWorkflow_uploadingImage
                  : l.comfyWorkflow_submitting,
            _ => l.common_loading,
          }),
        ],
        if (computer.phase == LocalPhase.offline)
          Text(l.localImage_offline)
        else if (computer.error case final error?)
          Text(error),
        if (computer.hasJob && !computer.busy)
          const LocalCanvasRecoveryActions(),
      ],
    );
  }
}

class LocalCanvasRecoveryActions extends ConsumerWidget {
  const LocalCanvasRecoveryActions({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    Future<void> resume({bool forget = false}) => ref
        .read(queueExecutionNotifierProvider.notifier)
        .resumeComputer(forget: forget);
    if (compact) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          IconButton(
            onPressed: resume,
            tooltip: l.localImage_resume,
            icon: const Icon(Icons.download_outlined),
          ),
          IconButton(
            onPressed: () => resume(forget: true),
            tooltip: l.localImage_abandon,
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      );
    }
    return Wrap(
      children: [
        TextButton(onPressed: resume, child: Text(l.localImage_resume)),
        TextButton(
          onPressed: () => resume(forget: true),
          child: Text(l.localImage_abandon),
        ),
      ],
    );
  }
}

class LocalCanvasResults extends ConsumerWidget {
  const LocalCanvasResults({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final computer = ref.watch(localGenerationProvider);
    if (computer.results.isEmpty) return const SizedBox.shrink();
    return ElevatedCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          ParamSectionTitle(context.l10n.img2img_directorResult),
          for (final entry in computer.results.entries) ...[
            Text(entry.key, style: Theme.of(context).textTheme.labelLarge),
            for (final value in entry.value)
              switch (value) {
                final GeneratedImage image => Image.memory(
                  image.bytes,
                  height: 180,
                ),
                final LocalVideoOutput video => FilledButton.tonalIcon(
                  icon: const Icon(Icons.download),
                  onPressed: () =>
                      computer.saveVideo(video, context.l10n.common_save),
                  label: Text(video.filename),
                ),
                _ => SelectableText(value.toString()),
              },
          ],
        ],
      ),
    );
  }
}
