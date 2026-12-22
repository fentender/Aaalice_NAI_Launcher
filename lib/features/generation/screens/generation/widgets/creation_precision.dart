part of 'creation_controls.dart';

String creationParameterName(
  BuildContext context,
  CreationParameters draft,
  String id,
) {
  final l = context.l10n;
  return draft.fields[id]?['name'] as String? ??
      switch (id) {
        'width' => l.resolution_width,
        'height' => l.resolution_height,
        'batch_size' => l.statistics_totalImages,
        'seed' => l.generation_seed,
        'steps' => l.generation_stepsLabel,
        'cfg' => l.generation_cfgScaleLabel,
        'sampler' => l.generation_sampler,
        'scheduler' => l.generation_noiseSchedule,
        'cfg_rescale' => l.generation_cfgRescaleLabel,
        'smea' => l.generation_smea,
        'smea_dyn' => l.generation_smeaDyn,
        'smea_auto' => 'SMEA Auto',
        'variety_plus' => 'Variety+',
        'decrisp' => 'Decrisp',
        'strength' => l.img2img_inpaintStrength,
        'noise' => l.img2img_noise,
        _ => id,
      };
}

class _Precision extends StatefulWidget {
  const _Precision({
    super.key,
    required this.parameters,
    this.scrollController,
    required this.customSize,
    required this.onConfirm,
    this.onCancel,
    this.previousSeed,
  });

  final ScrollController? scrollController;
  final ValueChanged<CreationParameters> onConfirm;
  final VoidCallback? onCancel;
  final bool customSize;
  final CreationParameters parameters;
  final int? previousSeed;

  @override
  State<_Precision> createState() => _PrecisionState();
}

class _PrecisionState extends State<_Precision> {
  late CreationParameters draft = widget.parameters;
  late final ValueChanged<CreationParameters> apply;
  final edits = <String, TextEditingController>{};
  final form = GlobalKey<FormState>();
  final customFields = GlobalKey();
  double? aspect;
  late bool customSize = widget.customSize;
  bool fixedSeed = false;
  String? focusedField;
  ColorScheme get colors => Theme.of(context).colorScheme;
  bool get canResize => !draft.fixedSize && !draft.locks.contains('ratio');

  @override
  void initState() {
    super.initState();
    // 确认时沿用打开面板时的目标，避免切换工作流后把旧表单写入新目标。
    apply = widget.onConfirm;
  }

  @override
  void dispose() {
    for (final controller in edits.values) {
      controller.dispose();
    }
    super.dispose();
  }

  TextEditingController editor(String id) => edits.putIfAbsent(
    id,
    () => TextEditingController(text: draft.values[id]?.toString() ?? ''),
  );

  Object? read(String id) {
    final value = editor(id).text;
    return switch (draft.fields[id]!['type']) {
      'integer' => int.tryParse(value),
      'number' => double.tryParse(value),
      _ => value,
    };
  }

  void putSize(int w, int h, {bool custom = true}) {
    customSize = custom;
    FocusScope.of(context).unfocus();
    focusedField = null;
    editor('width').text = '$w';
    editor('height').text = '$h';
    if (aspect != null) aspect = w / h;
    setState(() {});
  }

  void restore(Map<String, Object> source) {
    FocusScope.of(context).unfocus();
    final changes = {
      for (final entry in source.entries)
        if (!{'batch_size'}.contains(entry.key) &&
            !draft.locks.contains(CreationParameters.lockFor(entry.key)) &&
            !(draft.fixedSize &&
                CreationParameters.dimensions.contains(entry.key)))
          entry.key: entry.value,
    };
    setState(() {
      draft = draft.change(changes);
      for (final entry in changes.entries) {
        edits[entry.key]?.text = entry.value.toString();
      }
      aspect = null;
      customSize = false;
      fixedSeed = false;
      focusedField = null;
    });
  }

  void confirm() {
    if (!form.currentState!.validate()) return;
    final changes = <String, Object>{
      for (final id in edits.keys)
        if (!draft.locks.contains(CreationParameters.lockFor(id)) &&
            read(id) != draft.values[id])
          id: read(id)!,
    };
    apply(draft.change(changes));
  }

