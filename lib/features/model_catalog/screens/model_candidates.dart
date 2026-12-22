import 'package:flutter/material.dart';
import '../../../core/constants/api_constants.dart';
import '../../../shared/utils/localization_extension.dart';
import '../model_recommendations.dart';
import '../model_selection.dart';
import 'model_showroom.dart';
import 'showroom_sample.dart';

/// 卡片随本轮目标失效，异步使用仍通过来源的确认和保存流程。
class ModelCandidates extends StatefulWidget {
  const ModelCandidates({
    super.key,
    required this.items,
    required this.current,
    required this.apply,
    required this.selected,
    required this.cloudModel,
    required this.close,
  });
  final List<SuggestedModel> items;
  final bool Function() current;
  final ApplyModel apply;
  final String? selected;
  final String cloudModel;
  final VoidCallback close;
  @override
  State<ModelCandidates> createState() => _ModelCandidatesState();
}

class _ModelCandidatesState extends State<ModelCandidates> {
  bool applying = false;

  Future<void> choose(String id) async {
    if (applying || !widget.current()) return;
    setState(() => applying = true);
    final cloud = ImageModels.supportedModels.contains(id);
    final selected = cloud ? '' : id;
    try {
      if (await widget.apply(
        context,
        selected,
        cloud ? id : widget.cloudModel,
      )) {
        await recordModelUse(selected);
        if (mounted) widget.close();
      }
    } finally {
      if (mounted) setState(() => applying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.current()) return const SizedBox.shrink();
    final l = context.l10n;
    return SizedBox(
      height: 112,
      child: ListView.builder(
        itemCount: widget.items.length,
        scrollDirection: Axis.horizontal,
        itemBuilder: (context, index) {
          final item = widget.items[index], m = item.model;
          final time = m.averageMs;
          return SizedBox(
            width: MediaQuery.sizeOf(context).width.clamp(220, 340) - 42,
            child: Card(
              child: Row(
                children: [
                  if (item.sample case final sample?)
                    SizedBox(
                      width: 62,
                      height: 88,
                      child: ShowroomSample(sample),
                    ),
                  Expanded(
                    child: InkWell(
                      onTap: () => openModelShowroom(
                        context,
                        current: widget.selected,
                        cloudModel: widget.cloudModel,
                        apply: widget.apply,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: SingleChildScrollView(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                m.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              Text(
                                time == null
                                    ? l.showroom_unmeasured
                                    : l.showroom_average(
                                        (time / 1000).toStringAsFixed(1),
                                      ),
                                style: const TextStyle(fontSize: 12),
                              ),
                              Text(
                                item.reason,
                                style: const TextStyle(fontSize: 12),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: applying ? null : () => choose(m.id),
                    child: Text(l.showroom_choose),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
