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
import '../../../providers/generation/creation_parameters.dart';
import '../../../providers/generation/image_workflow_controller.dart';
import '../../../providers/generation/local_generation_controller.dart';
import '../../../providers/generation/preview_selection_provider.dart';
import '../../../providers/image_generation_provider.dart';

import 'parameter_menu.dart';

part 'creation_precision.dart';

Future<CreationParameters?> editPrecision(
  BuildContext context,
  CreationParameters parameters, {
  int? previousSeed,
  bool customSize = false,
}) => AdaptivePresenter.showPanel<CreationParameters>(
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
      ),
    ),
  ),
);

class CreationInput extends StatelessWidget {
  const CreationInput({
    super.key,
    required this.controller,
    required this.hint,
    required this.send,
    this.singleLinePreview = false,
  });
  final bool singleLinePreview;
  final TextEditingController controller;
  final String hint;
  final VoidCallback send;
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
          suffixIcon: IconButton(
            key: const ValueKey('creation-send'),
            tooltip: context.l10n.agentChat_send,
            onPressed: send,
            icon: Icon(
              Icons.arrow_upward_rounded,
              color: colors.onSurface,
              size: 19,
            ),
          ),
        ),
      ),
    );
  }
}

enum _CanvasControl { strip, count, precision }

class CanvasParameters extends ConsumerWidget {
  const CanvasParameters({
    super.key,
    this.reference,
    this.onEditPrompt,
    this.splitControls = false,
  }) : menu = null,
       _control = _CanvasControl.strip;
  const CanvasParameters.count({super.key})
    : splitControls = true,
      menu = null,
      reference = null,
      onEditPrompt = null,
      _control = _CanvasControl.count;
  const CanvasParameters.settings(this.menu, {super.key})
    : splitControls = true,
      reference = null,
      onEditPrompt = null,
      _control = _CanvasControl.precision;
  final _CanvasControl _control;
  final bool splitControls;
  final Widget Function(Widget? precision)? menu;
  final Widget? reference;
  final VoidCallback? onEditPrompt;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pc = ref.watch(localGenerationProvider);
    final workflow = ref.watch(imageWorkflowControllerProvider);
    final p = ref.watch(generationParamsNotifierProvider);
    ref.watch(imagesPerRequestProvider);
    final operation = pc.canvasOperation(workflow, p);
    final draft = pc.usesComputer ? pc.canvasDraft(operation) : null;
    final prompt = onEditPrompt == null
        ? null
        : ParameterAction(
            key: const ValueKey('generation-collapsed-prompt-launcher'),
            open: onEditPrompt,
            child: ParameterButton(
              toggle: onEditPrompt,
              label: context.l10n.promptToken_prompt,
              icon: const Icon(Icons.sell_outlined, size: 19),
              indicator: null,
              emphasized: true,
            ),
          );
    final offline =
        splitControls &&
        pc.usesComputer &&
        workflow.mode == ImageWorkflowMode.base &&
        (!pc.connected || pc.phase == LocalPhase.offline);
    if (workflow.isUpscale ||
        workflow.isEnhance ||
        pc.usesComputer && draft?.model.canvas == null) {
      if (_control == _CanvasControl.precision) {
        return menu!(offline ? _precision(context, null) : null);
      }
      if (_control == _CanvasControl.count) {
        return offline
            ? _countButton(context.l10n.creation_countShort)
            : const SizedBox.shrink();
      }
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (pc.usesComputer &&
              draft == null &&
              pc.connected &&
              pc.phase != LocalPhase.offline &&
              pc.error == null)
            Text(context.l10n.localImageUnsupportedOperation),
          if (prompt != null || reference != null)
            _ParameterStrip(
              canvas: splitControls,
              children: [
                ?prompt,
                if (offline) ...[
                  ParameterButton(
                    key: const ValueKey('creation-mode'),
                    toggle: null,
                    label: context.l10n.generation_modelMode,
                    icon: const Icon(Icons.diamond_outlined, size: 20),
                    indicator: null,
                  ),
                  ParameterButton(
                    key: const ValueKey('creation-ratio'),
                    toggle: null,
                    label: context.l10n.creation_ratioShort,
                    icon: const Icon(Icons.aspect_ratio_rounded, size: 20),
                    indicator: null,
                  ),
                ],
                ?reference,
              ],
            ),
        ],
      );
    }
    final parameters = pc.canvasParameters(workflow, p)!;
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
      if (current == null ||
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
      case _CanvasControl.count:
        return _CanvasCount(parameters: parameters, change: change);
      case _CanvasControl.precision:
        return menu!(
          _precision(context, () async {
            final value = await editPrecision(
              context,
              parameters,
              previousSeed: previousSeed,
            );
            if (value != null) change(value);
          }),
        );
      case _CanvasControl.strip:
        return CreationControls(
          parameters: parameters,
          canvas: splitControls,
          prompt: prompt,
          reference: reference,
          previousSeed: previousSeed,
          sourceSize: (workflow.sourceImageWidth, workflow.sourceImageHeight),
          onChanged: change,
        );
    }
  }

  Widget _precision(BuildContext context, VoidCallback? open) => MenuItemButton(
    key: const ValueKey('creation-precision'),
    leadingIcon: const Icon(Icons.tune),
    onPressed: open,
    child: Text(context.l10n.creation_precision),
  );
}

