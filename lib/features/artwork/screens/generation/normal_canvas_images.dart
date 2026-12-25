import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../../design_system/components/compact_icon_button.dart';
import '../../../../design_system/components/themed_button.dart';
import '../../../../design_system/feedback/app_toast.dart';
import '../../../../design_system/layouts/adaptive_form_footer.dart';
import '../../../../design_system/layouts/adaptive_presenter.dart';
import '../../../../infrastructure/gateway/local_composition.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../agent/agent_chat/providers/agent_chat_notifier.dart';
import '../../../agent/agent_chat/widgets/canvas_assistant_input.dart';
import '../../../agent/agent_chat/widgets/workspace_assistant.dart'
    show newImageTarget;
import '../../../creation/application/canvas_model_operations.dart';
import '../../../creation/presentation/condition_feedback.dart';
import '../../../library/widgets/image_picker_card/_internal/picker_handler.dart';
import '../../../library/widgets/image_picker_card/image_picker_result.dart';
import 'normal_image_picker.dart';

typedef CanvasImageUsePreparation = ({
  List<NormalImageUse> uses,
  Future<bool> Function(NormalImageSelection) apply,
});

/// 捕获打开选择器时的画布。迟到结果由创作应用层判为过期。
CanvasImageUsePreparation? prepareCanvasImageUse(WidgetRef ref) {
  final context = ref.context;
  final draft = _openDraft(ref);
  if (draft.uses.isEmpty) return null;
  return (
    uses: draft.uses,
    apply: (selection) {
      if (!context.mounted || !draft.add(selection)) {
        return Future.value(false);
      }
      return draft.apply(context);
    },
  );
}

/// LoRA 快捷选择器只暂存一张人物图，实际合并由 LoRA 提交处理。
Future<LocalReference?> pickCanvasSubjectReference(
  BuildContext context,
  WidgetRef ref,
) async {
  final draft = _openDraft(ref);
  final role = draft.roles[NormalImageUse.character];
  if (role == null) return null;
  final selection = await showNormalImagePicker(
    context,
    initialPurpose: NormalImagePurpose.generation,
    generationUses: const [NormalImageUse.character],
    allowMultiple: false,
    allowAssistant: false,
    materialLimit: 1,
  );
  if (selection == null || !context.mounted || !draft.baseline.current) {
    return null;
  }
  return _CanvasImagesDraft.reference(role, selection.images.single);
}

Future<void> showNormalCanvasImages(BuildContext context, WidgetRef ref) async {
  final draft = _openDraft(ref);
  String? activeCanvasSession() {
    final state = ref.read(agentChatNotifierProvider);
    final chat = ref.read(agentChatNotifierProvider.notifier);
    return chat.activeTarget == newImageTarget &&
            !state.sessionTransitioning &&
            state.activeSessionId.isNotEmpty
        ? state.activeSessionId
        : null;
  }

  final session = activeCanvasSession();
  final attachments = await AdaptivePresenter.showForm<List<ImagePickerResult>>(
    context: context,
    title: context.l10n.canvasQuick_images,
    builder: (_, controller) => _CanvasImagesPanel(
      draft: draft,
      controller: controller,
      canAttach: () =>
          context.mounted &&
          (session == null || activeCanvasSession() == session),
    ),
  );
  if (context.mounted && attachments != null && attachments.isNotEmpty) {
    await attachCanvasAssistantImages(
      ref,
      attachments,
      expectedSessionId: session,
    );
  }
}

_CanvasImagesDraft _openDraft(WidgetRef ref) {
  final operations = ref.read(canvasModelOperationsProvider);
  final baseline = operations.beginEdit();
  return _CanvasImagesDraft(
    operations,
    baseline,
    operations.imageUses(baseline),
  );
}

class _CanvasImagesDraft {
  _CanvasImagesDraft(this.operations, this.baseline, this.capability)
    : source = baseline.input.sourceImage,
      mask = baseline.input.maskImage,
      references = [...baseline.composition.references];

  final CanvasModelOperations operations;
  final CanvasModelEdit baseline;
  final CanvasImageUses capability;
  Uint8List? source;
  Uint8List? mask;
  final List<LocalReference> references;
  final attachments = <ImagePickerResult>[];
  bool changed = false;
  bool activateSource = false;

  late final roles = <NormalImageUse, LocalConditionOption>{
    for (final role in capability.roles)
      if (_useForRole(role.id) case final use?) use: role,
  };

