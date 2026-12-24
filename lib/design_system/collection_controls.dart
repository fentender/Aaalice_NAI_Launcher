import 'package:flutter/material.dart';

import 'components/input_surface_container.dart';
import 'components/themed_text_selection_toolbar.dart';
import 'layouts/interaction_policy.dart';
import 'theme/core/legible_color.dart';
import 'theme/design_tokens.dart';
import 'theme/semantic_theme.dart';

class CollectionSearchField extends StatelessWidget {
  const CollectionSearchField({
    super.key,
    required this.hintText,
    this.onChanged,
    this.labelText,
    this.controller,
    this.focusNode,
    this.autofocus = false,
    this.onSubmitted,
    this.clearTooltip,
    this.clearButtonKey,
    this.onClear,
    this.leadingIcon = Icons.search_rounded,
    this.trailingBuilder,
    this.embedded = false,
    this.leadingConstraints,
    this.trailingConstraints,
    this.textInputAction = TextInputAction.search,
  }) : assert(trailingBuilder == null || controller != null);

  final String hintText;
  final String? labelText;
  final ValueChanged<String>? onChanged;
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final bool autofocus;
  final ValueChanged<String>? onSubmitted;
  final String? clearTooltip;
  final Key? clearButtonKey;
  final VoidCallback? onClear;
  final IconData leadingIcon;

  /// 搜索来源的附加信息由调用方提供，公共组件负责排列和清除按钮。
  final Widget Function(BuildContext, TextEditingValue)? trailingBuilder;

  /// 此字段与邻接控件共用所属工具栏的输入色面。
  final bool embedded;
  final BoxConstraints? leadingConstraints;
  final BoxConstraints? trailingConstraints;
  final TextInputAction textInputAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final extent = context.interactionPolicy.minimumControlExtent;
    final editing = controller;

    final field = Semantics(
      label: labelText == null ? hintText : null,
      child: TextField(
        controller: editing,
        focusNode: focusNode,
        autofocus: autofocus,
        textInputAction: textInputAction,
        style: theme.textTheme.bodyMedium,
        textAlignVertical: TextAlignVertical.center,
        onChanged: onChanged,
        onSubmitted: onSubmitted,
        contextMenuBuilder: themedContextMenuBuilder,
        decoration: InputDecoration(
          labelText: labelText,
          hintText: hintText,
          hintStyle: theme.textTheme.bodyMedium?.copyWith(
            color: colors.onSurfaceVariant,
          ),
          prefixIcon: Icon(leadingIcon, size: DesignTokens.iconSm),
          prefixIconColor: colors.onSurfaceVariant,
          prefixIconConstraints:
              leadingConstraints ??
              BoxConstraints.tightFor(width: extent, height: extent),
          suffixIcon:
              editing == null ||
                  (trailingBuilder == null && clearTooltip == null)
              ? null
              : ValueListenableBuilder<TextEditingValue>(
                  valueListenable: editing,
                  builder: (context, value, _) {
                    final trailing = trailingBuilder?.call(context, value);
                    final clear = value.text.isEmpty || clearTooltip == null
                        ? null
                        : ClearInputButton(
                            key: clearButtonKey,
                            tooltip: clearTooltip,
                            extent: extent,
                            onPressed:
                                onClear ??
                                () {
                                  editing.clear();
                                  onChanged?.call('');
                                },
                          );
                    if (trailing == null) {
                      return clear ?? const SizedBox.shrink();
                    }
                    if (clear == null) return trailing;
                    return Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [trailing, clear],
                    );
                  },
                ),
          suffixIconConstraints: trailingConstraints ?? const BoxConstraints(),
          filled: false,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          isDense: true,
          contentPadding: embedded
              ? const EdgeInsets.symmetric(vertical: 8)
              : const EdgeInsetsDirectional.only(end: 8, top: 7, bottom: 7),
        ),
      ),
    );
    return embedded
        ? field
        : InputSurfaceContainer(preserveContentExtent: true, child: field);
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
    final disabled = theme.semantic.state(AppStateRole.disabled);
    final enabled = onSelected != null;
    final background = colors.surfaceContainer;
    final selectedBackground = colors.primary.withValues(alpha: 0.14);
    final labelStyle = theme.textTheme.labelMedium?.copyWith(
      fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
      color: !enabled
          ? disabled.foreground
          : selected
          ? legibleForeground(
              colors.primary,
              Color.alphaBlend(selectedBackground, background),
            )
          : legibleForeground(colors.onSurfaceVariant, background),
    );
    return ChipTheme(
      data: theme.chipTheme.copyWith(
        elevation: 0,
        pressElevation: 0,
        shape: const StadiumBorder(),
        backgroundColor: background,
        selectedColor: selectedBackground,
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
