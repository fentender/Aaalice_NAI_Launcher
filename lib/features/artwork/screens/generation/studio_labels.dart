import '../../../../l10n/app_localizations.dart';
import '../../../prompt/domain/studio_taxonomy.dart';

extension StudioLabels on AppLocalizations {
  String groupName(StudioCategory group) => switch (group) {
    StudioCategory.appearance => studio_group_appearance,
    StudioCategory.outfit => studio_group_outfit,
    StudioCategory.setting => studio_group_setting,
    StudioCategory.action => studio_group_action,
    StudioCategory.style => studio_group_style,
    StudioCategory.composition => studio_group_composition,
    StudioCategory.other => studio_other,
  };

  String sectionName(StudioSection section) => switch (section) {
    StudioSection.hair => studio_section_hair,
    StudioSection.color => studio_section_color,
    StudioSection.eyes => studio_section_eyes,
    StudioSection.features => studio_section_features,
    StudioSection.outfits => studio_section_outfits,
    StudioSection.tops => studio_section_tops,
    StudioSection.bottoms => studio_section_bottoms,
    StudioSection.footwear => studio_section_footwear,
    StudioSection.accessories => studio_section_accessories,
    StudioSection.nature => studio_section_nature,
    StudioSection.town => studio_section_town,
    StudioSection.indoors => studio_section_indoors,
    StudioSection.sky => studio_section_sky,
    StudioSection.backdrop => studio_section_backdrop,
    StudioSection.pose => studio_section_pose,
    StudioSection.hands => studio_section_hands,
    StudioSection.gaze => studio_section_gaze,
    StudioSection.expression => studio_section_expression,
    StudioSection.activity => studio_section_activity,
    StudioSection.medium => studio_section_medium,
    StudioSection.lighting => studio_section_lighting,
    StudioSection.palette => studio_section_palette,
    StudioSection.effects => studio_section_effects,
    StudioSection.framing => studio_section_framing,
    StudioSection.angle => studio_section_angle,
    StudioSection.focus => studio_section_focus,
    StudioSection.layout => studio_section_layout,
  };
}
