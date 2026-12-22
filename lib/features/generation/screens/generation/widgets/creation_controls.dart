import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../../shared/adaptive/adaptive_form_footer.dart';
import '../../../../../shared/adaptive/adaptive_presenter.dart';
import '../../../../../shared/adaptive/content_sized_adaptive_form.dart';
import '../../../../../shared/themes/core/input_surface_style.dart';
import '../../../../../shared/themes/core/layered_surface_style.dart';
import '../../../../../shared/themes/creation_theme.dart';
import '../../../../../shared/utils/localization_extension.dart';
import '../../../../../shared/widgets/common/themed_slider.dart';
import '../../../../../shared/widgets/common/horizontal_action_strip.dart';
import '../../../data/models/image/image_params.dart';
import '../../../providers/generation/creation_parameters.dart';
import '../../../providers/generation/image_workflow_controller.dart';
import '../../../providers/generation/local_generation_controller.dart';
import '../../../providers/generation/preview_selection_provider.dart';
import '../../../providers/image_generation_provider.dart';

import 'creation_action_row.dart';
import 'parameter_menu.dart';

part 'creation_precision.dart';

Future<CreationParameters?> editPrecision(
  BuildContext context,
  CreationParameters parameters, {
  int? previousSeed,
  bool customSize = false,
  bool side = false,
}) {
  if (side) {
    final theme = CreationTheme.of(context);
    return showGeneralDialog<CreationParameters>(
      context: context,
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      transitionDuration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 240),
      pageBuilder: (routeContext, _, _) => Theme(
        data: theme,
        child: Align(
          alignment: Alignment.centerLeft,
          child: Drawer(
            width: precisionPanelWidth(routeContext),
            child: PrecisionPanel(
              parameters: parameters,
              previousSeed: previousSeed,
              customSize: customSize,
              close: () => Navigator.pop(routeContext),
              confirm: (value) => Navigator.pop(routeContext, value),
            ),
          ),
        ),
      ),
      transitionBuilder: (context, animation, _, child) => SlideTransition(
        position: Tween(
          begin: const Offset(-1, 0),
          end: Offset.zero,
        ).chain(CurveTween(curve: Curves.easeOutCubic)).animate(animation),
        transformHitTests: false,
        child: child,
      ),
    );
  }
  return AdaptivePresenter.showPanel<CreationParameters>(
    context: context,
    showHeader: false,
    dialogWidth: 480,
    builder: (context, scroll) => Theme(
      data: CreationTheme.of(context),
      child: AdaptivePanelHeaderScope(
        header: Builder(
          builder: (context) => ColoredBox(
            color: Theme.of(context).colorScheme.surface,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(start: 20, end: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      context.l10n.creation_precision,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  const CloseButton(),
                ],
              ),
            ),
          ),
        ),
        child: _Precision(
          key: const ValueKey('creation-precision-dialog'),
          parameters: parameters,
          previousSeed: previousSeed,
          customSize: customSize,
          scrollController: scroll,
          onConfirm: (value) => Navigator.pop(context, value),
        ),
      ),
    ),
  );
}

double precisionPanelWidth(BuildContext context) =>
    (MediaQuery.sizeOf(context).width * .9).clamp(0.0, 520.0).toDouble();

double precisionDrawerDragWidth(BuildContext context) =>
    MediaQuery.systemGestureInsetsOf(context).left + 20;

class PrecisionPanel extends StatelessWidget {
  const PrecisionPanel({
    super.key,
    required this.parameters,
    required this.close,
    required this.confirm,
    this.previousSeed,
    this.customSize = false,
  });

