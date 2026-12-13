import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/platform/image_file_picker.dart';
import '../../../../core/utils/localization_extension.dart';
import '../../../../data/datasources/remote/image_peer.dart';
import '../../../../data/datasources/remote/local_image_api.dart';
import '../../../../data/models/image/image_params.dart';
import '../../../adaptive/adaptive_presenter.dart';
import '../../../providers/generation/local_generation_controller.dart';
import '../../../providers/image_generation_provider.dart';
import '../../../widgets/common/app_toast.dart';
import '../../../widgets/common/elevated_card.dart';
import 'generation_param_sections.dart';
import 'image_pair_scanner.dart';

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
  late final ImageParams _initial;
  final _address = TextEditingController();
  final _code = TextEditingController();
  final _prompt = TextEditingController();
  final _negative = TextEditingController();
  final _width = TextEditingController();
  final _height = TextEditingController();
  final _seed = TextEditingController();
  String? _modelId;
  Uint8List? _source;
  Uint8List? _mask;
  late double _strength;
  bool _editing = false;
  bool _ready = false;

  LocalGenerationController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_showResult);
    _initial = ref.read(generationParamsNotifierProvider);
    _prompt.text = _initial.prompt;
    _negative.text = _initial.negativePrompt;
    _width.text = _initial.width.toString();
    _height.text = _initial.height.toString();
    _seed.text = _initial.seed < 0 ? '' : _initial.seed.toString();
    _source = _initial.sourceImage;
    _mask = _initial.maskImage;
    _strength = _initial.strength.clamp(0.01, 1.0);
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
    for (final field in [
      _address,
      _code,
      _prompt,
      _negative,
      _width,
      _height,
      _seed,
    ]) {
      field.dispose();
    }
    super.dispose();
  }

  void _showResult() {
    if (_controller.phase == LocalPhase.done &&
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

  void _generate(LocalImageModel model) {
    final width = int.tryParse(_width.text);
    final height = int.tryParse(_height.text);
    final seed = _seed.text.isEmpty ? -1 : int.tryParse(_seed.text);
    if ((model.usesPrompt && (_prompt.text.trim().isEmpty || seed == null)) ||
        (model.needsSource && _source == null) ||
        (model.needsMask && _mask == null) ||
        (!model.needsSource && (width == null || height == null))) {
      AppToast.warning(context, context.l10n.localImage_invalid);
      return;
    }
    if (model.usesPrompt) {
      ref.read(generationParamsNotifierProvider.notifier)
        ..updatePrompt(_prompt.text.trim())
        ..updateNegativePrompt(_negative.text.trim());
    }
    _controller.generate(
      model,
      _initial.copyWith(
        prompt: _prompt.text.trim(),
        negativePrompt: _negative.text.trim(),
        width: model.needsSource ? _initial.width : width!,
        height: model.needsSource ? _initial.height : height!,
        seed: model.usesPrompt ? seed! : -1,
        sourceImage: _source,
        maskImage: _mask,
        strength: _strength,
      ),
    );
  }

  Future<void> _pick({required bool mask}) async {
    try {
      final result = await pickImageFiles(withData: true);
      if (!mounted || result == null) return;
      final bytes = result.files.single.bytes!;
      setState(() {
        if (mask) {
          _mask = bytes;
        } else {
          _source = bytes;
          _mask = null;
        }
      });
    } on PlatformException catch (e) {
      if (mounted) {
        AppToast.error(context, context.l10n.comfyWorkflow_pickImageFailed(e));
      }
    }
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
        return ListView(
          controller: widget.scroll,
          padding: const EdgeInsets.all(16),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          children: [
            if (!_ready || _controller.busy || _controller.hasJob)
              _task()
            else ...[
              _connection(),
              if (!_editing && model != null) ...[
                const SizedBox(height: 12),
                _parameters(model),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: () => _generate(model),
                  icon: const Icon(Icons.auto_awesome),
                  label: Text(context.l10n.localImage_title),
                ),
              ],
            ],
            if (_controller.phase == LocalPhase.offline ||
                _controller.phase == LocalPhase.failed ||
                _controller.error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: SelectableText(
                  _controller.phase == LocalPhase.offline
                      ? context.l10n.localImage_offline
                      : _controller.error ?? context.l10n.localImage_failed,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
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
    final editing = _editing || _controller.models.isEmpty;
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
            if (_controller.phase == LocalPhase.idle &&
                _controller.address.isNotEmpty &&
                _controller.models.isEmpty)
              Text(l.localImage_empty),
          ] else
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
        ],
      ),
    );
  }

  Widget _parameters(LocalImageModel model) {
    final l = context.l10n;
    return ElevatedCard(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          ParamSectionTitle(l.generation_model),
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
          if (model.needsSource) ..._images(model),
          if (model.usesPrompt) ...[
            TextField(
              controller: _prompt,
              minLines: 2,
              maxLines: 6,
              decoration: InputDecoration(labelText: l.promptToken_prompt),
            ),
            TextField(
              controller: _negative,
              maxLines: 3,
              minLines: 1,
              decoration: InputDecoration(
                labelText: l.promptToken_negativePrompt,
              ),
            ),
            if (!model.needsSource) ...[
              _number(_width, l.comfyWorkflowSlot_targetWidth),
              _number(_height, l.comfyWorkflowSlot_targetHeight),
            ],
            _number(_seed, l.generation_seed, hint: l.generation_seedRandom),
          ],
          if (model.usesStrength) ...[
            Text('${l.img2img_strength} · ${_strength.toStringAsFixed(2)}'),
            Slider(
              value: _strength,
              min: 0.01,
              divisions: 99,
              onChanged: (v) => setState(() => _strength = v),
            ),
          ],
        ],
      ),
    );
  }

  List<Widget> _images(LocalImageModel model) {
    final current = ref.read(
      imageGenerationNotifierProvider.select(
        (state) => state.currentImages.firstOrNull?.bytes,
      ),
    );
    final l = context.l10n;
    return [
      if (_source != null) Image.memory(_source!, height: 140),
      Wrap(
        spacing: 8,
        children: [
          FilledButton.tonalIcon(
            onPressed: () => _pick(mask: false),
            icon: const Icon(Icons.photo_library_outlined),
            label: Text(
              _source == null ? l.img2img_uploadImage : l.img2img_changeImage,
            ),
          ),
          if (current != null)
            TextButton(
              onPressed: () => setState(() {
                _source = current;
                _mask = null;
              }),
              child: Text(l.localImage_current),
            ),
        ],
      ),
      if (model.needsMask) ...[
        if (_mask != null) Image.memory(_mask!, height: 96),
        FilledButton.tonal(
          onPressed: () => _pick(mask: true),
          child: Text(l.localImage_mask),
        ),
      ],
    ];
  }

  Widget _number(
    TextEditingController controller,
    String label, {
    String? hint,
  }) {
    return TextField(
      controller: controller,
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      decoration: InputDecoration(labelText: label, hintText: hint),
    );
  }
}
