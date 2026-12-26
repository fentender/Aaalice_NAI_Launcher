import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 只测量懒列表已经布局的卡片。原目录直接使用像素位置；目录变化时按条目校正。
class ShowroomPosition extends ScrollController {
  ShowroomPosition(Map<String, dynamic> saved, {this.columns = 1})
    : super(keepScrollOffset: false) {
    if (saved case {
      'offset': final num offset,
      'id': final String id,
      'top': final num top,
    }) {
      if (offset.isFinite && offset > 0 && top.isFinite) {
        _offset = offset.toDouble();
        _anchor = id;
        _top = top.toDouble();
      }
    }
  }

  final int columns;
  final listKey = GlobalKey();
  double _offset = 0;
  double _top = 0;
  String? _anchor;
  List<String> _ids = const [];
  @override
  double get initialScrollOffset => _offset;
  bool _restoring = false;

  Map<String, Object?> get snapshot => {
    'offset': _offset,
    'id': _anchor,
    'top': _top,
  };

  RenderSliverMultiBoxAdaptor? get _sliver {
    final render = listKey.currentContext?.findRenderObject();
    return render is RenderSliverMultiBoxAdaptor && render.attached
        ? render
        : null;
  }

  double _start(RenderSliverMultiBoxAdaptor list, RenderBox child) =>
      list.constraints.precedingScrollExtent + list.childScrollOffset(child)!;

  void capture() {
    final list = _sliver;
    if (_restoring || !hasClients || list == null || _ids.isEmpty) {
      return;
    }
    if (offset <= 0) {
      _offset = 0;
      _anchor = null;
      return;
    }
    for (
      var child = list.firstChild;
      child != null;
      child = list.childAfter(child)
    ) {
      final top = _start(list, child) - offset;
      if (top + child.size.height <= 0) continue;
      final index = list.indexOf(child);
      if (index >= _ids.length) return;
      _anchor = _ids[index];
      _top = top;
      _offset = offset;
      return;
    }
  }

  void bind(List<String> ids) {
    final firstData = _ids.isEmpty;
    _ids = ids;
    if (_anchor == null ||
        ids.isEmpty ||
        _restoring ||
        (hasClients && !firstData)) {
      return;
    }
    _restoring = true;
    _restore(4);
  }

  void _restore(int attempts) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _restoring = false;
      final list = _sliver;
      if (list == null || !hasClients || _ids.isEmpty) return;
      final index = _ids.indexOf(_anchor!);
      var target = _offset;
      if (index >= 0 && list.firstChild != null) {
        final first = list.firstChild!;
        final firstIndex = list.indexOf(first);
        // 尚未布局的目标先用当前行高估算，下一帧再以真实位置修正。
        target =
            _start(list, first) +
            (index ~/ columns - firstIndex ~/ columns) * first.size.height -
            _top;
        for (
          RenderBox? child = first;
          child != null;
          child = list.childAfter(child)
        ) {
          if (list.indexOf(child) == index) {
            target = _start(list, child) - _top;
            break;
          }
        }
      }
      target = target.clamp(0.0, math.max(0.0, position.maxScrollExtent));
      if ((target - position.pixels).abs() < 0.5 || attempts == 0) {
        capture();
        return;
      }
      _restoring = true;
      jumpTo(target);
      _restore(attempts - 1);
    });
  }
}