  final CreationParameters? parameters;
  final VoidCallback close;
  final ValueChanged<CreationParameters> confirm;
  final int? previousSeed;
  final bool customSize;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = context.l10n;
    final p = parameters?.hasPrecisionFields == true ? parameters : null;
    final header = ColoredBox(
      color: DrawerTheme.of(context).backgroundColor ?? theme.colorScheme.surface,
      child: ListTile(
        contentPadding: const EdgeInsetsDirectional.only(start: 8, end: 16),
        leading: BackButton(onPressed: close),
        title: Text(l.creation_precision, style: theme.textTheme.titleLarge),
      ),
    );
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: p == null
            ? ListView(
                children: [
                  header,
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                    child: Text(l.localImageUnsupportedOperation),
                  ),
                ],
              )
            : AdaptivePanelHeaderScope(
                header: header,
                child: _Precision(
                  key: const ValueKey('creation-precision-dialog'),
                  parameters: p,
                  previousSeed: previousSeed,
                  customSize: customSize,
                  onConfirm: confirm,
                  onCancel: close,
                ),
              ),
      ),
    );
  }
}

class CreationInput extends StatelessWidget {
  const CreationInput({
    super.key,
    required this.controller,
    required this.hint,
    required this.send,
    this.openAssistant,
    this.singleLinePreview = false,
  });
  final bool singleLinePreview;
  final TextEditingController controller;
  final String hint;
  final VoidCallback send;
  final VoidCallback? openAssistant;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SizedBox(
      key: const ValueKey('studio-instruction'),
      child: TextField(
        controller: controller,
        minLines: 1,
        maxLines: singleLinePreview ? 1 : 3,
        keyboardType: TextInputType.multiline,
        textInputAction: TextInputAction.done,
        decoration: InputDecoration(
          filled: true,
          fillColor: inputSurfaceFillColor(colors),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: BorderSide.none,
          ),
          contentPadding: EdgeInsets.symmetric(
            vertical: MediaQuery.sizeOf(context).height < 420 ? 4 : 12,
            horizontal: 13,
          ),
          hintText: hint,
          hintMaxLines: 1,
          hintStyle: TextStyle(fontSize: 14, color: colors.onSurfaceVariant),
          isDense: true,
          prefixIcon: openAssistant == null
              ? null
              : IconButton(
                  tooltip: context.l10n.studio_assistant,
                  onPressed: openAssistant,
                  icon: const Icon(Icons.auto_awesome_outlined, size: 18),
                ),
          suffixIcon: IconButton(
            key: const ValueKey('creation-send'),
            tooltip: context.l10n.agentChat_send,
            onPressed: send,
            icon: Icon(Icons.north_east, color: colors.onSurface, size: 19),
          ),
        ),
      ),
    );
  }
}

enum _CanvasControl { strip, action, precision }

class CanvasParameters extends ConsumerWidget {
  const CanvasParameters({
    super.key,
    this.reference,
    this.onEditPrompt,
    required this.openPrecision,
  }) : action = null,
       busy = false,
       closePrecision = null,
       _control = _CanvasControl.strip;
  const CanvasParameters.action({
    super.key,
    required this.action,
    required this.busy,
  }) : openPrecision = null,
       closePrecision = null,
       reference = null,
       onEditPrompt = null,
       _control = _CanvasControl.action;
  const CanvasParameters.precision({super.key, required this.closePrecision})
    : openPrecision = null,
      busy = false,
      action = null,
      reference = null,
      onEditPrompt = null,
      _control = _CanvasControl.precision;
  final _CanvasControl _control;
  final Widget? action;
  final bool busy;
  final Widget? reference;
  final VoidCallback? onEditPrompt;
  final VoidCallback? openPrecision;
  final VoidCallback? closePrecision;