Widget _countButton(
  String label, {
  VoidCallback? open,
  VoidCallback? lock,
  String? lockedLabel,
}) {
  final ink = const Color(0xff24170b).withValues(alpha: open == null ? .55 : 1);
  return InkWell(
    key: const ValueKey('creation-count'),
    onTap: open,
    onLongPress: lock,
    child: Container(
      height: 48,
      width: 92,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: const BoxDecoration(
        border: Border(right: BorderSide(color: Colors.black26)),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          children: [
            Text(
              label,
              style: TextStyle(color: ink, fontWeight: FontWeight.w600),
            ),
            Icon(
              lockedLabel != null ? Icons.lock_outline : Icons.expand_more,
              color: ink,
              size: 18,
              semanticLabel: lockedLabel,
            ),
          ],
        ),
      ),
    ),
  );
}

class _CanvasCount extends StatelessWidget {
  const _CanvasCount({required this.parameters, required this.change});
  final CreationParameters parameters;
  final ValueChanged<CreationParameters> change;

  @override
  Widget build(BuildContext context) {
    final count = parameters.values['batch_size'];
    if (count is! int) return const SizedBox.shrink();
    final options = [
      for (final n in {1, 2, 3, 4, count})
        if (parameters.valid('batch_size', n)) n,
    ];
    if (options.length < 2) return const SizedBox.shrink();
    final locked = parameters.locks.contains('batch_size');
    final l = context.l10n;
    return ParameterMenu(
      width: options.length * 72,
      button: (toggle) => _countButton(
        l.onlineGallery_imageCount(count),
        open: toggle,
        lock: () => change(parameters.toggle('batch_size')),
        lockedLabel: locked ? l.studio_locked : null,
      ),
      content: (close) => Row(
        children: [
          for (final n in options)
            Expanded(
              child: Semantics(
                selected: n == count,
                child: TextButton(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    minimumSize: const Size(48, 48),
                    backgroundColor: n == count
                        ? Theme.of(context).colorScheme.surfaceContainerHighest
                        : null,
                  ),
                  onPressed: () {
                    close();
                    if (n != count) {
                      change(parameters.change({'batch_size': n}));
                    }
                  },
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      children: [
                        Text(l.onlineGallery_imageCount(n)),
                        if (n == count)
                          Icon(
                            Icons.check,
                            size: 16,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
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
    this.sourceSize,
    this.prompt,
    this.reference,
  });
  final CreationParameters parameters;
  final bool canvas;
  final ValueChanged<CreationParameters> onChanged;
  final int? previousSeed;
  final (int?, int?)? sourceSize;
  final Widget? prompt;
  final Widget? reference;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final p = parameters;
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
          ),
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
          ),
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
        if (!canvas)
          CreationShortcut(
            key: const ValueKey('creation-precision'),
            onPressed: precision,
            label: l.creation_precision,
            icon: const Icon(Icons.tune, size: 20),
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