  late final uses = List<NormalImageUse>.unmodifiable([
    if (capability.allowsSource) NormalImageUse.source,
    ...roles.keys,
    if (capability.allowsMask) NormalImageUse.localEdit,
  ]);

  bool add(
    NormalImageSelection selection, {
    int? replaceReference,
    bool replaceSource = false,
  }) {
    final use = selection.generationUse;
    if (use == null) {
      if (selection.sendToAssistant) {
        attachments.addAll(selection.images);
        if (replaceReference != null) {
          references.removeAt(replaceReference);
          changed = true;
        } else if (replaceSource) {
          removeSource();
        }
      }
      return false;
    }
    if (!uses.contains(use)) return false;
    if (use == NormalImageUse.source || use == NormalImageUse.localEdit) {
      source = selection.images.single.bytes;
      mask = selection.mask?.bytes;
      activateSource = true;
      if (replaceReference != null) references.removeAt(replaceReference);
    } else {
      final role = roles[use]!;
      if (replaceReference == null) {
        references.addAll(
          selection.images.map((image) => reference(role, image)),
        );
      } else {
        final previous = references[replaceReference];
        references[replaceReference] = reference(
          role,
          selection.images.single,
          previous: previous,
        );
      }
    }
    if (selection.sendToAssistant) attachments.addAll(selection.images);
    changed = true;
    return true;
  }

  void removeSource() {
    source = null;
    mask = null;
    activateSource = false;
    changed = true;
  }

  Future<bool> apply(BuildContext context) async {
    if (!changed) return true;
    final route = ModalRoute.of(context);
    bool current() => context.mounted && (route?.isCurrent ?? true);
    final result = await operations.applyImages(
      baseline: baseline,
      current: current,
      source: source,
      mask: mask,
      references: List.unmodifiable(references),
      strictMask: mask != null && !identical(mask, baseline.input.maskImage)
          ? true
          : null,
      activateSource: activateSource,
    );
    if (!context.mounted) return false;
    if (!result.applied) {
      final l = context.l10n;
      AppToast.warning(
        context,
        result.localizedReason(l) ??
            (result.status == CreationEditStatus.locked
                ? l.studio_protected
                : l.localImageUnsupportedOperation),
      );
    }
    return result.applied;
  }

  static NormalImageUse? _useForRole(String role) => switch (role) {
    'style' => NormalImageUse.style,
    'subject' => NormalImageUse.character,
    'composition' => NormalImageUse.composition,
    _ => null,
  };

  static LocalReference reference(
    LocalConditionOption role,
    ImagePickerResult image, {
    LocalReference? previous,
  }) => LocalReference(
    previous?.id ?? const Uuid().v4(),
    role.id,
    previous?.role == role.id ? previous!.strength : role.initial,
    image.bytes,
  );
}

class _CanvasImagesPanel extends StatefulWidget {
  const _CanvasImagesPanel({
    required this.draft,
    required this.controller,
    required this.canAttach,
  });

  final _CanvasImagesDraft draft;
  final ScrollController controller;
  final bool Function() canAttach;

  @override
  State<_CanvasImagesPanel> createState() => _CanvasImagesPanelState();
}

class _CanvasImagesPanelState extends State<_CanvasImagesPanel> {
  _CanvasImagesDraft get _draft => widget.draft;
  bool _working = false;