  Widget field(String id) {
    final l = context.l10n;
    final f = draft.fields[id]!;
    final lock = CreationParameters.lockFor(id);
    final locked = draft.locks.contains(lock);
    final dimension = CreationParameters.dimensions.contains(id);
    final numeric = f['type'] == 'integer' || f['type'] == 'number';
    final focused = !locked && focusedField == id;
    final value = draft.values[id];
    final current = numeric || f['type'] == 'text' ? read(id) : value;
    final initial = f['default'] as Object?;
    final recommended = draft.recommended[id];
    final target = recommended ?? initial;
    final changed = target != null && current != target;
    final label = creationParameterName(context, draft, id);
    final min = f['min'] as num?, max = f['max'] as num?;
    final step = f['step'] as num? ?? (f['type'] == 'integer' ? 1 : null);
    final limits = [
      if (min != null) '${f['exclusive_min'] == true ? '>' : '≥'} $min',
      if (max != null) '≤ $max',
      if (step != null) 'Δ $step',
    ].join('  ·  ');
    final hint = [
      if (focused && limits.isNotEmpty) limits,
      if (id != 'seed' &&
          (!dimension || focused) &&
          initial != null &&
          (focused || current != initial))
        '${l.common_default} $initial',
      if (!dimension &&
          recommended != null &&
          recommended != initial &&
          (focused || current != recommended))
        '${l.sendToHome_recommended} $recommended',
    ].join('  ·  ');
    void set(Object? v) {
      if (v == null) return;
      setState(() {
        draft = draft.change({id: v});
        edits[id]?.text = v.toString();
      });
    }

    void toggle() {
      if (!locked && edits.containsKey(id)) {
        final v = read(id);
        if (!draft.valid(id, v)) return;
        draft = draft.change({id: v!});
      }
      setState(() => draft = draft.toggle(lock));
    }

    final editorControl = switch (f['type']) {
      'boolean' => Switch(value: value == true, onChanged: locked ? null : set),
      'choice' => DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: value as String?,
          isExpanded: true,
          dropdownColor: overlaySurfaceColor(colors),
          itemHeight: null,
          style: Theme.of(context).textTheme.bodyMedium!.copyWith(
            color: colors.onSurface,
            fontSize: 14,
          ),
          onChanged: locked ? null : set,
          selectedItemBuilder: (_) => [
            for (final v in f['choices'] as List)
              Align(
                alignment: Alignment.centerRight,
                child: Text(
                  v as String,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          items: [
            for (final v in f['choices'] as List)
              DropdownMenuItem(
                value: v as String,
                child: Text(
                  v == initial ? '$v · ${l.common_default}' : v,
                  softWrap: true,
                ),
              ),
          ],
        ),
      ),
      _ => TextFormField(
        key: ValueKey('creation-field-$id'),
        controller: editor(id),
        readOnly: locked,
        keyboardType: numeric
            ? TextInputType.numberWithOptions(
                signed: true,
                decimal: f['type'] == 'number',
              )
            : TextInputType.text,
        textAlign: dimension ? TextAlign.left : TextAlign.right,
        style: TextStyle(
          color: colors.onSurface,
          fontWeight: FontWeight.w600,
          fontSize: 15,
        ),
        decoration: InputDecoration(
          labelText: dimension ? '$label · px' : null,
          filled: true,
          fillColor: inputSurfaceFillColor(colors),
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 9,
            vertical: 11,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(9),
            borderSide: BorderSide.none,
          ),
          errorMaxLines: 4,
        ),
        validator: (_) {
          final parsed = read(id);
          if (parsed == null &&
              value == null &&
              f['required'] != true &&
              editor(id).text.isEmpty) {
            return null;
          }
          return draft.valid(id, parsed) &&
                  !(id == 'seed' && fixedSeed && parsed == -1)
              ? null
              : [label, if (limits.isNotEmpty) limits].join(' · ');
        },
        onChanged: (_) {
          if (dimension && aspect != null) {
            final n = read(id) as int?;
            if (n != null && n > 0) {
              if (id == 'width') {
                editor('height').text = (n / aspect!).round().toString();
              } else {
                editor('width').text = (n * aspect!).round().toString();
              }
            }
          }
          setState(() {});
        },
      ),
    };
    final heading = Row(
      children: [
        Flexible(child: Text(label, style: const TextStyle(fontSize: 14))),
        if (changed) ...[
          const SizedBox(width: 4),
          Tooltip(
            message: l.creation_tuned,
            child: Icon(Icons.circle, size: 6, color: colors.primary),
          ),
        ],
      ],
    );
    final choice = f['type'] == 'choice';
    final compact =
        f['type'] == 'boolean' ||
        (numeric || choice) && MediaQuery.textScalerOf(context).scale(15) <= 21;
    return Focus(
      canRequestFocus: false,
      onFocusChange: (active) {
        if (mounted && !locked && (active || focusedField == id)) {
          setState(() => focusedField = active ? id : null);
          if (active && dimension) {
            // 将宽高和校验说明一起滚入可视区，给光标手柄与键盘留出位置。
            WidgetsBinding.instance.addPostFrameCallback((_) {
              final fields = customFields.currentContext;
              if (fields != null && focusedField == id) {
                Scrollable.ensureVisible(fields, alignment: 0.2);
              }
            });
          }
        }
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (dimension || id == 'seed')
            editorControl
          else ...[
            GestureDetector(
              onLongPress: toggle,
              child: Row(
                children: [
                  Expanded(child: heading),
                  if (compact && choice)
                    Expanded(flex: 2, child: editorControl)
                  else if (compact)
                    SizedBox(width: 70, child: editorControl),
                  if (changed)
                    IconButton(
                      key: ValueKey('creation-reset-$id'),
                      onPressed: locked ? null : () => set(target),
                      tooltip: recommended != null
                          ? l.creation_recommend
                          : l.settings_saveNamingRestoreDefaults,
                      icon: const Icon(Icons.restore, size: 18),
                    ),
                  IconButton(
                    tooltip: locked ? l.creation_unlock : l.studio_locked,
                    onPressed: toggle,
                    icon: Icon(
                      locked ? Icons.lock : Icons.lock_open,
                      size: 17,
                      color: locked ? colors.primary : colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (!compact) editorControl,
            if (numeric &&
                min != null &&
                max != null &&
                max > min &&
                current is num &&
                current.isFinite)
              slider(id, current, min, max, step, locked, set),
          ],
          if (hint.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(top: focused ? 22 : 3, bottom: 5),
              child: Text(
                hint,
                style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }

  Widget slider(
    String id,
    num current,
    num min,
    num max,
    num? step,
    bool locked,
    ValueChanged<num> update,
  ) {
    final start =
        min + (draft.fields[id]!['exclusive_min'] == true ? (step ?? 0) : 0);
    // 云端 CFG 的滑动刻度沿用 0.1，精确输入和本地工作流仍按字段本身校验。
    final interval = draft.novel && id == 'cfg' ? 0.1 : step;
    final ticks = interval == null
        ? null
        : ((max - start) / interval + 1e-8).floor();
    if (start >= max || ticks == 0) return const SizedBox.shrink();
    final end = ticks == null ? max : start + ticks * interval!;
    num snap(double value) {
      final snapped = interval == null
          ? value
          : start + ((value - start) / interval).round() * interval;
      return draft.fields[id]!['type'] == 'integer'
          ? snapped.round()
          : double.parse(snapped.toStringAsPrecision(12));
    }

    return NamedSlider(
      label: creationParameterName(context, draft, id),
      valueText: (v) => snap(v).toString(),
      min: start.toDouble(),
      max: end.toDouble(),
      value: current.clamp(start, end).toDouble(),
      divisions: ticks != null && ticks <= 1000 ? ticks : null,
      onChanged: locked
          ? null
          : (v) {
              final next = snap(v);
              if (draft.valid(id, next)) update(next);
            },
    );
  }

  Widget resolution(int? w, int? h, bool invalid) {
    final l = context.l10n;
    final pixels = w != null && h != null && w > 0 && h > 0;
    final near = invalid && pixels ? draft.nearest(w, h) : null;
    final ratio = draft.ratio;
    final recommended = draft.modes[draft.mode]?.sizes[ratio];
    final sizes = <Pixels>{
      for (final mode in draft.modes.values)
        if (mode.sizes[ratio] case final size?) size,
      if (draft.sizes[ratio] case final size?) size,
      if (draft.width != null &&
          draft.height != null &&
          draft.validSize(draft.width!, draft.height!))
        (draft.width!, draft.height!),
    };
    return group(l.gallery_metaResolution, [
      for (final size in sizes)
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: TextButton(
            key: ValueKey('creation-size-${size.$1}x${size.$2}'),
            style: TextButton.styleFrom(
              backgroundColor: (w, h) == size
                  ? colors.surfaceContainerHighest
                  : null,
              foregroundColor: colors.onSurface,
              disabledForegroundColor: (w, h) == size ? colors.onSurface : null,
              disabledBackgroundColor: (w, h) == size
                  ? colors.surfaceContainerHighest
                  : null,
              minimumSize: const Size(44, 44),
              alignment: Alignment.centerLeft,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: canResize
                ? () => putSize(size.$1, size.$2, custom: false)
                : null,
            child: Row(
              children: [
                SizedBox(
                  width: 21,
                  child: (w, h) == size
                      ? Icon(Icons.check, size: 17, color: colors.primary)
                      : null,
                ),
                Expanded(
                  child: Wrap(
                    spacing: 16,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('${size.$1}×${size.$2}'),
                      if (size == recommended)
                        Text(
                          l.sendToHome_recommended,
                          style: TextStyle(
                            color: colors.onSurfaceVariant,
                            fontSize: 12,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      if (canResize)
        TextButton(
          onPressed: () => setState(() => customSize = true),
          child: Row(
            children: [
              Expanded(child: Text(l.creation_customSize)),
              Icon(
                customSize ? Icons.expand_more : Icons.chevron_right,
                size: 19,
              ),
            ],
          ),
        ),
      if (customSize) ...[
        Padding(
          key: customFields,
          padding: const EdgeInsets.only(top: 7),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final scale = MediaQuery.textScalerOf(context).scale(15) / 15;
              final full = constraints.maxWidth;
              final width = full >= 220 * scale ? (full - 8) / 2 : full;
              return Wrap(
                spacing: 8,
                runSpacing: 12,
                children: [
                  SizedBox(width: width, child: field('width')),
                  SizedBox(width: width, child: field('height')),
                ],
              );
            },
          ),
        ),
        Wrap(
          children: [
            IconButton(
              tooltip: aspect == null
                  ? l.editor_lockAspectRatio
                  : l.editor_unlockAspectRatio,
              onPressed: pixels
                  ? () => setState(() => aspect = aspect == null ? w / h : null)
                  : null,
              icon: Icon(
                aspect == null ? Icons.link_off : Icons.link,
                color: aspect == null
                    ? colors.onSurfaceVariant
                    : colors.primary,
              ),
            ),
            IconButton(
              tooltip: l.common_swap,
              onPressed: pixels ? () => putSize(h, w) : null,
              icon: const Icon(Icons.swap_horiz),
            ),
            if (near != null && draft.validSize(near.$1, near.$2))
              TextButton(
                onPressed: () => putSize(near.$1, near.$2),
                child: Text('≈ ${near.$1}×${near.$2}'),
              ),
          ],
        ),
      ],
    ]);
  }

  Widget seedOptions() {
    final l = context.l10n;
    final locked = draft.locks.contains('seed');
    final original = widget.previousSeed;
    final allowRandom = draft.valid('seed', -1);
    final canReuse =
        original != null && original >= 0 && draft.valid('seed', original);
    final value = read('seed');
    final random = allowRandom && value == -1 && !fixedSeed;
    final reuse = canReuse && value == original && !fixedSeed;
    void toggle() {
      if (!locked) {
        final next = read('seed');
        if (!draft.valid('seed', next) || fixedSeed && next == -1) return;
        draft = draft.change({'seed': next!});
      }
      FocusScope.of(context).unfocus();
      setState(() {
        focusedField = null;
        draft = draft.toggle('seed');
      });
    }

    Widget option(String label, bool selected, int? number) => ChoiceChip(
      selected: selected,
      label: Text(
        label,
        style: TextStyle(
          fontSize: 13,
          color: !locked || selected
              ? colors.onSurface
              : colors.onSurfaceVariant,
        ),
      ),
      selectedColor: colors.surfaceContainerHighest,
      side: selected ? BorderSide(color: colors.primary) : null,
      showCheckmark: false,
      onSelected: locked
          ? null
          : (_) => setState(() {
              fixedSeed = number == null;
              if (number != null) {
                editor('seed').text = '$number';
              } else if (value == -1) {
                editor('seed').clear();
              }
            }),
    );
    return group(
      l.generation_seed,
      [
        Wrap(
          spacing: 5,
          children: [
            if (allowRandom) option(l.creation_randomSeed, random, -1),
            if (canReuse) option(l.creation_useOriginal, reuse, original),
            option(l.creation_fixed, !random && !reuse, null),
          ],
        ),
        if (!random && !reuse) field('seed'),
      ],
      onLongPress: toggle,
      trailing: IconButton(
        onPressed: toggle,
        tooltip: locked ? l.creation_unlock : l.studio_locked,
        icon: Icon(
          locked ? Icons.lock : Icons.lock_open,
          size: 17,
          color: locked ? colors.primary : colors.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget group(
    String name,
    List<Widget> children, {
    Widget? trailing,
    VoidCallback? onLongPress,
  }) => Container(
    margin: const EdgeInsets.only(bottom: 10),
    padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 12),
    decoration: BoxDecoration(
      color: sectionSurfaceColor(colors),
      borderRadius: BorderRadius.circular(16),
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onLongPress: onLongPress,
          child: Row(
            children: [
              Expanded(
                child: Text(
                  name,
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    color: colors.onSurfaceVariant,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              ?trailing,
            ],
          ),
        ),
        const SizedBox(height: 10),
        ...children,
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final w = draft.fixedSize ? null : read('width') as int?;
    final h = draft.fixedSize ? null : read('height') as int?;
    final invalid =
        !draft.fixedSize && (w == null || h == null || !draft.validSize(w, h));
    final fields = draft.fields.keys.where(
      (id) => !{'seed', 'width', 'height', 'batch_size'}.contains(id),
    );
    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        activeTrackColor: colors.onSurfaceVariant,
        thumbColor: colors.onSurface,
        trackHeight: 3,
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 8),
      ),
      child: Form(
        key: form,
        child: ContentSizedAdaptiveForm(
          scrollController: widget.scrollController,
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
          content: [
            // 整组字段共用表单，滚动到其他分组时仍参与校验。
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!draft.fixedSize) resolution(w, h, invalid),
                if (draft.fields.containsKey('seed')) seedOptions(),
                if (fields.isNotEmpty)
                  group(l.creation_advanced, [
                    for (final id in fields) field(id),
                  ]),
                Wrap(
                  children: [
                    TextButton(
                      onPressed: () => restore(draft.defaults),
                      child: Text(l.settings_saveNamingRestoreDefaults),
                    ),
                    if (draft.recommended.isNotEmpty)
                      TextButton(
                        onPressed: () => restore(draft.recommended),
                        child: Text(l.creation_recommend),
                      ),
                  ],
                ),
              ],
            ),
          ],
          footer: AdaptiveFormFooter(
            onCancel: widget.onCancel,
            primary: FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: colors.primary,
                foregroundColor: colors.onPrimary,
              ),
              onPressed: invalid ? null : confirm,
              child: Text(l.common_confirm),
            ),
          ),
        ),
      ),
    );
  }
}
