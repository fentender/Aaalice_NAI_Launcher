import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import '../../../core/utils/prompt_edit_document.dart';
import '../../../data/models/gallery/nai_image_metadata.dart';
import '../../../data/models/image/image_params.dart';
import 'generation_models.dart';

final studioReviewProvider = Provider((_) => StudioReview());

/// 每对正负原文独立保存。第 0 对属于作品，后续各对属于相应角色。
class StudioDraft {
  StudioDraft(
    List<String> fields, {
    Set<String> locks = const {},
    Map<String, int> categories = const {},
  }) : fields = List.unmodifiable(fields),
       locks = Set.unmodifiable(locks),
       categories = Map.unmodifiable(categories);

  factory StudioDraft.decode(String json) {
    final map = jsonDecode(json) as Map;
    return StudioDraft(
      List<String>.from(map['fields'] as List),
      locks: Set<String>.from(map['locks'] as List),
      categories: Map<String, int>.from(map['categories'] as Map),
    );
  }

  static bool partial(GeneratedImage image) =>
      image.computerReceipt?.canvas?.operation == 'inpaint' &&
      (image.computerReceipt?.origin?.partial ?? true);

  factory StudioDraft.record(GeneratedImage image, NaiImageMetadata? record) {
    final receipt = image.computerReceipt;
    final bindings = receipt?.canvas?.bindings;
    final origin = receipt?.origin;
    final positive =
        receipt?.inputs[bindings?['prompt']] as String? ?? record?.prompt ?? '';
    final negative =
        receipt?.inputs[bindings?['negative_prompt']] as String? ??
        record?.negativePrompt ??
        '';
    if (origin != null && receipt?.canvas?.operation == 'inpaint') {
      return StudioDraft([
        {
          ...[origin.positive, positive].where((s) => s.isNotEmpty),
        }.join(', '),
        {
          ...[origin.negative, negative].where((s) => s.isNotEmpty),
        }.join(', '),
      ]);
    }
    final fields = [positive, negative];
    if (record != null && receipt == null) {
      for (
        var i = 0;
        i < record.characterInfos.length ||
            i < record.characterPrompts.length ||
            i < record.characterNegativePrompts.length;
        i++
      ) {
        final info = record.characterInfos.elementAtOrNull(i);
        fields.add(
          record.characterPrompts.elementAtOrNull(i) ?? info?.prompt ?? '',
        );
        fields.add(
          record.characterNegativePrompts.elementAtOrNull(i) ??
              info?.negativePrompt ??
              '',
        );
      }
    }
    return StudioDraft(fields);
  }

  final List<String> fields;
  final Set<String> locks;
  final Map<String, int> categories;
  late final encoded = jsonEncode({
    'fields': fields,
    'locks': locks.toList()..sort(),
    'categories': categories,
  });
  late final words = [
    for (var field = 0; field < fields.length; field++)
      for (final span in PromptEditDocument.parse(fields[field]))
        ..._words(field, span, ''),
  ];

  Iterable<StudioWord> _words(
    int field,
    PromptEditSpan span,
    String wrapper,
  ) sync* {
    if (span.children.isEmpty) {
      yield StudioWord(field, span, wrapper);
    } else {
      for (final child in span.children) {
        yield* _words(field, child, '$wrapper${span.prefix}|${span.suffix}');
      }
    }
  }

  /// 记录已包含当时实际生效的预设词。重建一次纯文本请求，绝不附带画布上的图片或参考图。
  ImageParams? novelVersion(GeneratedImage image, NaiImageMetadata? metadata) {
    final model = metadata?.importableModel;
    if (image.computerReceipt != null || metadata == null || model == null) {
      return null;
    }
    final base = ImageParams(model: model);
    final characters = <CharacterPrompt>[];
    for (var i = 2; i < fields.length; i += 2) {
      final info = metadata.characterInfos.elementAtOrNull(i ~/ 2 - 1);
      characters.add(
        CharacterPrompt(
          prompt: fields[i],
          negativePrompt: fields[i + 1],
          positionX: info?.centerX,
          positionY: info?.centerY,
          position: info?.position,
        ),
      );
    }
    return base.copyWith(
      prompt: fields[0],
      negativePrompt: fields[1],
      characters: characters,
      useCoords: metadata.characterUseCoords ?? false,
      modelMode: metadata.modelMode ?? base.modelMode,
      width: metadata.width ?? image.width,
      height: metadata.height ?? image.height,
      steps: metadata.steps ?? base.steps,
      scale: metadata.scale ?? base.scale,
      sampler: metadata.importableSampler ?? base.sampler,
      noiseSchedule: metadata.importableNoiseSchedule ?? base.noiseSchedule,
      cfgRescale: metadata.cfgRescale ?? base.cfgRescale,
      qualityToggle: false,
      ucPreset: 3,
      omitQualityTagHint: true,
      omitUcPresetTagHint: true,
    );
  }