  Future<void> _pick({
    NormalImageUse? use,
    int? referenceIndex,
    bool replaceSource = false,
  }) async {
    final replacing = replaceSource || referenceIndex != null;
    final l = context.l10n;
    final bytes = replaceSource
        ? _draft.source
        : referenceIndex == null
        ? null
        : _draft.references[referenceIndex].image;
    final mask = replaceSource ? _draft.mask : null;
    setState(() => _working = true);
    try {
      final selection = await showNormalImagePicker(
        context,
        initialPurpose: NormalImagePurpose.generation,
        generationUses: replaceSource
            ? _draft.uses
                  .where(
                    (item) =>
                        item == NormalImageUse.source ||
                        item == NormalImageUse.localEdit,
                  )
                  .toList()
            : _draft.uses,
        initialGenerationUse: use,
        images: [
          if (bytes is Uint8List)
            ImagePickerResult(
              bytes: bytes,
              fileName: use == null
                  ? l.canvasQuick_images
                  : normalImageUseLabel(l, use),
            ),
        ],
        initialMask: mask == null
            ? null
            : ImagePickerResult(
                bytes: mask,
                fileName: l.canvasImage_selectMask,
              ),
        allowMultiple: !replacing,
        materialLimit: replacing
            ? 1
            : math.max(1, _draft.capability.referenceLimit),
      );
      if (!mounted || selection == null) return;
      setState(
        () => _draft.add(
          selection,
          replaceReference: referenceIndex,
          replaceSource: replaceSource,
        ),
      );
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _replaceMask() async {
    setState(() => _working = true);
    try {
      final image = await PickerHandler.pickImage(
        l10n: context.l10n,
        onError: (message) {
          if (mounted) AppToast.error(context, message);
        },
      );
      if (!mounted || image == null) return;
      setState(() {
        _draft.mask = image.bytes;
        _draft.changed = true;
      });
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _apply() async {
    if (_draft.attachments.isNotEmpty && !widget.canAttach()) {
      AppToast.warning(context, context.l10n.agentChat_requestFailed);
      return;
    }
    setState(() => _working = true);
    try {
      if (await _draft.apply(context) && mounted) {
        Navigator.of(
          context,
        ).pop(List<ImagePickerResult>.unmodifiable(_draft.attachments));
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final source = _draft.source;
    final mask = _draft.mask;
    return ListView(
      controller: widget.controller,
      shrinkWrap: true,
      children: [
        if (source != null)
          _row(
            title: mask == null
                ? l.canvasImage_source
                : l.canvasImage_localEdit,
            bytes: source,
            replace:
                _draft.capability.allowsSource || _draft.capability.allowsMask
                ? () => _pick(
                    use: mask == null
                        ? NormalImageUse.source
                        : NormalImageUse.localEdit,
                    replaceSource: true,
                  )
                : null,
            remove: () => setState(_draft.removeSource),
          ),
        if (mask != null)
          _row(
            title: l.canvasImage_selectMask,
            bytes: mask,
            replace: source != null && _draft.capability.allowsMask
                ? _replaceMask
                : null,
            remove: () => setState(() {
              _draft.mask = null;
              _draft.changed = true;
            }),
          ),
        for (final (index, reference) in _draft.references.indexed)
          _row(
            title: _roleLabel(reference.role),
            bytes: reference.image is Uint8List
                ? reference.image as Uint8List
                : null,
            replace: _draft.uses.isEmpty
                ? null
                : () => _pick(
                    use: _CanvasImagesDraft._useForRole(reference.role),
                    referenceIndex: index,
                  ),
            remove: () => setState(() {
              _draft.references.removeAt(index);
              _draft.changed = true;
            }),
          ),
        ListTile(
          key: const ValueKey('canvas-images-add'),
          leading: const Icon(Icons.add_photo_alternate_outlined),
          title: Text(l.canvasImage_select),
          enabled: !_working,
          onTap: _working ? null : () => _pick(),
        ),
        if (_draft.attachments.isNotEmpty)
          for (final (index, image) in _draft.attachments.indexed)
            _row(
              title: '${l.canvasImage_assistant} · ${image.fileName}',
              bytes: image.bytes,
              remove: () => setState(() => _draft.attachments.removeAt(index)),
            ),
        AdaptiveFormFooter(
          cancelEnabled: !_working,
          primary: ThemedButton(
            onPressed:
                _working || (!_draft.changed && _draft.attachments.isEmpty)
                ? null
                : _apply,
            label: Text(l.common_apply),
          ),
        ),
      ],
    );
  }

  String _roleLabel(String role) {
    final use = _CanvasImagesDraft._useForRole(role);
    return use == null ? role : normalImageUseLabel(context.l10n, use);
  }

  Widget _row({
    required String title,
    Uint8List? bytes,
    VoidCallback? replace,
    required VoidCallback remove,
  }) => ListTile(
    title: Text(title),
    leading: bytes == null
        ? const Icon(Icons.broken_image_outlined)
        : SizedBox.square(
            dimension: 44,
            child: Image.memory(
              bytes,
              cacheWidth: 88,
              fit: BoxFit.cover,
              excludeFromSemantics: true,
              errorBuilder: (_, _, _) =>
                  const Icon(Icons.broken_image_outlined),
            ),
          ),
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (replace != null)
          CompactIconButton(
            icon: Icons.swap_horiz,
            tooltip: context.l10n.common_replace,
            onPressed: _working ? null : replace,
          ),
        CompactIconButton(
          icon: Icons.close,
          tooltip: context.l10n.common_delete,
          onPressed: _working ? null : remove,
        ),
      ],
    ),
  );
}
