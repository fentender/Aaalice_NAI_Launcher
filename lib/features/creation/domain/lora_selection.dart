import '../../../infrastructure/gateway/local_composition.dart';

/// 用户的编辑选择。暂停只影响这次生成，不改变强度和顺序。
final class LoraSelection {
  const LoraSelection(this.configuration, {this.enabled = true});

  factory LoraSelection.fromJson(Map data) =>
      LoraSelection(LocalLora.fromJson(data), enabled: data['enabled'] as bool);

  final LocalLora configuration;
  final bool enabled;

  String get id => configuration.id;
  num get modelStrength => configuration.model;
  num? get clipStrength => configuration.clip;

  Map<String, Object> toJson() => {
    ...configuration.toJson(),
    'enabled': enabled,
  };
}

/// 同一个版本或画布各自持有一份按配对和业务底模区分的选择。
final class LoraMemory {
  const LoraMemory() : _byPairing = const {};

  LoraMemory.fromJson(Map data)
    : _byPairing = {
        for (final pairing in data.entries)
          pairing.key as String: Map<String, List<LoraSelection>>.unmodifiable({
            for (final model in (pairing.value as Map).entries)
              model.key as String: List<LoraSelection>.unmodifiable(
                (model.value as List).cast<Map>().map(LoraSelection.fromJson),
              ),
          }),
      };

  const LoraMemory._(this._byPairing);

  final Map<String, Map<String, List<LoraSelection>>> _byPairing;
  bool get isEmpty => _byPairing.isEmpty;

  List<LoraSelection>? remembered(String pairing, String model) =>
      _byPairing[pairing]?[model];

  List<LoraSelection> selections(String pairing, String model) =>
      remembered(pairing, model) ?? const [];

  LoraMemory remember(
    String pairing,
    String model,
    List<LoraSelection> selections,
  ) {
    final ids = <String>{};
    for (final item in selections) {
      if (!ids.add(item.id)) throw FormatException(item.id);
    }
    return LoraMemory._({
      ..._byPairing,
      pairing: {...?_byPairing[pairing], model: List.unmodifiable(selections)},
    });
  }

  Map<String, Object> toJson() => {
    for (final MapEntry(key: pairing, value: models) in _byPairing.entries)
      pairing: {
        for (final MapEntry(key: model, value: items) in models.entries)
          model: items.map((item) => item.toJson()).toList(),
      },
  };
}

extension SelectedLoras on Iterable<LoraSelection> {
  List<LoraSelection> withPublishedResources(LocalComposition? capability) => [
    for (final selected in this)
      if (capability?.loras[selected.id] case final option?
          when selected.configuration.resourceVersion == null &&
              option.resourceVersion != null)
        LoraSelection(
          LocalLora(
            selected.id,
            selected.modelStrength,
            selected.clipStrength,
            resourceId: option.resourceId,
            resourceVersion: option.resourceVersion,
          ),
          enabled: selected.enabled,
        )
      else
        selected,
  ];

  LocalConditions forConditions(LocalConditions conditions) => LocalConditions(
    references: conditions.references,
    loras: List.unmodifiable([
      for (final item in this)
        if (item.enabled) item.configuration,
    ]),
    upscaler: conditions.upscaler,
    upscaleInputs: conditions.upscaleInputs,
  );

  /// 旧综合编辑器只编辑启用项，暂停的选择仍保留在原来的位置。
  List<LoraSelection> replaceEnabled(Iterable<LocalLora> loras) {
    final active = loras.map(LoraSelection.new).toList();
    final activeIds = active.map((item) => item.id).toSet();
    var next = 0;
    final result = <LoraSelection>[];
    for (final selection in this) {
      if (!selection.enabled) {
        if (!activeIds.contains(selection.id)) result.add(selection);
      } else if (next < active.length) {
        result.add(active[next++]);
      }
    }
    return [...result, ...active.skip(next)];
  }
}
