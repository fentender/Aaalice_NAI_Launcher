/// 数字是草稿、词库键和助手协议中的稳定身份，声明顺序只决定显示顺序。
enum StudioCategory {
  appearance(0),
  outfit(1),
  setting(2),
  action(3),
  style(4),
  composition(5),
  other(6);

  const StudioCategory(this.id);
  final int id;
  static final byId = {for (final category in values) category.id: category};
  static String get protocol =>
      values.map((category) => '${category.id} ${category.name}').join(', ');
}

enum StudioSection {
  hair(StudioCategory.appearance),
  color(StudioCategory.appearance),
  eyes(StudioCategory.appearance),
  features(StudioCategory.appearance),
  outfits(StudioCategory.outfit),
  tops(StudioCategory.outfit),
  bottoms(StudioCategory.outfit),
  footwear(StudioCategory.outfit),
  accessories(StudioCategory.outfit),
  nature(StudioCategory.setting),
  town(StudioCategory.setting),
  indoors(StudioCategory.setting),
  sky(StudioCategory.setting),
  backdrop(StudioCategory.setting),
  pose(StudioCategory.action),
  hands(StudioCategory.action),
  gaze(StudioCategory.action),
  expression(StudioCategory.action),
  activity(StudioCategory.action),
  medium(StudioCategory.style),
  lighting(StudioCategory.style),
  palette(StudioCategory.style),
  effects(StudioCategory.style),
  framing(StudioCategory.composition),
  angle(StudioCategory.composition),
  focus(StudioCategory.composition),
  layout(StudioCategory.composition);

  const StudioSection(this.category);
  final StudioCategory category;
}
