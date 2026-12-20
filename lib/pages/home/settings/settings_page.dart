import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/home_state_controller.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/pages/home/settings/appearance_section.dart';
import 'package:yunmeng/pages/home/settings/data_management_section.dart';
import 'package:yunmeng/pages/home/settings/more_section.dart';
import 'package:yunmeng/pages/home/settings/startup_section.dart';

/// 全局设置页面
///
/// 包含以下分组：
/// - 外观：配色方案、界面字体、界面字号与界面文字颜色
/// - 启动与恢复：启动时打开上次编辑的作品、打开作品时恢复章节与设定
/// - 数据管理：数据目录、缓存目录、备份目录、重置统计、清除备份
/// - 更多：云同步、回收站、在线翻译、帮助、当前版本与检查更新、开源许可
///
/// 更新检查已改为始终自动执行，因此不再单列更新分组。
class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = Theme.of(context).colorScheme;
    // 左右边距：移动端屏幕较窄，收窄留白以提升内容占比
    final double horizontalPadding = 20;
    final double topPadding = 16;

    return ListView(
      padding: EdgeInsets.fromLTRB(horizontalPadding, topPadding, horizontalPadding, 40),
      children: [
        // 页面标题
        _buildPageHeader(context, colorScheme, ref),
        const SizedBox(height: 28),

        // 外观设置分组
        const AppearanceSection(),
        const SizedBox(height: 20),

        // 启动与恢复设置分组
        const StartupSection(),
        const SizedBox(height: 20),

        // 数据管理分组
        const DataManagementSection(),

        // 更多入口分组
        // 移动端没有固定侧边栏，工具与关于入口统一收在这里
        const SizedBox(height: 20),
        const MoreSection(),
      ],
    );
  }

  /// 构建页面顶部标题区域
  ///
  /// 设置页作为子页面从书架右上角进入，标题左侧提供返回入口
  Widget _buildPageHeader(
    BuildContext context,
    ColorScheme colorScheme,
    WidgetRef ref,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            IconButton(
              icon: const Icon(Icons.arrow_back_rounded),
              tooltip: '返回书架',
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              color: colorScheme.onSurfaceVariant,
              onPressed: () =>
                  ref.read(homeStateProvider.notifier).backToRootPage(),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '全局设置',
                style: context.headlineMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                  letterSpacing: 0.2,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          '外观、启动与恢复、数据管理与工具入口',
          style: context.bodyMedium?.copyWith(
            color: colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
          ),
        ),
      ],
    );
  }
}
