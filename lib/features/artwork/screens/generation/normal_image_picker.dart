import 'package:flutter/material.dart';
import 'package:path/path.dart' as path;

import '../../../../design_system/components/compact_icon_button.dart';
import '../../../../design_system/components/themed_button.dart';
import '../../../../design_system/feedback/app_toast.dart';
import '../../../../design_system/layouts/adaptive_form_footer.dart';
import '../../../../design_system/layouts/adaptive_presenter.dart';
import '../../../../l10n/app_localizations.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../library/widgets/image_picker_card/_internal/picker_handler.dart';
import '../../../library/widgets/image_picker_card/image_picker_result.dart';
import 'material_picker.dart';

enum NormalImagePurpose { assistant, generation }

enum NormalImageUse { source, style, character, composition, localEdit }

typedef NormalImageSelection = ({
  List<ImagePickerResult> images,
  bool sendToAssistant,
  NormalImageUse? generationUse,
  ImagePickerResult? mask,
});

/// 返回用户确认的用途。附件入草稿和生成条件写入由调用方分别执行。
Future<NormalImageSelection?> showNormalImagePicker(
  BuildContext context, {
  required NormalImagePurpose initialPurpose,
  required List<NormalImageUse> generationUses,
  List<ImagePickerResult> images = const [],
  NormalImageUse? initialGenerationUse,
  ImagePickerResult? initialMask,
  bool allowMultiple = true,
  bool allowAssistant = true,
  int? materialLimit,
}) {
  assert(allowMultiple || images.length <= 1);
  assert(
    allowAssistant ||
        (initialPurpose == NormalImagePurpose.generation &&
            generationUses.isNotEmpty),
  );
  return AdaptivePresenter.showForm(
    context: context,
    title: context.l10n.canvasQuick_images,
    builder: (context, scrollController) => _NormalImagePicker(
      initialPurpose: initialPurpose,
      generationUses: generationUses,
      images: images,
      initialGenerationUse: initialGenerationUse,
      initialMask: initialMask,
      allowMultiple: allowMultiple,
      allowAssistant: allowAssistant,
      materialLimit: materialLimit,
      scrollController: scrollController,
    ),
  );
}

class _NormalImagePicker extends StatefulWidget {
  const _NormalImagePicker({
    required this.initialPurpose,
    required this.generationUses,
    required this.images,
    required this.initialGenerationUse,
    this.initialMask,
    required this.allowMultiple,
    required this.allowAssistant,
    this.materialLimit,
    required this.scrollController,
  });

  final NormalImagePurpose initialPurpose;
  final List<NormalImageUse> generationUses;
  final List<ImagePickerResult> images;
  final NormalImageUse? initialGenerationUse;
  final ImagePickerResult? initialMask;
  final bool allowMultiple;
  final bool allowAssistant;
  final int? materialLimit;
  final ScrollController scrollController;

  @override
  State<_NormalImagePicker> createState() => _NormalImagePickerState();
}

class _NormalImagePickerState extends State<_NormalImagePicker> {
  late final _images = widget.images.toList();
  late bool _assistant = widget.initialPurpose == NormalImagePurpose.assistant;
  late bool _generation =
      widget.initialPurpose == NormalImagePurpose.generation &&
      widget.generationUses.isNotEmpty;
  late NormalImageUse? _use =
      widget.generationUses.contains(widget.initialGenerationUse)
      ? widget.initialGenerationUse
      : widget.generationUses.length == 1
      ? widget.generationUses.single
      : null;
  late ImagePickerResult? _mask = widget.initialMask;
  bool _picking = false;

  bool get _masked => _generation && _use == NormalImageUse.localEdit;
  bool get _singleSource =>
      _generation && (_use == NormalImageUse.source || _masked);

  bool get _canApply =>
      !_picking &&
      _images.isNotEmpty &&
      (_assistant || _generation) &&
      (!_generation || _use != null) &&
      (!_singleSource || _images.length == 1) &&
      (!_masked || _mask != null);

