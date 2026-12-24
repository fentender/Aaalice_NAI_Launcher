import 'package:flutter/material.dart';

import '../layouts/interaction_policy.dart';
import '../theme/semantic_theme.dart';
import '../theme/theme_extension.dart';
import 'input_surface_container.dart';

/// 安全的下拉框 - 自动验证value是否在items中
/// 复用共享填充色面与状态边界
class SafeDropdown<T> extends StatefulWidget {
  final T? value;
  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?>? onChanged;
  final String? hintText;
  final bool isExpanded;
  final double? borderRadius;
  final Widget? icon;
  final double? itemHeight;

  const SafeDropdown({
    super.key,
    required this.value,
    required this.items,
    this.onChanged,
    this.hintText,
    this.isExpanded = true,
    this.borderRadius,
    this.icon,
    this.itemHeight = kMinInteractiveDimension,
  });

  @override
  State<SafeDropdown<T>> createState() => _SafeDropdownState<T>();
}

class _SafeDropdownState<T> extends State<SafeDropdown<T>> {
  final FocusNode _focusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_handleFocusChanged);
  }

  @override
  void dispose() {
    _focusNode
      ..removeListener(_handleFocusChanged)
      ..dispose();
    super.dispose();
  }

  void _handleFocusChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final validValue = _validateValue();
    final enabled = widget.onChanged != null && widget.items.isNotEmpty;

    final controlExtent = context.interactionPolicy.minimumControlExtent;
    final availableMenuHeight =
        MediaQuery.sizeOf(context).height -
        MediaQuery.paddingOf(context).vertical -
        MediaQuery.viewInsetsOf(context).vertical -
        32;

    return InputSurfaceContainer(
      borderRadius: widget.borderRadius,
      keyboardFocusOnly: true,
      isFocused: _focusNode.hasFocus,
      enabled: enabled,
      constraints: BoxConstraints(minHeight: controlExtent),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: validValue,
          items: widget.items,
          itemHeight: widget.itemHeight,
          onChanged: widget.onChanged,
          isExpanded: widget.isExpanded,
          focusNode: _focusNode,
          // 键盘焦点由输入框描边表达
          focusColor: Colors.transparent,
          hint: widget.hintText != null
              ? Text(widget.hintText!, style: theme.textTheme.bodyMedium)
              : null,
          icon:
              widget.icon ??
              Icon(
                Icons.keyboard_arrow_down,
                color: enabled
                    ? theme.colorScheme.onSurfaceVariant
                    : theme.semantic.state(AppStateRole.disabled).foreground,
              ),
          dropdownColor: theme.semantic.surface(AppSurfaceRole.overlay),
          menuMaxHeight: availableMenuHeight > 0 ? availableMenuHeight : null,
          borderRadius: BorderRadius.circular(theme.appTheme.menuRadius),
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurface,
          ),
        ),
      ),
    );
  }

  T? _validateValue() {
    final itemValues = widget.items.map((item) => item.value).toList();
    return itemValues.contains(widget.value) ? widget.value : null;
  }
}
