import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../design_system/components/compact_icon_button.dart';
import '../../../../design_system/components/themed_button.dart';
import '../../../../design_system/feedback/app_toast.dart';
import '../../../../design_system/layouts/adaptive_presenter.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../creation/application/canvas_prompt_state.dart';
import '../../../generation/providers/generation/generation_settings_notifiers.dart';
import '../../application/studio_library.dart';
import '../../domain/studio_draft.dart';
import '../../providers/random_preset_provider.dart';
import '../../screens/dictionary/prompt_dictionary_sources.dart';
import 'random_manager/random_config_l10n.dart';

Future<void> showNormalRandomPanel(BuildContext context, WidgetRef ref) {
  if (!ref.read(randomPromptToolsVisibilityProvider)) return Future.value();
  return AdaptivePresenter.showForm<void>(
    context: context,
    title: context.l10n.canvasRandom_title,
    builder: (context, controller) => _NormalRandomPanel(controller),
  );
}

Future<void> drawNormalCanvasRandom(
  BuildContext context,
  WidgetRef ref, {
  required bool Function() current,
}) async {
  final canvas = ref.read(canvasPromptProvider.notifier);
  final draft = canvas.document;
  final model = ref.read(dictionaryModelProvider);
  await ref.read(randomPresetNotifierProvider.notifier).whenLoaded;
  if (!context.mounted ||
      !current() ||
      !identical(canvas.document, draft) ||
      ref.read(dictionaryModelProvider) != model) {
    return;
  }
  final presets = ref.read(randomPresetNotifierProvider);
  await _drawCanvasRandom(
    context,
    canvas,
    (library: _libraryId(draft, presets, model), model: model),
    current: current,
    onCommitted: () {
      final l = context.l10n;
      AppToast.success(
        context,
        '${l.canvasRandom_title} · ${l.prompt_appliedToMainPrompt}',
      );
    },
  );
}

String _libraryId(StudioDraft draft, RandomPresetState presets, String? model) {
  final selected = presets.selectedPreset;
  final global =
      selected != null &&
          (!selected.isDefault || supportsOfficialDictionary(model))
      ? selected
      : StudioLibrary.template;
  return draft.libraryId ?? global.id;
}

Future<void> _drawCanvasRandom(
  BuildContext context,
  CanvasPromptNotifier canvas,
  LibraryTarget target, {
  required bool Function() current,
  VoidCallback? onCommitted,
  int? group,
}) async {
  try {
    final result = await canvas.drawRandom(
      group: group,
      model: target.model,
      defaultLibrary: target.library,
      current: current,
      onCommitted: onCommitted,
    );
    if (context.mounted && current() && result == null) {
      AppToast.warning(context, context.l10n.canvasRandom_noDraw);
    }
  } on LibraryUnavailable {
    if (context.mounted && current()) {
      AppToast.warning(context, context.l10n.studioPicker_failed);
    }
  }
}

class _NormalRandomPanel extends ConsumerStatefulWidget {
  const _NormalRandomPanel(this.controller);
  final ScrollController controller;

  @override
  ConsumerState<_NormalRandomPanel> createState() => _NormalRandomPanelState();
}

class _NormalRandomPanelState extends ConsumerState<_NormalRandomPanel> {
  bool _working = false;

  CanvasPromptNotifier get _canvas => ref.read(canvasPromptProvider.notifier);

  Future<void> _selectLibrary(
    String id,
    String? model,
    StudioDraft expected,
  ) async {
    setState(() => _working = true);
    final provider = studioLibraryProvider((library: id, model: model));
    final subscription = ref.listenManual(provider, (_, _) {});
    try {
      final library = await ref.read(provider.future);
      if (!mounted || ref.read(dictionaryModelProvider) != model) return;
      _canvas.commitEditorEdit(expected, expected.useLibrary(library));
    } on LibraryUnavailable {
      if (mounted) AppToast.warning(context, context.l10n.studioPicker_failed);
    } finally {
      subscription.close();
      if (mounted) setState(() => _working = false);
    }
  }

  void _setAutomatic(
    bool enabled,
    StudioDraft current,
    StudioLibrary? library,
  ) {
    if (enabled &&
        current.libraryId == null &&
        !_canvas.commitEditorEdit(current, current.useLibrary(library!))) {
      return;
    }
    ref.read(randomPromptModeProvider.notifier).set(enabled);
  }

