import 'package:flutter/material.dart';

import 'layouts/interaction_policy.dart';
import 'theme/theme_extension.dart';
import '../shared/widgets/common/input_surface_container.dart';

class CollectionSearchField extends StatelessWidget {
  const CollectionSearchField({
    super.key,
    required this.hintText,
    required this.onChanged,
    this.labelText,
    this.controller,
    this.focusNode,
    this.autofocus = false,
    this.onSubmitted,
    this.clearTooltip,
    this.clearButtonKey,
    this.onClear,
  });

  final String hintText;
  final String? labelText;
  final ValueChanged<String> onChanged;
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final bool autofocus;
  final ValueChanged<String>? onSubmitted;
  final String? clearTooltip;
  final Key? clearButtonKey;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final extent = context.interactionPolicy.minimumControlExtent;
    final editing = controller;

    return InputSurfaceContainer(
      borderRadius: theme.appTheme.controlRadius,
      child: Semantics(
        label: labelText == null ? hintText : null,
        child: TextField(
          controller: editing,
          focusNode: focusNode,
          autofocus: autofocus,
          textInputAction: TextInputAction.search,
          style: theme.textTheme.bodyMedium,
          textAlignVertical: TextAlignVertical.center,
          onChanged: onChanged,
          onSubmitted: onSubmitted,
          decoration: InputDecoration(
            labelText: labelText,
            hintText: hintText,
            hintStyle: theme.textTheme.bodyMedium?.copyWith(
              color: colors.onSurfaceVariant,
            ),
            prefixIcon: const Icon(Icons.search_rounded, size: 18),
            prefixIconColor: colors.onSurfaceVariant,
            prefixIconConstraints: BoxConstraints.tightFor(
              width: extent,
              height: extent - 2,
            ),
            suffixIcon: editing == null || clearTooltip == null
                ? null
                : ValueListenableBuilder<TextEditingValue>(
                    valueListenable: editing,
                    builder: (context, value, _) => value.text.isEmpty
                        ? const SizedBox.shrink()
                        : IconButton(
                            key: clearButtonKey,
                            tooltip: clearTooltip,
                            icon: const Icon(Icons.close_rounded, size: 18),
                            onPressed:
                                onClear ??
                                () {
                                  editing.clear();
                                  onChanged('');
                                },
                          ),
                  ),
            suffixIconConstraints: const BoxConstraints(),
            filled: false,
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            isDense: true,
            contentPadding: const EdgeInsetsDirectional.only(
              end: 8,
              top: 7,
              bottom: 7,
            ),
          ),
        ),
      ),
    );
  }
}

class CollectionPrimaryAction extends StatelessWidget {
  const CollectionPrimaryAction({
    super.key,
    required this.label,
    required this.onPressed,
    this.tooltip,
    this.icon = Icons.add,
    this.dropdown = false,
    this.iconOnly = false,
  });

  final String? tooltip;
  final String label;
  final VoidCallback? onPressed;
  final IconData icon;
  final bool dropdown;
  final bool iconOnly;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final extent = context.interactionPolicy.minimumControlExtent;
    final width = MediaQuery.sizeOf(context).width;
    return Tooltip(
      message: tooltip ?? label,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: width * 0.42),
        child: FilledButton(
          onPressed: onPressed,
          style: FilledButton.styleFrom(
            minimumSize: Size(extent, extent),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            textStyle: theme.textTheme.labelLarge?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 4,
            children: [
              Icon(icon, size: 18),
              if (!iconOnly) Flexible(child: Text(label)),
              if (dropdown) const Icon(Icons.expand_more, size: 16),
            ],
          ),
        ),
      ),
    );
  }
}

class CollectionFilterChip extends StatelessWidget {
  const CollectionFilterChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onSelected,
  }) : _singleChoice = false;

  const CollectionFilterChip.choice({
    super.key,
    required this.label,
    required this.selected,
    required this.onSelected,
  }) : _singleChoice = true;

  final Widget label;
  final bool selected;
  final ValueChanged<bool>? onSelected;
  final bool _singleChoice;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final labelStyle = theme.textTheme.labelMedium?.copyWith(
      fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
      color: selected ? colors.primary : colors.onSurfaceVariant,
    );
    return ChipTheme(
      data: theme.chipTheme.copyWith(
        elevation: 0,
        pressElevation: 0,
        shape: const StadiumBorder(),
        backgroundColor: colors.surfaceContainer,
        selectedColor: colors.primary.withValues(alpha: .14),
        side: selected
            ? BorderSide(color: colors.primary.withValues(alpha: .50))
            : BorderSide.none,
        labelStyle: labelStyle,
        secondaryLabelStyle: labelStyle,
        labelPadding: const EdgeInsets.symmetric(horizontal: 4),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      ),
      child: _singleChoice
          ? ChoiceChip(
              label: label,
              selected: selected,
              onSelected: onSelected,
              showCheckmark: false,
            )
          : FilterChip(
              label: label,
              selected: selected,
              onSelected: onSelected,
              showCheckmark: false,
            ),
    );
  }
}