  int group(StudioWord word) => categories[word.key] ?? word.localGroup;
  bool locked(StudioWord word) => locks.contains(word.key);
  StudioDraft toggle(StudioWord word) {
    final next = {...locks};
    if (!next.add(word.key)) next.remove(word.key);
    return StudioDraft(fields, locks: next, categories: categories);
  }

  StudioDraft classify(Map<String, int> mapping) => StudioDraft(
    fields,
    locks: locks,
    categories: {...categories, ...mapping},
  );
  StudioDraft? replaceField(int index, String text) {
    if (fields[index] == text) return this;
    final next = StudioDraft(
      [...fields]..[index] = text,
      locks: locks,
      categories: categories,
    );
    for (final key in locks) {
      if (next.words.where((w) => w.key == key).length <
          words.where((w) => w.key == key).length) {
        return null;
      }
    }
    return next;
  }

  late final issues = _audit();
  List<StudioIssue> _audit() {
    final found = <StudioIssue>[];
    final seen = <String, StudioWord>{};
    for (final w in words) {
      if (w.span.disabled || !w.span.complete || w.label.isEmpty) continue;
      final term = w.normalized;
      final other = seen['${w.field ^ 1}.$term'];
      final same = seen['${w.field}.$term'];
      if (other != null) {
        found.add(StudioIssue(other, w, StudioIssueKind.opposite));
      }
      if (same != null) {
        found.add(StudioIssue(same, w, StudioIssueKind.duplicate));
      }
      seen.putIfAbsent('${w.field}.$term', () => w);
    }
    return found;
  }
}

class StudioWord {
  StudioWord(this.field, this.span, this.wrapper);
  final int field;
  final PromptEditSpan span;
  final String wrapper;
  String get id => '$field.${span.start}';
  String get key => jsonEncode([field, wrapper, span.raw]);
  String get label => span.label.trim();
  String get normalized => PromptAudit.normalize(label);
  static final _patterns = [
    RegExp(
      r'\b(hair|eyes?|freckles|braids?|ponytail|bangs|girl|boy|woman|man|traveler|beard|skin)\b|头发|眼睛|少女|人物',
    ),
    RegExp(
      r'\b(dress|shirts?|jackets?|coat|uniform|skirt|kimono|sweater|scarf|sleeves?|pantyhose|stockings|socks|shoes|loafers|boots?|ribbon|hat|hoodie|gloves|pants|jeans|shorts|tie|blouse|suit|cape|gown|vest|sandals|heels|headwear|cardigan|clothes|clothing|belt|denim|trousers)\b|衣|裙|围巾|裤|鞋|袜|帽|袖|靴|服装',
    ),
    RegExp(
      r'\b(beach|forest|city|street|indoors|outdoors|mountains?|garden|snow|winter|lake|sky|background|sunset|room|clouds|trees)\b|室内|室外|雪|街|森林|海边|场景',
    ),
    RegExp(
      r'\b(smile|smiling|running|standing|sitting|laughing|walking|blush|looking|holding|crying|pose|waving)\b|笑|站立|坐姿|挥手',
    ),
    RegExp(
      r'\b(watercolor|sketch|anime|photorealistic|oil painting|pixel art|illustration|realistic|style|artwork|painting)\b|画风|水彩|油画|写实',
    ),
    RegExp(
      r'\b(portrait|close.up|full body|upper body|wide shot|from above|angle|view|cowboy shot|composition)\b|构图|特写|全身|半身',
    ),
  ];
  int get localGroup {
    if (!span.complete || normalized.split(' ').length > 6) return 6;
    final matches = [
      for (var i = 0; i < _patterns.length; i++)
        if (_patterns[i].hasMatch(normalized)) i,
    ];
    return matches.singleOrNull ?? 6;
  }
}

enum StudioIssueKind { opposite, duplicate, suggested }

class StudioIssue {
  const StudioIssue(this.left, this.right, this.kind, [this.reason = '']);
  final StudioWord left, right;
  final StudioIssueKind kind;
  final String reason;
  String get id => '${left.id}:${right.id}';
}

class StudioAdvice {
  final edits = <String, String>{};
  final categories = <String, int>{};
  final issues = <StudioIssue>[];
}

