part of 'model_showroom.dart';

const _maxLoraSampleBytes = 12 * 1024 * 1024;
const _maxLoraSampleRequestBytes = 48 * 1024 * 1024;

String _loraSampleSyncError(BuildContext context, Object error) {
  final l = context.l10n;
  return switch (error) {
    LoraSampleUploadTooLarge() => l.loraSample_tooLarge,
    FormatException() => l.loraSample_invalidImage,
    DioException(:final response) => switch (response?.statusCode) {
      409 => l.loraSample_conflict,
      413 => l.loraSample_tooLarge,
      400 || 415 || 422 => l.loraSample_invalidImage,
      _ => l.showroom_syncFailed,
    },
    _ => l.showroom_syncFailed,
  };
}

/// 只有原始网关回执上的实际 LoRA 与图片证明可供电脑核验生成出处。
Future<bool> showLoraSampleTargets(
  BuildContext context, {
  required Uint8List bytes,
  LocalGenerationReceipt? receipt,
}) async {
  return await AdaptivePresenter.showPanel<bool>(
        context: context,
        title: context.l10n.loraSample_add,
        dialogWidth: 540,
        builder: (_, scroll) =>
            _LoraSampleTargets(bytes: bytes, receipt: receipt, scroll: scroll),
      ) ??
      false;
}

LoraProfile _profileWithCover(LoraProfile profile, String? coverId) =>
    LoraProfile(
      resourceId: profile.resourceId,
      resourceVersion: profile.resourceVersion,
      version: profile.version,
      displayName: profile.displayName,
      description: profile.description,
      categories: profile.categories,
      tags: profile.tags,
      coverId: coverId,
    );

Future<void> _openLoraSampleEditor(BuildContext context, LoraProfile profile) =>
    Navigator.of(
      context,
    ).push<void>(MaterialPageRoute(builder: (_) => _LoraSampleEditor(profile)));

class _LoraSampleEditor extends ConsumerStatefulWidget {
  const _LoraSampleEditor(this.profile);

  final LoraProfile profile;

  @override
  ConsumerState<_LoraSampleEditor> createState() => _LoraSampleEditorState();
}

class _LoraSampleEditorState extends ConsumerState<_LoraSampleEditor> {
  late final _pairing = ref.read(localGenerationProvider).pairingTarget;
  late final _samples = editLoraSamples(widget.profile);
  late String? _cover = widget.profile.coverId;
  bool _dirty = false;
  bool _saving = false;

  void _change(VoidCallback edit) => setState(() {
    edit();
    _dirty = true;
  });

