import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/home_state_controller.dart';
import 'package:yunmeng/core/providers/riverpod/update_controller.dart';
import 'package:yunmeng/core/services/app_info_service.dart';
import 'package:yunmeng/pages/home/settings/setting_widgets.dart';
import 'package:yunmeng/shared/dialogs/update_dialog.dart';

/// 更多入口分组（移动端）
///
/// 移动端没有固定侧边栏，工具类功能统一收在本分组内。
/// 原「工具」中间页已撤并：云同步、回收站、在线翻译、帮助、开源许可五个入口
/// 直接列在这里，点一次即可到达，不再经过多余的跳转层。
/// 更新分组撤除后，当前版本与检查更新也收敛在开源许可入口之上。
class MoreSection extends ConsumerWidget {
  const MoreSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final updateState = ref.watch(updateProvider);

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
        // 当前版本与检查更新：更新分组撤除后收敛在这里，紧挨开源许可入口上方
        _buildVersionTile(updateState),
        _buildCheckNowTile(context, updateState),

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

  /// 当前版本与更新状态摘要
  ///
  /// 更新检查改为始终自动执行，因此不再存在「自动检查已关闭」的状态；
  /// 发现新版本时在副标题里直接点出最新版本号。
  Widget _buildVersionTile(UpdateState updateState) {
    final String version = AppInfoService.instance.displayVersion;
    // 发布接口返回的版本号可能为空，先判空再格式化，避免空串进入文案
    final String? latestRaw = updateState.latestVersion;
    final String latestLabel =
        latestRaw == null || latestRaw.isEmpty
            ? ''
            : AppInfoService.formatDisplayVersion(latestRaw);

    final String subtitle;
    if (updateState.hasUpdate) {
      subtitle = latestLabel.isEmpty
          ? '当前 v$version · 发现新版本'
          : '当前 v$version · 发现新版本 v$latestLabel';
    } else {
      subtitle = '当前 v$version · 未发现新版本';
    }

    return SettingTile(
      icon: Icons.info_outline,
      title: '当前版本',
      subtitle: subtitle,
    );
  }

  /// 手动检查更新
  ///
  /// 复用发布检查弹窗，与启动时的自动检查共用同一套升级逻辑。
  /// 发现新版本的红点只落在这个入口上：这里是真正能执行更新的位置，
  /// 挂到开源许可入口会让用户误以为许可页里有更新。
  Widget _buildCheckNowTile(BuildContext context, UpdateState updateState) {
    return SettingTile(
      icon: Icons.system_update_alt_rounded,
      title: '检查更新',
      subtitle: '立即向发布源查询最新版本，发现新版本可直接在弹窗内下载安装',
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (updateState.hasUpdate) ...[
            _buildUpdateDot(context),
            const SizedBox(width: 10),
          ],
          const Icon(Icons.chevron_right, size: 20),
        ],
      ),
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
    bool showUpdateDot = false,
  }) {
    return SettingTile(
      icon: page.icon,
      title: page.title,
      subtitle: subtitle,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 红点置于箭头前，提示该入口内存在可用更新
          if (showUpdateDot) ...[
            _buildUpdateDot(context),
            const SizedBox(width: 10),
          ],
          const Icon(Icons.chevron_right, size: 20),
        ],
      ),
      onTap: () => ref.read(homeStateProvider.notifier).setPage(page),
    );
  }

  /// 提示存在可用更新的红色圆点
  Widget _buildUpdateDot(BuildContext context) {
    return Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.error,
        shape: BoxShape.circle,
      ),
    );
  }
}