  static CreationParameters? availableParameters(
    LocalGenerationController computer,
    ImageWorkflowState workflow,
    ImageParams params,
  ) {
    if (workflow.isUpscale ||
        workflow.isEnhance ||
        computer.usesComputer &&
            (!computer.connected || computer.phase == LocalPhase.offline)) {
      return null;
    }
    return computer.canvasParameters(workflow, params);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pc = ref.watch(localGenerationProvider);
    final workflow = ref.watch(imageWorkflowControllerProvider);
    final p = ref.watch(generationParamsNotifierProvider);
    ref.watch(imagesPerRequestProvider);
    final operation = pc.canvasOperation(workflow, p);
    final draft = pc.usesComputer ? pc.canvasDraft(operation) : null;
    final parameters = availableParameters(pc, workflow, p);
    final images = ref.watch(
      imageGenerationNotifierProvider.select((v) => v.panelImages),
    );
    final image =
        images.findImageById(ref.watch(generationPreviewSelectionProvider)) ??
        images.displayImages.firstOrNull;
    void change(CreationParameters next) {
      if (!context.mounted || pc.usesComputer != (draft != null)) return;
      if (draft != null && pc.canvasDraft(operation) != draft) return;
      if (ref.read(generationParamsNotifierProvider) != p ||
          ref.read(imageWorkflowControllerProvider) != workflow) {
        return;
      }
      final current = pc.canvasParameters(workflow, p);
      if (parameters == null ||
          current == null ||
          current.mode != parameters.mode ||
          current.fixedSize != parameters.fixedSize ||
          !mapEquals(current.values, parameters.values) ||
          !setEquals(current.locks, parameters.locks)) {
        return;
      }
      pc.applyParameters(draft, next);
    }

    final previousSeed = image?.computerReceipt?.seed ?? image?.metadata?.seed;
    switch (_control) {
      case _CanvasControl.action:
        return CreationActionRow(
          parameters: parameters,
          onChanged: change,
          busy: busy,
          child: action!,
        );
      case _CanvasControl.precision:
        return PrecisionPanel(
          // 切换工作流后重新载入参数，不沿用上次打开的表单。
          key: ValueKey((operation, draft)),
          parameters: parameters,
          previousSeed: previousSeed,
          close: closePrecision!,
          confirm: (value) {
            change(value);
            closePrecision!();
          },
        );
      case _CanvasControl.strip:
        return CreationControls(
          parameters: parameters,
          canvas: onEditPrompt != null,
          prompt: onEditPrompt == null
              ? null
              : CreationPromptShortcut(
                  key: const ValueKey('generation-collapsed-prompt-launcher'),
                  onPressed: onEditPrompt,
                ),
          openPrecision: parameters == null ? null : openPrecision,
          reference: reference,
          previousSeed: previousSeed,
          sourceSize: (workflow.sourceImageWidth, workflow.sourceImageHeight),
          onChanged: change,
        );
    }
  }
}

class CreationPromptShortcut extends StatelessWidget {
  const CreationPromptShortcut({super.key, required this.onPressed});

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => ParameterAction(
    open: onPressed,
    child: ParameterButton(
      toggle: onPressed,
      label: context.l10n.promptToken_prompt,
      icon: const Icon(Icons.sell_outlined, size: 19),
      indicator: null,
      emphasized: true,
    ),
  );
}

class CreationControls extends StatelessWidget {
  const CreationControls({
    super.key,
    required this.parameters,
    required this.onChanged,
    this.previousSeed,
    this.canvas = false,
    this.sourceSize,
    this.prompt,
    this.reference,
    this.openPrecision,
  });
  final CreationParameters? parameters;
  final bool canvas;
  final ValueChanged<CreationParameters> onChanged;
  final int? previousSeed;
  final (int?, int?)? sourceSize;
  final Widget? prompt;
  final Widget? reference;
  final VoidCallback? openPrecision;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final p = parameters;
    final modePlaceholder = ParameterButton(
      key: const ValueKey('creation-mode'),
      toggle: null,
      label: l.generation_modelMode,
      icon: const Icon(Icons.diamond_outlined, size: 20),
      indicator: null,
    );
    final ratioPlaceholder = ParameterButton(
      key: const ValueKey('creation-ratio'),
      toggle: null,
      label: l.creation_ratioShort,
      icon: const Icon(Icons.aspect_ratio_rounded, size: 20),
      indicator: null,
    );
    Widget precisionShortcut(VoidCallback? onPressed) => CreationShortcut(
      key: const ValueKey('creation-precision'),
      onPressed: onPressed,
      label: l.creation_precision,
      icon: const Icon(Icons.tune, size: 20),
    );
    if (p == null) {
      return _ParameterStrip(
        canvas: canvas,
        children: [
          ?prompt,
          modePlaceholder,
          ratioPlaceholder,
          ?reference,
          precisionShortcut(null),
        ],
      );
    }
    final width = p.fixedSize ? sourceSize?.$1 ?? p.width : p.width;
    final height = p.fixedSize ? sourceSize?.$2 ?? p.height : p.height;
    final originalRatio = p.fixedSize
        ? CreationParameters.aspectRatio(width, height)
        : null;
    final label = width != null && height != null
        ? '$width×$height'
        : l.editor_original;
    Future<void> precision({bool customSize = false}) async {
      final result = await editPrecision(
        context,
        p,
        previousSeed: previousSeed,
        customSize: customSize,
        side: canvas,
      );
      if (result != null && context.mounted) onChanged(result);
    }