  Future<void> _draw(
    LibraryTarget target,
    StudioDraft current, {
    int? group,
  }) async {
    if (!identical(_canvas.document, current)) return;
    setState(() => _working = true);
    try {
      await _drawCanvasRandom(
        context,
        _canvas,
        target,
        group: group,
        current: () => mounted,
      );
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final model = ref.watch(dictionaryModelProvider);
    final current = ref.watch(canvasPromptProvider).draft;
    final presets = ref.watch(randomPresetNotifierProvider);
    final automatic = ref.watch(randomPromptModeProvider);
    final libraryId = _libraryId(current, presets, model);
    final target = (library: libraryId, model: model);
    final library = ref.watch(studioLibraryProvider(target));
    final words = library.asData?.value;
    final presetOptions = [
      for (final preset in dictionaryLibraries(presets))
        if (!preset.isDefault || supportsOfficialDictionary(model)) preset,
    ];
    final undo = _canvas.randomUndoFor(current);
    return SafeArea(
      top: false,
      child: ListView(
        controller: widget.controller,
        shrinkWrap: true,
        padding: const EdgeInsets.all(12),
        children: [
          InputDecorator(
            decoration: InputDecoration(labelText: l.canvasRandom_library),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                isExpanded: true,
                itemHeight: null,
                value: presetOptions.any((item) => item.id == libraryId)
                    ? libraryId
                    : null,
                items: [
                  for (final preset in presetOptions)
                    DropdownMenuItem(
                      value: preset.id,
                      child: Text(dictionaryName(context, preset)),
                    ),
                ],
                onChanged: _working
                    ? null
                    : (id) {
                        if (id != null && id != libraryId) {
                          _selectLibrary(id, model, current);
                        }
                      },
              ),
            ),
          ),
          const Divider(),
          if (library.isLoading || _working) const LinearProgressIndicator(),
          if (library.hasError)
            ListTile(
              title: Text(l.studioPicker_failed),
              trailing: CompactIconButton(
                icon: Icons.refresh,
                tooltip: l.common_retry,
                onPressed: _working
                    ? null
                    : () => ref.invalidate(studioLibraryProvider(target)),
              ),
            ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(l.canvasRandom_auto),
            value: automatic,
            onChanged: _working || (!automatic && words == null)
                ? null
                : (enabled) => _setAutomatic(enabled, current, words),
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              Expanded(
                child: ThemedButton(
                  style: ThemedButtonStyle.outlined,
                  compact: true,
                  label: Text(l.canvasRandom_undo),
                  onPressed: _working || undo == null
                      ? null
                      : () => _canvas.commitEditorEdit(current, undo),
                ),
              ),
              Expanded(
                child: ThemedButton(
                  compact: true,
                  label: Text(l.studio_shuffle),
                  onPressed: _working
                      ? null
                      : _drawAll(library, current, target),
                ),
              ),
            ],
          ),
          const Divider(),
          if (words != null) ..._groups(words, current, target),
        ],
      ),
    );
  }

  List<Widget> _groups(
    StudioLibrary library,
    StudioDraft current,
    LibraryTarget target,
  ) {
    final l = context.l10n;
    final draft = current.useLibrary(library);
    return [
      for (final (index, group) in library.groups.indexed)
        Row(
          children: [
            Expanded(
              child: CheckboxListTile(
                controlAffinity: ListTileControlAffinity.leading,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  group.category == null
                      ? group.name
                      : l.randomCategoryName(group.category!),
                ),
                subtitle: draft.groupLocked(0, index)
                    ? Text(l.canvasRandom_locked)
                    : null,
                value: group.enabled && draft.randomGroupEnabled(index),
                onChanged:
                    _working || !group.enabled || draft.groupLocked(0, index)
                    ? null
                    : (checked) => _canvas.commitEditorEdit(
                        current,
                        draft.setRandomGroupEnabled(index, checked!),
                      ),
              ),
            ),
            CompactIconButton(
              icon: Icons.casino_outlined,
              tooltip: l.canvasRandom_redraw,
              onPressed: !_working && library.canDrawGroup(draft, 0, index)
                  ? () => _draw(target, current, group: index)
                  : null,
            ),
          ],
        ),
    ];
  }

  VoidCallback? _drawAll(
    AsyncValue<StudioLibrary> source,
    StudioDraft current,
    LibraryTarget target,
  ) {
    final words = source.asData?.value;
    if (words == null) return null;
    final draft = current.useLibrary(words);
    return words.groups.indexed.any(
          (entry) => words.canDrawGroup(draft, 0, entry.$1),
        )
        ? () => _draw(target, current)
        : null;
  }
}