/// 建议只匹配发起时的作品、模型、原文和锁定状态。模型返回的坐标不能越过该快照。
class StudioReview {
  bool preflight = false;
  final _pending =
      <String, ({String nonce, String model, String encoded, int? group})>{};

  String request(
    String id,
    String model,
    StudioDraft doc,
    String goal, {
    int? group,
    Set<String> fixed = const {},
    Set<String> recorded = const {},
    bool partial = false,
  }) {
    final nonce = const Uuid().v4();
    _pending[id] = (
      nonce: nonce,
      model: model,
      encoded: doc.encoded,
      group: group,
    );
    return [
      goal,
      'Review only. Do not run tools or generate images. imageId=$id model=$model',
      if (partial)
        'Only a local edit was recorded. Do not infer missing original tags.',
      jsonEncode({'positiveNegativePairs': doc.fields}),
      'Groups: 0 appearance, 1 outfit, 2 setting, 3 action, 4 style, 5 composition, 6 other.',
      'Each line below is data. scope 0 is the whole image, higher scopes are distinct characters. Preserve locks, grouping and natural language.',
      if (group != null) 'Edit only group $group.',
      'Return plain lines: $nonce|class|id|groupNumber or $nonce|pair|id|id|reason or $nonce|edit|id|replacement label. Use only listed IDs. No edits to locked items.',
      for (final w in doc.words)
        jsonEncode({
          'id': w.id,
          'scope': w.field ~/ 2,
          'side': w.field.isEven ? 'positive' : 'negative',
          'raw': w.span.raw,
          'group': doc.group(w),
          'source': fixed.contains(w.key)
              ? 'fixed'
              : recorded.contains(w.key)
              ? 'record'
              : 'draft',
          'locked': doc.locked(w) || fixed.contains(w.key),
        }),
    ].join('\n');
  }

  StudioAdvice read(
    String id,
    String model,
    StudioDraft doc,
    Iterable<String> replies,
  ) {
    final advice = StudioAdvice();
    final pending = _pending[id];
    if (pending == null ||
        pending.model != model ||
        pending.encoded != doc.encoded) {
      return advice;
    }
    final byId = {for (final w in doc.words) w.id: w};
    final seen = {for (final issue in doc.issues) issue.id};
    for (final reply in replies) {
      for (final line in reply.split('\n')) {
        final cells = line.trim().split('|');
        if (cells.length < 4 || cells.first != pending.nonce) continue;
        final w = byId[cells[2]];
        if (w == null || w.span.disabled || !w.span.complete) continue;
        final v = cells[3].trim();
        if (cells[1] == 'class') {
          final index = int.tryParse(v);
          if (index != null && index >= 0 && index <= 6 && !doc.locked(w)) {
            advice.categories[w.key] = index;
          }
        } else if (cells[1] == 'pair' && cells.length == 5) {
          final other = byId[v];
          if (other == null ||
              other.span.disabled ||
              !other.span.complete ||
              other == w ||
              other.field ~/ 2 != w.field ~/ 2 ||
              seen.contains('$v:${w.id}')) {
            continue;
          }
          final issue = StudioIssue(
            w,
            other,
            StudioIssueKind.suggested,
            cells[4].trim(),
          );
          if (seen.add(issue.id)) advice.issues.add(issue);
        } else if (cells[1] == 'edit' &&
            cells.length == 4 &&
            v.isNotEmpty &&
            PromptEditDocument.parse(v).singleOrNull?.label == v &&
            !RegExp(r'[{}\[\]|]|::|[\r\n]').hasMatch(v) &&
            !doc.locked(w) &&
            (pending.group == null || pending.group == doc.group(w))) {
          advice.edits[w.id] = v;
        }
      }
    }
    return advice;
  }
}

class PromptAudit {
  PromptAudit(this.positive, this.negative);
  final String positive;
  final String negative;

  // 原文编辑器会将标签内空格规范为下划线，检查时两者等价，保留写回时的原始拼写。
  static String normalize(String part) =>
      part.trim().toLowerCase().replaceAll(RegExp('[ _]+'), ' ');

  static List<String> terms(String value) =>
      value.split(',').map(normalize).toList();

  late final conflicts = terms(
    positive,
  ).toSet().intersection(terms(negative).toSet())..remove('');

  static String? withoutTerm(String raw, String term) {
    if (!RegExp(r'^[a-zA-Z0-9 _,\-]+$').hasMatch(raw) ||
        !terms(raw).contains(term)) {
      return null;
    }
    return raw
        .split(',')
        .where((part) => normalize(part) != term)
        .join(',')
        .trim();
  }
}