    final modes = {
      'fast': (l.creation_quick, Icons.bolt_rounded, l.creation_fast),
      'daily': (l.creation_normal, Icons.diamond_outlined, l.creation_daily),
      'fine': (l.creation_fineShort, Icons.auto_awesome, l.creation_fine),
    };
    final count = p.values['batch_size'];
    final counts = [
      for (final n in [1, 2, 3, 4])
        if (p.valid('batch_size', n)) n,
    ];
    return _ParameterStrip(
      canvas: canvas,
      // 工作流更换可见项后从首个参数开始，避免保留上次选图时的半个按钮。
      key: ValueKey((
        p.fixedSize,
        p.mode != null,
        count != null,
        prompt != null,
      )),
      children: [
        ?prompt,
        if (p.mode case final String mode)
          ParameterChoice<String>(
            key: const ValueKey('creation-mode'),
            value: mode,
            width: 156,
            tooltip: modes[mode]!.$3,
            icon: Icon(modes[mode]!.$2, size: 20),
            label: modes[mode]!.$1,
            adjusted: p.adjusted,
            options: {
              for (final id in modes.keys)
                if (p.modes.containsKey(id)) id: modes[id]!.$1,
            },
            optionIcon: (id) => Icon(modes[id]!.$2),
            locked: p.locks.contains('mode'),
            onLongPress: () => onChanged(p.toggle('mode')),
            changed: (id) => onChanged(p.change(const {}, tier: id)),
          )
        else if (canvas)
          modePlaceholder,
        if (p.fixedSize && originalRatio != null)
          ParameterChoice<String>(
            key: const ValueKey('creation-ratio'),
            value: originalRatio,
            label: originalRatio,
            width: 292,
            tooltip: l.creation_ratio,
            infoOnly: true,
            icon: _AspectIcon(width!, height!),
            options: {
              originalRatio: MediaQuery.textScalerOf(context).scale(16) > 24
                  ? '${l.editor_original} · $originalRatio\n$label'
                  : '${l.editor_original} · $originalRatio · $label',
            },
            changed: (_) {},
          )
        else if (!p.fixedSize && p.ratio != null)
          _AspectMenu(
            key: const ValueKey('creation-ratio'),
            parameters: p,
            change: onChanged,
            custom: () => precision(customSize: true),
          )
        else if (canvas)
          ratioPlaceholder,
        if (!canvas && count is int && counts.isNotEmpty)
          ParameterChoice<int>(
            key: const ValueKey('creation-count'),
            value: count,
            width: 108,
            tooltip: l.statistics_totalImages,
            icon: const Icon(Icons.filter_none_rounded, size: 18),
            options: {
              for (final n in {...counts, count}) n: '×$n',
            },
            locked: p.locks.contains('batch_size'),
            onLongPress: () => onChanged(p.toggle('batch_size')),
            changed: (n) => onChanged(p.change({'batch_size': n})),
          ),
        ?reference,
        precisionShortcut(p.hasPrecisionFields ? openPrecision ?? precision : null),
      ],
    );
  }
}