  Future<void> _pick({bool mask = false}) async {
    final l10n = context.l10n;
    void showError(String message) {
      if (mounted) AppToast.error(context, message);
    }

    setState(() => _picking = true);
    try {
      if (widget.materialLimit case final limit? when !mask) {
        final multiple = widget.allowMultiple && !_singleSource;
        final materials = await pickCreationMaterials(
          context,
          limit: multiple ? limit : 1,
        );
        if (!mounted || materials == null || materials.isEmpty) return;
        setState(() {
          if (!multiple) {
            _images.clear();
            _mask = null;
          }
          final firstIndex = _images.length + 1;
          for (final (index, item) in materials.indexed) {
            _images.add(
              ImagePickerResult(
                bytes: item.bytes,
                fileName: item.path == null
                    ? l10n.creation_imageNumber(firstIndex + index)
                    : path.basename(item.path!),
                path: item.path,
              ),
            );
          }
        });
      } else if (widget.allowMultiple && !_singleSource && !mask) {
        final files = await PickerHandler.pickMultipleImages(
          l10n: l10n,
          onError: showError,
        );
        if (mounted && files.isNotEmpty) {
          setState(() => _images.addAll(files));
        }
      } else {
        final file = await PickerHandler.pickImage(
          l10n: l10n,
          onError: showError,
        );
        if (!mounted || file == null) return;
        setState(() {
          if (mask) {
            _mask = file;
          } else {
            _images
              ..clear()
              ..add(file);
            _mask = null;
          }
        });
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  void _apply() {
    Navigator.of(context).pop<NormalImageSelection>((
      images: List.unmodifiable(_images),
      sendToAssistant: _assistant,
      generationUse: _generation ? _use : null,
      mask: _masked ? _mask : null,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ListView(
      controller: widget.scrollController,
      shrinkWrap: true,
      children: [
        if (widget.allowAssistant)
          CheckboxListTile(
            title: Text(l.canvasImage_assistant),
            subtitle: Text(l.canvasImage_assistantDescription),
            value: _assistant,
            onChanged: (checked) => setState(() => _assistant = checked!),
          ),
        if (widget.allowAssistant)
          CheckboxListTile(
            title: Text(l.canvasImage_generation),
            subtitle: widget.generationUses.isEmpty
                ? Text(l.canvasImage_unsupported)
                : null,
            value: _generation,
            onChanged: widget.generationUses.isEmpty
                ? null
                : (checked) => setState(() => _generation = checked!),
          )
        else
          ListTile(title: Text(l.canvasImage_generation)),
        if (_generation)
          RadioGroup<NormalImageUse>(
            groupValue: _use,
            onChanged: (use) => setState(() => _use = use),
            child: Column(
              children: [
                for (final use in widget.generationUses)
                  RadioListTile(
                    value: use,
                    title: Text(normalImageUseLabel(l, use)),
                  ),
              ],
            ),
          ),
        const Divider(),
        for (final (index, image) in _images.indexed)
          ListTile(
            leading: _preview(image),
            title: Text(image.fileName),
            trailing: CompactIconButton(
              icon: Icons.close,
              tooltip: l.common_delete,
              onPressed: () => setState(() {
                _images.removeAt(index);
                _mask = null;
              }),
            ),
          ),
        ListTile(
          leading: const Icon(Icons.add_photo_alternate_outlined),
          title: Text(l.canvasImage_select),
          enabled: !_picking,
          onTap: _picking ? null : () => _pick(),
        ),
        if (_singleSource && !_masked && _images.length > 1)
          ListTile(title: Text(l.canvasImage_sourceHint)),
        if (_masked)
          ListTile(
            leading: _mask == null
                ? const Icon(Icons.draw_outlined)
                : _preview(_mask!),
            title: Text(_mask?.fileName ?? l.canvasImage_selectMask),
            subtitle: Text(l.canvasImage_maskHint),
            enabled: !_picking,
            onTap: _picking ? null : () => _pick(mask: true),
          ),
        AdaptiveFormFooter(
          primary: ThemedButton(
            onPressed: _canApply ? _apply : null,
            label: Text(l.common_apply),
          ),
        ),
      ],
    );
  }

  Widget _preview(ImagePickerResult image) => SizedBox.square(
    dimension: 44,
    child: Image.memory(
      image.bytes,
      cacheWidth: 88,
      fit: BoxFit.cover,
      excludeFromSemantics: true,
      errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined),
    ),
  );
}

String normalImageUseLabel(AppLocalizations l, NormalImageUse use) =>
    switch (use) {
      NormalImageUse.source => l.canvasImage_source,
      NormalImageUse.style => l.canvasImage_style,
      NormalImageUse.character => l.canvasImage_character,
      NormalImageUse.composition => l.canvasImage_composition,
      NormalImageUse.localEdit => l.canvasImage_localEdit,
    };
