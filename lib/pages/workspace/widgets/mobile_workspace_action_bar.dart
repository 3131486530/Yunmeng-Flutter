import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/workspace_controller.dart';
import 'package:yunmeng/core/providers/riverpod/workspace_slice.dart';
import 'package:yunmeng/core/providers/workspace_provider.dart';
import 'mobile_workspace_app_bar.dart';

/// 移动端顶栏操作区：撤销/恢复按钮与章节、设定槽位
///
/// 槽位标题、未保存标记与按钮禁用态都是工作区实例上的原地赋值字段。
/// 标题改名靠数据修订号感知，未保存标记与按钮禁用态分别由
/// [WorkspaceProvider.tabSavedStateNotifier] 与
/// [WorkspaceProvider.editHistoryNotifier] 驱动，
/// 再加上槽位与当前标签身份的身份切片，已覆盖全部刷新来源，
/// 因此不再全量订阅工作区：保存、查找刷新、搜索结果分批到达等通知
/// 不会重建这条顶栏。
class MobileWorkspaceActionBar extends ConsumerWidget {
  const MobileWorkspaceActionBar({
    super.key,
    required this.onBack,
    required this.onContents,
    this.isContentsSelected = false,
  });

  /// 返回书架
  final VoidCallback onBack;

  /// 打开目录卡片
  final VoidCallback onContents;

  /// 目录卡片是否已打开
  final bool isContentsSelected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watchWorkspaceSlice(
      (workspace) => (
        workspace?.dataStamp ?? 0,
        workspace?.currentTab?.id,
        workspace?.chapterSlotTab?.id,
        workspace?.settingSlotTab?.id,
      ),
    );
    final workspace = ref.read(workspaceStateProvider).instance;
    // 监听专用的历史与保存状态通知器，仅刷新撤销/恢复按钮的禁用态与槽位未保存标记
    return ListenableBuilder(
      listenable: workspace.editHistoryNotifier,
      builder: (context, _) => ListenableBuilder(
        listenable: workspace.tabSavedStateNotifier,
        builder: (context, _) {
          final chapterTab = workspace.chapterSlotTab;
          final settingTab = workspace.settingSlotTab;
          final currentTab = workspace.currentTab;

          return MobileWorkspaceAppBar(
            onBack: onBack,
            onUndo: workspace.undo,
            onRedo: workspace.redo,
            canUndo: workspace.canUndo,
            canRedo: workspace.canRedo,
            onContents: onContents,
            isContentsSelected: isContentsSelected,
            // 章节槽位（含章节历史备份预览）
            chapterSlot: chapterTab == null
                ? null
                : (
                    title: chapterTab.title,
                    isActive: currentTab?.id == chapterTab.id,
                    isModified: chapterTab.isModified,
                  ),
            // 设定槽位（含设定项历史备份预览）
            settingSlot: settingTab == null
                ? null
                : (
                    title: settingTab.title,
                    isActive: currentTab?.id == settingTab.id,
                    isModified: settingTab.isModified,
                  ),
            onSwitchChapter: chapterTab == null
                ? null
                : () => workspace.switchToTabById(chapterTab.id),
            onSwitchSetting: settingTab == null
                ? null
                : () => workspace.switchToTabById(settingTab.id),
          );
        },
      ),
    );
  }
}
