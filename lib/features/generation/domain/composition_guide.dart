import 'dart:math' as math;

/// 构图参考线档位
enum CompositionGuideMode {
  none,
  thirds,
  phi,
  grid;

  static CompositionGuideMode fromStorageValue(String? value) {
    return CompositionGuideMode.values.firstWhere(
      (mode) => mode.name == value,
      orElse: () => CompositionGuideMode.none,
    );
  }

  String get storageValue => name;
}

/// 归一化的参考线位置（0-1）：竖线取 x、横线取 y
typedef CompositionGuideLines = ({
  List<double> verticals,
  List<double> horizontals,
});

/// 构图参考线的几何定义
abstract final class CompositionGuide {
  static const int minDivisions = 2;
  static const int maxDivisions = 12;
  static const int defaultDivisions = 3;

  static final double _phi = (1 + math.sqrt(5)) / 2;

  static int clampDivisions(int value) =>
      value.clamp(minDivisions, maxDivisions);

  /// 各档位的参考线位置
  static CompositionGuideLines linesOf(
    CompositionGuideMode mode, {
    int columns = defaultDivisions,
    int rows = defaultDivisions,
  }) {
    switch (mode) {
      case CompositionGuideMode.none:
        return (verticals: const [], horizontals: const []);
      case CompositionGuideMode.thirds:
        return (
          verticals: const [1 / 3, 2 / 3],
          horizontals: const [1 / 3, 2 / 3],
        );
      case CompositionGuideMode.phi:
        final lines = [1 - 1 / _phi, 1 / _phi];
        return (verticals: lines, horizontals: List.of(lines));
      case CompositionGuideMode.grid:
        return (
          verticals: _evenSplits(clampDivisions(columns)),
          horizontals: _evenSplits(clampDivisions(rows)),
        );
    }
  }

  /// N 等分产生的 N-1 条内线
  static List<double> _evenSplits(int divisions) => [
    for (var i = 1; i < divisions; i++) i / divisions,
  ];
}
