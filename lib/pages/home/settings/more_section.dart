import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/providers/riverpod/home_state_controller.dart';
import 'package:yunmeng/core/services/app_info_service.dart';
import 'package:yunmeng/pages/home/settings/setting_widgets.dart';
import 'package:yunmeng/shared/dialogs/update_dialog.dart';

/// 更多入口分组（移动端）
///
/// 移动端没有固定侧边栏，工具类功能统一收在本分组内。
/// 原「工具」中间页已撤并：云同步、回收站、在线翻译、帮助、开源许可五个入口
/// 直接列在这里，点一次即可到达，不再经过多余的跳转层。
/// 版本信息不再单列：只在「检查更新」入口里承担查询与升级职责。
class MoreSection extends ConsumerWidget {
  const MoreSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SettingSectionCard(
      title: '更多',
      children: [
        _buildEntry(
          context,
          ref,
          HomePageEnum.cloudSync,
          subtitle: '通过 WebDAV 备份与恢复创作数据',
        ),
        _buildEntry(
          context,
          ref,
          HomePageEnum.recycle,
          subtitle: '查看并恢复已删除的作品与章节',
        ),
        _buildEntry(
          context,
          ref,
          HomePageEnum.translation,
          subtitle: 'Agnes 在线大模型翻译，译文缓存在本地',
        ),
        _buildEntry(
          context,
          ref,
          HomePageEnum.help,
          subtitle: '使用指南与常见问题解答',
        ),
        // 检查更新：唯一的版本相关入口，查询与升级都在这里
        _buildCheckNowTile(context),

        // 开源许可：只承载协议说明与依赖清单，不再承担版本检查职责
        _buildEntry(
          context,
          ref,
          HomePageEnum.about,
          subtitle: '项目协议、直接依赖与完整第三方许可清单',
        ),
      ],
    );
  }

  /// 手动检查更新
  ///
  /// 复用发布检查弹窗，与启动时的自动检查共用同一套升级逻辑。
  /// 版本号只在弹窗内呈现，入口本身不再显示当前版本，也不叠加更新红点。
  Widget _buildCheckNowTile(BuildContext context) {
    return SettingTile(
      icon: Icons.system_update_alt_rounded,
      title: '检查更新',
      subtitle: '立即向发布源查询最新版本，发现新版本可直接在弹窗内下载安装',
      trailing: const Icon(Icons.chevron_right, size: 20),
      onTap: () => UpdateDialog.show(
        context,
        currentVersion: AppInfoService.instance.version,
      ),
    );
  }

  /// 构建单个入口项
  ///
  /// 图标与名称直接取自页面枚举，保证与其他入口的展示保持一致。
  Widget _buildEntry(
    BuildContext context,
    WidgetRef ref,
    HomePageEnum page, {
    required String subtitle,
  }) {
    return SettingTile(
      icon: page.icon,
      title: page.title,
      subtitle: subtitle,
      trailing: const Icon(Icons.chevron_right, size: 20),
      onTap: () => ref.read(homeStateProvider.notifier).setPage(page),
    );
  }
}