  Future<void> _discard() async {
    if (_saving) return;
    if (_dirty &&
        !await ThemedConfirmDialog.show(
          context: context,
          title: context.l10n.showroom_discardTitle,
          content: '',
          confirmText: context.l10n.showroom_discardConfirm,
          cancelText: context.l10n.showroom_discardKeep,
          type: ThemedConfirmDialogType.warning,
        )) {
      return;
    }
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _sync() async {
    final computer = ref.read(localGenerationProvider);
    if (_pairing != computer.pairingTarget) return;
    setState(() => _saving = true);
    try {
      final result = await computer.syncLoraProfile(
        _profileWithCover(widget.profile, _cover),
        samples: List.unmodifiable(_samples),
      );
      if (!mounted) return;
      if (result == null) {
        AppToast.warning(context, context.l10n.loraSample_conflict);
        return;
      }
      Navigator.of(context).pop();
    } on DioException catch (error) {
      if (mounted) {
        AppToast.warning(context, _loraSampleSyncError(context, error));
      }
    } on FormatException catch (error) {
      if (mounted) {
        AppToast.warning(context, _loraSampleSyncError(context, error));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _addFiles() async {
    final files = await pickImageFiles(allowMultiple: true);
    if (!mounted || files == null) return;
    final encodedMediaBytes = [
      for (final edit in _samples)
        if (edit.bytes case final bytes?) bytes.length,
      for (final file in files.files) file.size,
    ].fold(0, (total, length) => total + ((length + 2) ~/ 3) * 4);
    if (files.files.any((file) => file.size > _maxLoraSampleBytes) ||
        encodedMediaBytes > _maxLoraSampleRequestBytes) {
      AppToast.warning(context, context.l10n.loraSample_tooLarge);
      return;
    }
    final items = <LoraSampleEdit>[];
    try {
      for (final file in files.files) {
        final path = file.path;
        final bytes =
            file.bytes ??
            (path == null ? null : await File(path).readAsBytes());
        if (!mounted) return;
        if (bytes == null || bytes.isEmpty) {
          AppToast.warning(context, context.l10n.loraSample_invalidImage);
          return;
        }
        items.add(LoraSampleEdit(id: const Uuid().v4(), bytes: bytes));
      }
    } on FileSystemException {
      if (mounted) {
        AppToast.warning(context, context.l10n.loraSample_invalidImage);
      }
      return;
    }
    if (items.isEmpty) return;
    _change(() {
      _samples.addAll(items);
      _cover ??= items.first.id;
    });
  }

  void _move(int index, int change) => _change(() {
    final item = _samples.removeAt(index);
    _samples.insert(index + change, item);
  });

  void _remove(int index) => _change(() {
    final item = _samples.removeAt(index);
    if (_cover == item.id) _cover = _samples.firstOrNull?.id;
  });

  void _focus(int index, {double? x, double? y}) {
    final item = _samples[index];
    _change(() {
      _samples[index] = LoraSampleEdit(
        id: item.id,
        x: x ?? item.x,
        y: y ?? item.y,
        bytes: item.bytes,
        imageProofs: item.imageProofs,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final computer = ref.watch(localGenerationProvider);
    final samePair = computer.pairingTarget == _pairing;
    final ready = computer.connected && samePair;
    return PopScope(
      canPop: !_dirty && !_saving,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _discard();
      },
      child: Scaffold(
        appBar: PageTopBar(
          context: context,
          title: l.loraSample_manage,
          actions: [
            CompactIconButton(
              tooltip: l.loraSample_sync,
              icon: Icons.cloud_upload_outlined,
              isLoading: _saving,
              onPressed: ready && _dirty && !_saving ? _sync : null,
            ),
          ],
        ),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(12),
            children: [
              if (!ready) Text(l.showroom_cachedOffline),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: CollectionPrimaryAction(
                  label: l.loraSample_add,
                  onPressed: ready && !_saving ? _addFiles : null,
                ),
              ),
              if (_samples.isEmpty)
                AppStateView.empty(title: l.showroom_noSamples),
              for (var index = 0; index < _samples.length; index++)
                _tile(index, samePair: samePair),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tile(int index, {required bool samePair}) {
    final l = context.l10n;
    final edit = _samples[index];
    final original = widget.profile.samples
        .where((s) => s.id == edit.id)
        .firstOrNull;
    final currentWeight =
        original == null ||
        original.resourceVersion == widget.profile.resourceVersion;
    final enabled = !_saving;
    return Card(
      key: ValueKey(edit.id),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: 16 / 10,
              child: switch ((
                edit.bytes,
                original,
                samePair && currentWeight,
              )) {
                (final bytes?, _, _) => Image.memory(
                  bytes,
                  fit: BoxFit.cover,
                  alignment: Alignment(edit.x, edit.y),
                ),
                (null, final source?, true) => _LoraSampleImage(
                  widget.profile,
                  source,
                  alignment: Alignment(edit.x, edit.y),
                ),
                _ => const Icon(Icons.image_outlined),
              },
            ),
            if (!currentWeight) Text(l.loraSample_previousWeights),
            _SampleAttribution(original?.attribution),
            ExpansionTile(
              title: Text(l.loraSample_focus),
              children: [
                Text('${l.mosaic_positionX} · ${edit.x.toStringAsFixed(2)}'),
                NamedSlider(
                  min: -1,
                  max: 1,
                  value: edit.x,
                  label: l.mosaic_positionX,
                  valueText: (value) => value.toStringAsFixed(2),
                  onChanged: enabled ? (x) => _focus(index, x: x) : null,
                ),
                Text('${l.mosaic_positionY} · ${edit.y.toStringAsFixed(2)}'),
                NamedSlider(
                  min: -1,
                  max: 1,
                  value: edit.y,
                  label: l.mosaic_positionY,
                  valueText: (value) => value.toStringAsFixed(2),
                  onChanged: enabled ? (y) => _focus(index, y: y) : null,
                ),
              ],
            ),
            Wrap(
              alignment: WrapAlignment.end,
              children: [
                CompactIconButton(
                  icon: Icons.image_outlined,
                  tooltip: l.showroom_cover,
                  isActive: _cover == edit.id,
                  toggleable: true,
                  onPressed: enabled && currentWeight
                      ? () => _change(() => _cover = edit.id)
                      : null,
                ),
                CompactIconButton(
                  icon: Icons.arrow_upward,
                  tooltip: l.tagMode_movePrevious,
                  onPressed: !enabled || index == 0
                      ? null
                      : () => _move(index, -1),
                ),
                CompactIconButton(
                  icon: Icons.arrow_downward,
                  tooltip: l.tagMode_moveNext,
                  onPressed: !enabled || index + 1 == _samples.length
                      ? null
                      : () => _move(index, 1),
                ),
                CompactIconButton(
                  icon: Icons.delete_outline,
                  tooltip: l.common_delete,
                  isDanger: true,
                  onPressed: enabled ? () => _remove(index) : null,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _LoraSampleTargets extends ConsumerStatefulWidget {
  const _LoraSampleTargets({
    required this.bytes,
    required this.receipt,
    required this.scroll,
  });

  final Uint8List bytes;
  final LocalGenerationReceipt? receipt;
  final ScrollController scroll;

  @override
  ConsumerState<_LoraSampleTargets> createState() => _LoraSampleTargetsState();
}

class _LoraSampleTargetsState extends ConsumerState<_LoraSampleTargets> {
  late final _pairing = ref.read(localGenerationProvider).pairingTarget;
  final _selected = <String, LoraProfile>{};
  final _ids = <String, String>{};
  bool _saving = false;
  bool _savedAny = false;

  LocalGenerationReceipt? get _proven =>
      widget.receipt?.imageProofs.isNotEmpty == true ? widget.receipt : null;

  Future<void> _sync() async {
    final computer = ref.read(localGenerationProvider);
    if (computer.pairingTarget != _pairing) return;
    if (widget.bytes.length > _maxLoraSampleBytes) {
      AppToast.warning(context, context.l10n.loraSample_tooLarge);
      return;
    }
    setState(() => _saving = true);
    try {
      for (final profile in _selected.values.toList()) {
        if (!mounted || computer.pairingTarget != _pairing) break;
        try {
          final id = _ids.putIfAbsent(profile.resourceId, const Uuid().v4);
          final samples = editLoraSamples(profile);
          final result = await computer.syncLoraProfile(
            _profileWithCover(profile, profile.coverId ?? id),
            samples: [
              ...samples,
              LoraSampleEdit(
                id: id,
                bytes: widget.bytes,
                imageProofs: _proven?.imageProofs ?? const [],
              ),
            ],
          );
          if (!mounted) return;
          if (result == null) {
            AppToast.warning(context, context.l10n.loraSample_conflict);
            break;
          }
          _selected.remove(profile.resourceId);
          _savedAny = true;
        } on DioException catch (error) {
          if (mounted) {
            AppToast.warning(context, _loraSampleSyncError(context, error));
          }
          break;
        } on FormatException catch (error) {
          if (mounted) {
            AppToast.warning(context, _loraSampleSyncError(context, error));
          }
          break;
        }
      }
      if (mounted && _selected.isEmpty) Navigator.of(context).pop(_savedAny);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final computer = ref.watch(localGenerationProvider);
    final ready = computer.connected && computer.pairingTarget == _pairing;
    final used = widget.receipt?.conditions.loras ?? const <LocalLora>[];
    final resources = LoraCatalog(
      computer.registry,
    ).sampleTargets(widget.receipt);
    final resourceNames = {
      for (final resource in LoraCatalog(computer.registry).entries)
        resource.id: resource.loraProfile?.displayName ?? resource.name,
    };
    return PopScope(
      canPop: !_saving,
      child: Column(
        children: [
          Expanded(
            child: ListView(
              controller: widget.scroll,
              padding: const EdgeInsets.all(12),
              children: [
                if (!ready) Text(l.showroom_cachedOffline),
                Text(
                  _proven == null
                      ? l.loraSample_manualSource
                      : l.loraSample_generatedSource,
                ),
                if (used.isNotEmpty)
                  Text(
                    [
                      if (used.length > 1) l.loraSample_combinations,
                      for (final entry in used)
                        '${resourceNames[entry.resourceId] ?? entry.id} · ${entry.model}${entry.clip == null ? '' : ' / ${entry.clip}'}',
                    ].join(' · '),
                  ),
                if (resources.isEmpty)
                  AppStateView.empty(title: l.showroom_empty),
                for (final resource in resources)
                  CheckboxListTile(
                    title: Text(resource.loraProfile!.displayName),
                    value: _selected.containsKey(resource.id),
                    onChanged: !ready || _saving
                        ? null
                        : (checked) => setState(() {
                            if (checked == true) {
                              _selected[resource.id] = resource.loraProfile!;
                            } else {
                              _selected.remove(resource.id);
                            }
                          }),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                TextButton(
                  onPressed: _saving
                      ? null
                      : () => Navigator.pop(context, _savedAny),
                  child: Text(l.common_cancel),
                ),
                FilledButton(
                  onPressed: !ready || _selected.isEmpty || _saving
                      ? null
                      : _sync,
                  child: Text(l.loraSample_sync),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
