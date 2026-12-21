import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/utils/inpaint_mask_utils.dart';
import '../../../core/utils/localization_extension.dart';
import '../../providers/generation/image_workflow_controller.dart';
import '../../providers/generation/local_generation_controller.dart';
import '../../providers/image_generation_provider.dart';
import '../../services/image_workflow_launcher.dart';
import '../../widgets/common/app_toast.dart';
import '../../widgets/image_editor/image_editor_screen.dart';
import '../../widgets/image_editor/workspace/inpaint_action_panel.dart';
import 'studio_button.dart';
import 'studio_editor.dart';
import 'studio_translations.dart';

enum _Action { mask, render, ask }

/// 只有电脑局部工作流支持严格合成。其他来源继续使用原有编辑和计费确认。
Future<String?> editStudioImage(
  BuildContext context,
  WidgetRef ref,
  GeneratedImage image,
) async {
  final pc = ref.read(localGenerationProvider);
  final draft = pc.usesComputer ? pc.canvasDraft('inpaint') : null;
  if (draft == null || draft.model.canvas?.operation != 'inpaint') {
    await ImageWorkflowLauncher.openInpaint(context, ref, image.bytes);
    return null;
  }
  final l = context.l10n;
  final params = ref.read(generationParamsNotifierProvider);
  final work = await StudioWork.load(ref, image);
  if (!context.mounted) return null;
  var action = _Action.mask;
  var strict = true;
  var instruction = '';
  final result = await Navigator.of(context, rootNavigator: true)
      .push<ImageEditorResult>(
        MaterialPageRoute(
          builder: (_) => InpaintActionPanel(
            actions: (export) => _Actions(
              terms: {
                for (final w in work.draft.words)
                  if (w.field.isEven && !w.span.disabled && w.span.complete)
                    w.span.raw: w.label,
              },
              export: export,
              onApply: (kind, value, mode) {
                action = kind;
                instruction = value;
                strict = mode;
              },
            ),
            child: ImageEditorScreen(
              initialImage: image.bytes,
              preserveSourceSize: true,
              existingMask: identical(params.sourceImage, image.bytes)
                  ? params.maskImage
                  : null,
              title: l.studio_local,
              mode: ImageEditorMode.inpaint,
            ),
          ),
        ),
      );
  if (result == null || !context.mounted) return null;
  final mask = result.maskImage;
  if (mask == null || !await InpaintMaskUtils.hasMaskedPixelsAsync(mask)) {
    if (context.mounted) AppToast.warning(context, l.studio_maskHint);
    return null;
  }
  if (!context.mounted) return null;
  if (pc.canvasDraft('inpaint') != draft || !pc.connected) {
    AppToast.warning(context, l.localImage_offline);
    return null;
  }
  if (action == _Action.ask) {
    return '${l.studio_reviewOnly}\n${l.studio_local}: $instruction';
  }
  if (action == _Action.render) {
    if (result.hasOutpaintChanges ||
        result.focusOutpaint != null ||
        result.hasSourceImageChanges ||
        result.outputWidth != image.width ||
        result.outputHeight != image.height) {
      AppToast.warning(context, l.studio_originalSize);
      return null;
    }
    if (pc.busy || pc.hasJob) {
      AppToast.warning(context, l.localImageUnsupportedOperation);
      return null;
    }
    await pc.renderInpaint(
      draft,
      image,
      mask,
      strict,
      work.record,
      instruction.isEmpty ? work.draft.fields.first : instruction,
    );
  } else {
    final workflow = ref.read(imageWorkflowControllerProvider.notifier);
    workflow.replaceSourceImage(image.bytes);
    ImageWorkflowLauncher.applyInpaintEditorResult(workflow, result, mask);
    draft.strictMask = strict;
  }
  return null;
}

class _Actions extends ConsumerStatefulWidget {
  const _Actions({
    required this.export,
    required this.onApply,
    required this.terms,
  });
  final Map<String, String> terms;
  final VoidCallback? export;
  final void Function(_Action, String, bool) onApply;
  @override
  ConsumerState<_Actions> createState() => _ActionsState();
}

class _ActionsState extends ConsumerState<_Actions> {
  final input = TextEditingController();
  bool strict = true;
  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  void finish(_Action action) {
    widget.onApply(action, input.text.trim(), strict);
    widget.export!();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 6, 14, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (MediaQuery.viewInsetsOf(context).bottom == 0) ...[
            SegmentedButton<bool>(
              style: SegmentedButton.styleFrom(
                selectedBackgroundColor: const Color(0xff604629),
                selectedForegroundColor: const Color(0xffffda97),
                foregroundColor: const Color(0xfff8eede),
              ),
              segments: [
                ButtonSegment(value: true, label: Text(l.studio_strict)),
                ButtonSegment(value: false, label: Text(l.studio_blend)),
              ],
              selected: {strict},
              onSelectionChanged: (s) => setState(() => strict = s.single),
            ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: StudioTranslations(
                labels: widget.terms.values,
                child: Row(
                  children: [
                    IconButton(
                      tooltip: l.nav_dictionary,
                      icon: const Icon(Icons.library_books_outlined),
                      onPressed: () async {
                        final entry = await searchStudioLibrary(context, ref);
                        if (mounted && entry != null) input.text = entry;
                      },
                    ),
                    for (final item in widget.terms.entries)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ActionChip(
                          shape: const StadiumBorder(),
                          label: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 200),
                            child: StudioTagLabel(
                              item.key,
                              label: item.value,
                              compact: true,
                            ),
                          ),
                          onPressed: () => input.text = item.key,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
          TextField(
            controller: input,
            maxLines: 2,
            minLines: 1,
            decoration: InputDecoration(
              hintText: l.studio_instruction,
              prefixIcon: const Icon(Icons.edit_outlined),
              suffixIcon: IconButton(
                tooltip: l.studio_ask,
                onPressed: widget.export == null
                    ? null
                    : () => finish(_Action.ask),
                icon: const Icon(Icons.auto_awesome, color: Color(0xffffd58e)),
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(15),
              ),
            ),
          ),
          const SizedBox(height: 10),
          StudioButton(
            onPressed: widget.export == null
                ? null
                : () => finish(_Action.render),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.auto_fix_high_rounded),
                const SizedBox(width: 8),
                Flexible(child: Text(l.studio_action)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
