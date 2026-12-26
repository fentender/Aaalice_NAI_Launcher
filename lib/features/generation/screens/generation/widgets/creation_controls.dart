import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../../design_system/layouts/adaptive_form_footer.dart';
import '../../../../../design_system/layouts/adaptive_presenter.dart';
import '../../../../../design_system/layouts/content_sized_adaptive_form.dart';
import '../../../../../design_system/components/compact_icon_button.dart';
import '../../../../../design_system/components/themed_button.dart';
import '../../../../../design_system/theme/core/input_surface_style.dart';
import '../../../../../design_system/theme/core/layered_surface_style.dart';
import '../../../../../shared/utils/localization_extension.dart';
import '../../../../../design_system/components/themed_slider.dart';
import '../../../../../design_system/components/horizontal_action_strip.dart';
import '../../../data/models/image/image_params.dart';
import '../../../../creation/domain/creation_parameters.dart';
import '../../../../creation/application/image_workflow_controller.dart';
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
    return showGeneralDialog<CreationParameters>(
      context: context,
      useRootNavigator: false,
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      transitionDuration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 240),
      pageBuilder: (routeContext, _, _) => Align(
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
    useRootNavigator: false,
    title: context.l10n.creation_precision,
    headerScrollsWithContent: true,
    dialogWidth: 480,
    builder: (context, scroll) => _Precision(
      key: const ValueKey('creation-precision-dialog'),
      parameters: parameters,
      previousSeed: previousSeed,
      customSize: customSize,
      scrollController: scroll,
      onConfirm: (value) => Navigator.pop(context, value),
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
      color:
          DrawerTheme.of(context).backgroundColor ?? theme.colorScheme.surface,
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
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 8,
                    ),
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

enum _CanvasControl { strip, shortcuts, action, precision }

class CanvasParameters extends ConsumerWidget {
  const CanvasParameters({super.key, required this.openPrecision})
    : action = null,
      busy = false,
      closePrecision = null,
      shortcuts = const [],
      _control = _CanvasControl.strip;
  const CanvasParameters.shortcuts({
    super.key,
    required this.shortcuts,
    required this.busy,
  }) : action = null,
       openPrecision = null,
       closePrecision = null,
       _control = _CanvasControl.shortcuts;
  const CanvasParameters.action({
    super.key,
    required this.action,
    required this.busy,
  }) : openPrecision = null,
       closePrecision = null,
       shortcuts = const [],
       _control = _CanvasControl.action;
  const CanvasParameters.precision({super.key, required this.closePrecision})
    : openPrecision = null,
      busy = false,
      action = null,
      shortcuts = const [],
      _control = _CanvasControl.precision;
  final _CanvasControl _control;
  final Widget? action;
  final bool busy;
  final VoidCallback? openPrecision;
  final VoidCallback? closePrecision;
  final List<Widget> shortcuts;

  static CreationParameters? availableParameters(
    LocalGenerationController computer,
    ImageWorkflowState workflow,
    ImageParams params,
  ) {
    if (workflow.isUpscale ||
        workflow.isEnhance ||
        !computer.connected ||
        computer.phase == LocalPhase.offline) {
      return null;
    }
    return computer.canvas.canvasParameters(workflow, params);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pc = ref.watch(localGenerationProvider);
    final workflow = ref.watch(imageWorkflowControllerProvider);
    final p = ref.watch(generationParamsNotifierProvider);
    final operation = pc.canvas.canvasOperation(workflow, p);
    final draft = pc.canvas.canvasDraft(operation);
    final parameters = availableParameters(pc, workflow, p);
    final images = ref.watch(
      imageGenerationNotifierProvider.select((v) => v.panelImages),
    );
    final image =
        images.findImageById(ref.watch(generationPreviewSelectionProvider)) ??
        images.displayImages.firstOrNull;
    void change(CreationParameters next) {
      if (!context.mounted ||
          draft == null ||
          pc.canvas.canvasDraft(operation) != draft) {
        return;
      }
      if (ref.read(generationParamsNotifierProvider) != p ||
          ref.read(imageWorkflowControllerProvider) != workflow) {
        return;
      }
      final current = pc.canvas.canvasParameters(workflow, p);
      if (parameters == null ||
          current == null ||
          current.mode != parameters.mode ||
          current.fixedSize != parameters.fixedSize ||
          !mapEquals(current.values, parameters.values) ||
          !setEquals(current.locks, parameters.locks)) {
        return;
      }
      pc.canvas.applyParameters(draft, next);
    }

    final previousSeed = image?.computerReceipt?.seed ?? image?.metadata?.seed;
    switch (_control) {
      case _CanvasControl.action:
        return CreationActionRow(
          parameters: parameters,
          requestedCount: pc.canvas.requestedCount(draft),
          onCount: draft == null
              ? null
              : (value) => pc.canvas.setRequestedCount(draft, value),
          onChanged: change,
          busy: busy,
          quality: _QualityChoice(
            parameters: parameters,
            onChanged: busy ? null : change,
          ),
          child: action!,
        );
      case _CanvasControl.shortcuts:
        return Row(
          children: [
            for (final shortcut in shortcuts) Expanded(child: shortcut),
            Expanded(
              child: _RatioChoice(
                parameters: parameters,
                sourceSize: (
                  workflow.sourceImageWidth,
                  workflow.sourceImageHeight,
                ),
                previousSeed: previousSeed,
                canvas: true,
                onChanged: busy ? null : change,
              ),
            ),
          ],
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
          openPrecision: parameters == null ? null : openPrecision,
          previousSeed: previousSeed,
          requestedCount: pc.canvas.requestedCount(draft),
          onCount: draft == null
              ? null
              : (value) => pc.canvas.setRequestedCount(draft, value),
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

class _QualityChoice extends StatelessWidget {
  const _QualityChoice({required this.parameters, required this.onChanged});

  final CreationParameters? parameters;
  final ValueChanged<CreationParameters>? onChanged;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final options = {
      'fast': (l.creation_quick, Icons.bolt_rounded, l.creation_fast),
      'daily': (l.creation_normal, Icons.diamond_outlined, l.creation_daily),
      'fine': (l.creation_fineShort, Icons.auto_awesome, l.creation_fine),
    };
    final p = parameters;
    final mode = p?.displayedMode;
    final selected = options[mode];
    final change = onChanged;
    if (p == null || mode == null || selected == null || change == null) {
      return ParameterButton(
        key: const ValueKey('creation-mode'),
        toggle: null,
        label: selected?.$1 ?? l.generation_modelMode,
        icon: Icon(selected?.$2 ?? Icons.diamond_outlined, size: 20),
        indicator: null,
        locked: p?.locks.contains('mode') ?? false,
      );
    }
    return ParameterChoice<String>(
      key: const ValueKey('creation-mode'),
      value: mode,
      width: 156,
      tooltip: selected.$3,
      icon: Icon(selected.$2, size: 20),
      label: selected.$1,
      adjusted: p.adjusted,
      options: {
        for (final id in options.keys)
          if (p.modes.containsKey(id)) id: options[id]!.$1,
      },
      optionIcon: (id) => Icon(options[id]!.$2),
      locked: p.locks.contains('mode'),
      onLongPress: () => change(p.toggle('mode')),
      changed: (id) => change(p.change(const {}, tier: id)),
    );
  }
}

class _RatioChoice extends StatelessWidget {
  const _RatioChoice({
    required this.parameters,
    required this.sourceSize,
    required this.previousSeed,
    required this.canvas,
    required this.onChanged,
  });

  final CreationParameters? parameters;
  final (int?, int?)? sourceSize;
  final int? previousSeed;
  final bool canvas;
  final ValueChanged<CreationParameters>? onChanged;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final p = parameters;
    final width = p?.fixedSize == true ? sourceSize?.$1 ?? p?.width : p?.width;
    final height = p?.fixedSize == true
        ? sourceSize?.$2 ?? p?.height
        : p?.height;
    final ratio = p?.fixedSize == true
        ? CreationParameters.aspectRatio(width, height)
        : p?.ratio;
    final change = onChanged;
    if (p == null ||
        ratio == null ||
        width == null ||
        height == null ||
        (!p.fixedSize && !p.showsResolution) ||
        change == null) {
      return ParameterButton(
        key: const ValueKey('creation-ratio'),
        toggle: null,
        label: change == null
            ? ratio ?? l.creation_ratioShort
            : l.creation_ratioShort,
        icon: const Icon(Icons.aspect_ratio_rounded, size: 20),
        indicator: null,
      );
    }
    if (p.fixedSize) {
      final separator = MediaQuery.textScalerOf(context).scale(16) > 24
          ? '\n'
          : ' · ';
      return ParameterChoice<String>(
        key: const ValueKey('creation-ratio'),
        value: ratio,
        label: ratio,
        width: 292,
        tooltip: l.creation_ratio,
        infoOnly: true,
        icon: _AspectIcon(width, height),
        options: {
          ratio: '${l.editor_original} · $ratio$separator$width×$height',
        },
        changed: (_) {},
      );
    }
    return _AspectMenu(
      key: const ValueKey('creation-ratio'),
      parameters: p,
      change: change,
      custom: () async {
        final result = await editPrecision(
          context,
          p,
          previousSeed: previousSeed,
          customSize: true,
          side: canvas,
        );
        if (result != null && context.mounted) change(result);
      },
    );
  }
}

class CreationControls extends StatelessWidget {
  const CreationControls({
    super.key,
    required this.parameters,
    required this.onChanged,
    this.previousSeed,
    this.canvas = false,
    this.requestedCount,
    this.onCount,
    this.sourceSize,
    this.prompt,
    this.reference,
    this.openPrecision,
  });
  final int? requestedCount;
  final ValueChanged<int?>? onCount;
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
    final modeChoice = _QualityChoice(parameters: p, onChanged: onChanged);
    final ratioChoice = _RatioChoice(
      parameters: p,
      sourceSize: sourceSize,
      previousSeed: previousSeed,
      canvas: canvas,
      onChanged: onChanged,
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
          modeChoice,
          ratioChoice,
          ?reference,
          precisionShortcut(null),
        ],
      );
    }
    Future<void> precision() async {
      final result = await editPrecision(
        context,
        p,
        previousSeed: previousSeed,
        side: canvas,
      );
      if (result != null && context.mounted) onChanged(result);
    }

    final count =
        requestedCount ??
        p.values['batch_size'] ??
        (onCount == null ? null : 1);
    final mode = p.displayedMode;
    final counts = [
      for (var n = 1; n <= (onCount == null ? 4 : 50); n++)
        if (onCount != null || p.valid('batch_size', n)) n,
    ];
    return _ParameterStrip(
      canvas: canvas,
      // 工作流更换可见项后从首个参数开始，避免保留上次选图时的半个按钮。
      key: ValueKey((p.fixedSize, mode != null, count != null, prompt != null)),
      children: [
        ?prompt,
        if (mode != null || canvas) modeChoice,
        if (p.fixedSize || (p.showsResolution && p.ratio != null) || canvas)
          ratioChoice,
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
            onLongPress:
                p.fields.containsKey('batch_size') && requestedCount == null
                ? () => onChanged(p.toggle('batch_size'))
                : null,
            changed: (n) {
              if (p.fields.containsKey('batch_size') &&
                  p.valid('batch_size', n)) {
                onCount?.call(null);
                onChanged(p.change({'batch_size': n}));
              } else {
                onCount?.call(n);
              }
            },
          ),
        ?reference,
        precisionShortcut(
          p.hasPrecisionFields ? openPrecision ?? precision : null,
        ),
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
    final colors = Theme.of(context).colorScheme;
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
    final colors = Theme.of(context).colorScheme;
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
