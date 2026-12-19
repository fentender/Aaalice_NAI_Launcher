import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/utils/localization_extension.dart';
import '../../../../data/datasources/remote/image_peer.dart';
import '../../../../data/datasources/remote/local_image_api.dart';
import '../../../adaptive/adaptive_presenter.dart';
import '../../../adaptive/content_sized_adaptive_form.dart';
import '../../../providers/generation/local_generation_controller.dart';
import '../../../providers/image_generation_provider.dart';
import '../../../widgets/common/app_toast.dart';
import '../../../widgets/common/elevated_card.dart';
import 'generation_param_sections.dart';
import 'image_pair_scanner.dart';
import 'local_workflow_form.dart';

class LocalGenerationButton extends ConsumerWidget {
  const LocalGenerationButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return IconButton(
      icon: const Icon(Icons.computer_rounded),
      tooltip: context.l10n.localImage_title,
      onPressed: () {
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
      },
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
  String? _modelId;
  bool _editing = false;
  bool _ready = false;

  LocalGenerationController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_showResult);
    widget.settings.then((_) {
      if (!mounted) return;
      if (!_controller.paired) {
        _address.text = _controller.address;
        _code.text = _controller.code;
      }
      setState(() => _ready = true);
    });
  }

  @override
  void dispose() {
    _controller.removeListener(_showResult);
    _address.dispose();
    _code.dispose();
    super.dispose();
  }

  void _showResult() {
    if (_controller.phase == LocalPhase.done &&
        _controller.results.isEmpty &&
        ModalRoute.of(context)!.isCurrent) {
      Navigator.of(context).pop();
    }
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
        final models = _controller.models;
        final model =
            models.where((m) => m.id == _modelId).firstOrNull ??
            models.firstOrNull;
        final tracking = !_ready || _controller.busy || _controller.hasJob;
        return ContentSizedAdaptiveForm(
          scrollController: widget.scroll,
          content: [
            if (tracking) _task(),
            if (_controller.phase == LocalPhase.offline ||
                _controller.phase == LocalPhase.failed ||
                _controller.error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: SelectableText(
                  _controller.phase == LocalPhase.offline
                      ? context.l10n.localImage_offline
                      : _controller.error ?? context.l10n.localImage_failed,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            // 任务提交出错或取消时保留本次编辑，切换描述则重建整份表单。
            Visibility(
              key: const ValueKey('workflow-editor'),
              maintainState: true,
              visible: !tracking,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 16,
                children: [
                  if (!_editing && _controller.results.isNotEmpty) _results(),
                  _connection(),
                  if (!_editing && model != null) _parameters(model),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _task() {
    final l = context.l10n;
    final phase = _controller.phase;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_controller.busy) const LinearProgressIndicator(),
        const SizedBox(height: 12),
        Text(switch (phase) {
          LocalPhase.pending => l.comfyWorkflow_queued,
          LocalPhase.running => l.comfyWorkflow_processing,
          LocalPhase.saving => l.common_save,
          LocalPhase.submitting => l.comfyWorkflow_uploadingImage,
          _ => _controller.hasJob ? l.localImage_pending : l.common_loading,
        }),
        if (phase == LocalPhase.pending || phase == LocalPhase.running)
          TextButton(
            onPressed: _controller.cancel,
            child: Text(l.generation_cancelGeneration),
          ),
        if (_controller.hasJob && !_controller.busy) ...[
          FilledButton(
            onPressed: _controller.resume,
            child: Text(l.localImage_resume),
          ),
          TextButton(
            onPressed: _controller.forget,
            child: Text(l.localImage_abandon),
          ),
        ],
      ],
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
            ListTile(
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

  Widget _parameters(LocalImageModel model) {
    return ElevatedCard(
      key: ObjectKey(model),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          ParamSectionTitle(context.l10n.generation_model),
          DropdownButton<String>(
            value: model.id,
            isExpanded: true,
            itemHeight: null,
            items: [
              for (final option in _controller.models)
                DropdownMenuItem(value: option.id, child: Text(option.name)),
            ],
            onChanged: (id) => setState(() => _modelId = id),
          ),
          if (model.description.isNotEmpty) Text(model.description),
          LocalWorkflowForm(
            model: model,
            onSubmit: (inputs, outputs) =>
                _controller.generate(model, inputs, outputs),
          ),
        ],
      ),
    );
  }

  Widget _results() {
    return ElevatedCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          ParamSectionTitle(context.l10n.img2img_directorResult),
          for (final entry in _controller.results.entries) ...[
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
                      _controller.saveVideo(video, context.l10n.common_save),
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