class _ParameterStrip extends StatelessWidget {
  const _ParameterStrip({
    super.key,
    required this.children,
    this.canvas = false,
  });
  final bool canvas;

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final width = bounds.maxWidth;
      final fit =
          width >= parameterExtent(context) * children.length &&
          MediaQuery.textScalerOf(context).scale(12) <= 12;
      final row = Row(
        children: [for (final item in children) Expanded(child: item)],
      );
      final content = fit
          ? SizedBox(width: width, child: row)
          : ConstrainedBox(
              constraints: BoxConstraints(minWidth: width),
              child: _ParameterColumns(canvas: canvas, child: row),
            );
      const key = ValueKey('creation-parameters');
      if (canvas) {
        return HorizontalActionStrip(
          scrollKey: key,
          showPosition: true,
          child: content,
        );
      }
      return SingleChildScrollView(
        key: key,
        scrollDirection: Axis.horizontal,
        child: content,
      );
    },
  );
}

/// 用最长一项的实测宽度确定首屏列数，避免滚动条两端显示半截画幅。
class _ParameterColumns extends SingleChildRenderObjectWidget {
  const _ParameterColumns({required this.canvas, required Row child})
    : super(child: child);
  final bool canvas;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderParameterColumns(canvas);
}

class _RenderParameterColumns extends RenderProxyBox {
  _RenderParameterColumns(this.canvas);
  final bool canvas;
  BoxConstraints _rowConstraints(BoxConstraints bounds) {
    final row = child! as RenderFlex;
    final count = row.childCount;
    final viewport = bounds.minWidth;
    final widest = row.getMaxIntrinsicWidth(bounds.maxHeight) / count;
    // 极长的原图比例与相邻操作同屏，超宽的单个标签由自身适配。
    final visible = (viewport / widest).floor().clamp(
      count == 1 ? 1 : 2,
      count,
    );
    final slots = canvas && visible < count ? visible + .22 : visible;
    return bounds.tighten(width: viewport * count / slots);
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      child!.getDryLayout(_rowConstraints(constraints));

  @override
  void performLayout() {
    child!.layout(_rowConstraints(constraints), parentUsesSize: true);
    size = child!.size;
  }
}

class CreationShortcut extends StatelessWidget {
  const CreationShortcut({
    super.key,
    required this.label,
    required this.icon,
    this.shortLabel,
    this.onPressed,
  });
  final String label;
  final String? shortLabel;
  final Widget icon;
  final VoidCallback? onPressed;
  @override
  Widget build(BuildContext context) => ParameterAction(
    open: onPressed,
    child: ParameterButton(
      tooltip: label,
      toggle: onPressed,
      label: shortLabel ?? label,
      indicator: null,
      icon: icon,
    ),
  );
}

class _AspectIcon extends StatelessWidget {
  const _AspectIcon(this.width, this.height, {this.side = 17});

  final int width;
  final int height;
  final double side;

  @override
  Widget build(BuildContext context) => Container(
    width: width >= height ? side : side * width / height,
    height: height >= width ? side : side * height / width,
    decoration: BoxDecoration(
      border: Border.all(color: IconTheme.of(context).color!, width: 1.3),
      borderRadius: BorderRadius.circular(2),
    ),
  );
}

class _AspectMenu extends StatelessWidget {
  const _AspectMenu({
    super.key,
    required this.parameters,
    required this.change,
    required this.custom,
  });

  final CreationParameters parameters;
  final ValueChanged<CreationParameters> change;
  final VoidCallback custom;

