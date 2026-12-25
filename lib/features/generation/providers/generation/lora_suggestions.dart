import '../../../../infrastructure/gateway/local_model_resource.dart';
import '../../../../infrastructure/gateway/local_composition.dart';
import '../../../creation/domain/creation_parameters.dart';

/// 一次条件编辑中的可选建议。关闭弹窗即丢弃，确认后只写入用户点选的字段。
final class LoraSuggestions {
  LoraSuggestions(
    Iterable<LocalModelResource> resources,
    this._parameters, {
    Iterable<LocalConditionOption> options = const [],
  }) : _byId = {
         for (final resource in resources)
           if (resource.recommendations case final tips?) resource.id: tips,
       } {
    for (final option in options) {
      if (_byId[option.resourceId] case final recommendations?) {
        _byId[option.id] = recommendations;
      }
    }
  }

  final Map<String, LoraRecommendations> _byId;
  final CreationParameters? _parameters;
  final _triggers = <(String, String)>{};
  final _owners = <String, String>{};

  LoraRecommendations? forLora(String id) => _byId[id];

  bool hasTrigger(String id, String phrase) => _triggers.contains((id, phrase));

  void toggleTrigger(String id, String phrase) {
    final key = (id, phrase);
    if (!_triggers.add(key)) _triggers.remove(key);
  }

  bool canUse(String field, Object value) {
    final parameters = _parameters;
    return parameters != null &&
        !parameters.locks.contains(parameters.lockKey(field)) &&
        parameters.valid(field, value);
  }

  bool selected(String id, String field) => _owners[field] == id;

  // 同一采样参数最多采用一份建议，切换时同步取消前一个 LoRA 的选择。
  void toggleParameter(String id, String field) {
    if (selected(id, field)) {
      _owners.remove(field);
    } else {
      _owners[field] = id;
    }
  }

  void selectParameters(String id) {
    for (final entry in _byId[id]!.parameters.entries) {
      if (canUse(entry.key, entry.value)) _owners[entry.key] = id;
    }
  }

  void remove(String id) {
    _triggers.removeWhere((entry) => entry.$1 == id);
    _owners.removeWhere((_, owner) => owner == id);
  }

  CreationParameters? get appliedParameters => _owners.isEmpty
      ? null
      : _parameters!.change({
          for (final MapEntry(key: field, value: id) in _owners.entries)
            field: _byId[id]!.parameters[field]!,
        });

  bool get hasTriggers => _triggers.isNotEmpty;

  String withTriggers(String prompt, Iterable<LocalLora> ordered) {
    final seen = prompt.split(',').map((word) => word.trim()).toSet();
    final added = [
      for (final lora in ordered)
        for (final (id, phrase) in _triggers)
          if (id == lora.id)
            for (final word in phrase.split(',').map((word) => word.trim()))
              if (word.isNotEmpty && seen.add(word)) word,
    ];
    if (added.isEmpty) return prompt;
    return [...added, if (prompt.isNotEmpty) prompt].join(', ');
  }
}
