import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../artwork/canvas_prompt_state.dart';
import '../../../artwork/studio_draft.dart';
import '../../data/models/image/image_params.dart';
import 'generation_params_notifier.dart';

typedef CanvasPromptText = ({String? positive, String? negative});

final resolvedCanvasPromptProvider =
    NotifierProvider<ResolvedCanvasPrompt, CanvasPromptText>(
      ResolvedCanvasPrompt.new,
    );

/// 正负词分别记录已展开的原文。编辑一侧时，另一侧仍直接用于请求。
class ResolvedCanvasPrompt extends Notifier<CanvasPromptText> {
  static CanvasPromptText _textOf(ImageParams params) =>
      (positive: params.prompt, negative: params.negativePrompt);

  @override
  CanvasPromptText build() {
    ref.listen(generationParamsNotifierProvider.select(_textOf), (_, next) {
      state = (
        positive: state.positive == next.positive ? state.positive : null,
        negative: state.negative == next.negative ? state.negative : null,
      );
    });
    return (positive: null, negative: null);
  }

  /// 回执未绑定的字段保留当前内容和展开状态。空字符串表示明确清空。
  void usePrompt({
    required String? positive,
    required String? negative,
    required bool resolved,
  }) {
    final params = ref.read(generationParamsNotifierProvider);
    state = (
      positive: positive == null
          ? state.positive
          : (resolved ? positive : null),
      negative: negative == null
          ? state.negative
          : (resolved ? negative : null),
    );
    ref
        .read(generationParamsNotifierProvider.notifier)
        .applyCreationParameters(
          params.copyWith(
            prompt: positive ?? params.prompt,
            negativePrompt: negative ?? params.negativePrompt,
          ),
        );
  }

  void checkReplacement({String? positive, String? negative}) {
    final result = ref
        .read(canvasPromptProvider.notifier)
        .checkPromptsEdit(positive: positive, negative: negative);
    if (result.violation case final violation?) {
      throw LockedTermsException(violation);
    }
  }
}
