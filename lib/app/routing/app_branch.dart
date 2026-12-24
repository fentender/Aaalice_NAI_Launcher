import 'package:flutter/widgets.dart';

import '../../features/settings/shortcuts/default_shortcuts.dart';

/// Stateful shell branches in route-tree order.
enum AppBranch {
  generation,
  localGallery,
  onlineGallery,
  settings,
  promptConfig,
  statistics,
  tagLibrary,
  creation,
}

/// Branches whose widget state remains mounted while another branch is active.
const Set<AppBranch> keptAliveAppBranches = {
  AppBranch.generation,
  AppBranch.localGallery,
  AppBranch.onlineGallery,
  AppBranch.settings,
  AppBranch.promptConfig,
  AppBranch.statistics,
  AppBranch.tagLibrary,
  AppBranch.creation,
};

/// Global navigation shortcuts and their destination branches.
const Map<String, AppBranch> globalNavigationShortcutBranches = {
  ShortcutIds.navigateToGeneration: AppBranch.generation,
  ShortcutIds.navigateToLocalGallery: AppBranch.localGallery,
  ShortcutIds.navigateToOnlineGallery: AppBranch.onlineGallery,
  ShortcutIds.navigateToSettings: AppBranch.settings,
  ShortcutIds.navigateToRandomConfig: AppBranch.promptConfig,
  ShortcutIds.navigateToStatistics: AppBranch.statistics,
  ShortcutIds.navigateToTagLibrary: AppBranch.tagLibrary,
};

/// Compact navigation keeps the four highest-frequency destinations visible.
/// Every other branch is represented by the labelled “more” destination.
const List<AppBranch> mobileNavigationBranches = [
  AppBranch.generation,
  AppBranch.creation,
  AppBranch.localGallery,
  AppBranch.tagLibrary,
];

const int mobileMoreNavigationIndex = 4;

int mobileNavigationIndexForBranch(int branchIndex) {
  if (branchIndex == AppBranch.onlineGallery.index) {
    return mobileNavigationBranches.indexOf(AppBranch.localGallery);
  }
  final index = mobileNavigationBranches.indexWhere(
    (branch) => branch.index == branchIndex,
  );
  return index < 0 ? mobileMoreNavigationIndex : index;
}

/// 分支保留其子页面历史，但不恢复切走之前打开的局部弹层。
void dismissBranchPopupRoutes(NavigatorState? navigator) {
  navigator?.popUntil((route) => route is! PopupRoute<dynamic>);
}