  Widget _option(
    BuildContext context,
    String ratio,
    Pixels size,
    VoidCallback? onTap,
  ) {
    final colors = CreationTheme.of(context).colorScheme;
    final selected = ratio == parameters.ratio;
    final (w, h) = size;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      minVerticalPadding: 7,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: selected
            ? BorderSide(
                color: colors.primary,
                strokeAlign: BorderSide.strokeAlignOutside,
              )
            : BorderSide.none,
      ),
      selected: selected,
      selectedTileColor: colors.surfaceContainerHighest,
      selectedColor: colors.onSurface,
      enabled: onTap != null,
      title: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: 24,
            child: Stack(
              children: [
                Center(child: _AspectIcon(w, h, side: 21)),
                if (selected)
                  PositionedDirectional(
                    end: 3,
                    top: 0,
                    child: Icon(Icons.check, size: 15, color: colors.primary),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 3),
          Text.rich(
            TextSpan(
              text: '$ratio ',
              children: [
                TextSpan(
                  text: '\n$w×$h',
                  style: const TextStyle(
                    fontSize: 12,
                    letterSpacing: 0,
                    fontWeight: FontWeight.normal,
                  ),
                ),
              ],
            ),
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          ),
        ],
      ),
      onTap: onTap,
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = parameters;
    final sizes = p.sizes;
    final current = p.ratio!;
    final locked = p.locks.contains('ratio');
    final choices = {
      for (final key in ['1:1', '3:4', '9:16', '16:9'])
        if (sizes.containsKey(key)) key: sizes[key]!,
      ...sizes,
      current: (p.width!, p.height!),
    };
    final l = context.l10n;
    return ParameterMenu(
      width: 340,
      button: (toggle) => ParameterButton(
        label: current,
        icon: _AspectIcon(p.width!, p.height!),
        tooltip: l.creation_ratio,
        toggle: toggle,
        locked: locked,
        onLongPress: () => change(p.toggle('ratio')),
      ),
      content: (close) => Padding(
        padding: const EdgeInsets.all(6),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
            final columns = (constraints.maxWidth / (72 * scale)).floor().clamp(
              1,
              4,
            );
            final cellWidth =
                (constraints.maxWidth - 4 * (columns - 1)) / columns;
            return Wrap(
              spacing: 4,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final MapEntry(key: ratio, value: size) in choices.entries)
                  SizedBox(
                    width: cellWidth,
                    child: _option(
                      context,
                      ratio,
                      size,
                      locked && ratio != current
                          ? null
                          : () {
                              close();
                              if (ratio != current) {
                                change(p.change(const {}, aspect: ratio));
                              }
                            },
                    ),
                  ),
                if (!locked)
                  TextButton.icon(
                    onPressed: () {
                      close();
                      custom();
                    },
                    iconAlignment: IconAlignment.end,
                    icon: const Icon(Icons.chevron_right, size: 18),
                    label: Text(l.creation_customSize),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class CreationStrength extends StatelessWidget {
  const CreationStrength({
    super.key,
    required this.parameters,
    required this.id,
    required this.changed,
  });
  final CreationParameters parameters;
  final String id;
  final ValueChanged<CreationParameters> changed;
  @override
  Widget build(BuildContext context) {
    final f = parameters.fields[id]!;
    final value = (parameters.values[id] as num).toDouble();
    final lower = (f['min'] as num?)?.toDouble() ?? 0;
    final upper = (f['max'] as num?)?.toDouble() ?? 1;
    final step = (f['step'] as num?)?.toDouble() ?? 0.01;
    final locked = parameters.locks.contains(id);
    final l = context.l10n;
    final colors = CreationTheme.of(context).colorScheme;
    final label =
        f['name'] as String? ??
        (id == 'noise' ? l.img2img_noise : l.img2img_inpaintStrength);
    String format(double number) => number.toStringAsFixed(2);
    return Row(
      children: [
        Flexible(
          child: TextButton(
            onLongPress: () => changed(parameters.toggle(id)),
            onPressed: null,
            child: Text(
              '$label ${format(value)}',
              style: TextStyle(color: colors.onSurface, fontSize: 12),
            ),
          ),
        ),
        if (locked) Icon(Icons.lock, size: 14, color: colors.primary),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: colors.onSurfaceVariant,
              thumbColor: colors.onSurface,
            ),
            child: NamedSlider(
              label: label,
              valueText: format,
              value: value,
              min: lower,
              max: upper,
              divisions: ((upper - lower) / step).round().clamp(1, 1000),
              onChanged: locked
                  ? null
                  : (v) {
                      final next = double.parse(v.toStringAsFixed(6));
                      if (parameters.valid(id, next)) {
                        changed(parameters.change({id: next}));
                      }
                    },
            ),
          ),
        ),
      ],
    );
  }
}
