import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/image/image_params.dart';
import 'generation_params_notifier.dart';

typedef CanvasPromptText = ({String positive, String negative});

final resolvedCanvasPromptProvider =
    NotifierProvider<ResolvedCanvasPrompt, CanvasPromptText?>(
      ResolvedCanvasPrompt.new,
    );

/// 已展开的画布原词直接用于请求。用户改动提示词后，恢复普通画布展开规则。
class ResolvedCanvasPrompt extends Notifier<CanvasPromptText?> {
  static CanvasPromptText textOf(ImageParams params) =>
      (positive: params.prompt, negative: params.negativePrompt);

  @override
  CanvasPromptText? build() {
    ref.listen(generationParamsNotifierProvider.select(textOf), (_, next) {
      if (state != null && state != next) state = null;
    });
    return null;
  }

  void useResolved(ImageParams params) {
    state = textOf(params);
    ref
        .read(generationParamsNotifierProvider.notifier)
        .applyCreationParameters(params);
  }
}
