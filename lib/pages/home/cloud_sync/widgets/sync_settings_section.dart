import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yunmeng/core/providers/riverpod/cloud_sync_controller.dart';
import 'package:yunmeng/pages/home/settings/setting_widgets.dart';

/// 云同步 - 同步设置分组
///
/// 自动同步已取消全部开关：连上云盘即按固定 15 分钟间隔执行，
/// 不区分网络类型，想暂停后台同步只能断开连接。分组只说明间隔、下次执行时间
/// 与同步范围，让用户知道什么时候会再同步、同步的又是哪些数据。
class SyncSettingsSection extends ConsumerStatefulWidget {
  const SyncSettingsSection({super.key});

  @override
  ConsumerState<SyncSettingsSection> createState() =>
      _SyncSettingsSectionState();
}

/// 同步设置分组的展示状态
///
/// 只持有刷新用的定时器，间隔、计划时间等一律取自 [CloudSyncState]，
/// 不在这里复制同步状态，避免出现两份口径
class _SyncSettingsSectionState extends ConsumerState<SyncSettingsSection> {
  /// 倒计时刷新定时器
  ///
  /// 下次同步时间随时间推移在变，只在状态变化时重建的话数字会停在原处，
  /// 看起来像不再倒计时；按分钟展示，30 秒刷一次足够，不必每秒重建整张卡片
  Timer? _ticker;

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  /// 按当前是否有计划时间启停刷新
  void _syncTicker({required bool hasSchedule}) {
    if (!hasSchedule) {
      _ticker?.cancel();
      _ticker = null;
      return;
    }
    _ticker ??= Timer.periodic(const Duration(seconds: 30), (_) {
      if (!mounted) return;
      setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(cloudSyncProvider);
    final nextAt = state.nextAutoSyncAt;
    _syncTicker(hasSchedule: nextAt != null);

    return SettingSectionCard(
      title: '同步设置',
      children: [
        _buildIntervalTile(state, nextAt),
        _buildScopeTile(),
      ],
    );
  }

  /// 同步间隔：固定值，仅作说明，不提供选择
  ///
  /// 只说「每 15 分钟一次」用户不知道下一轮离现在还有多久，刚改完内容时
  /// 也没法判断要不要手动点一次，因此把下次执行时间一并写出来
  Widget _buildIntervalTile(CloudSyncState state, DateTime? nextAt) {
    final base = '固定每 ${state.syncIntervalMinutes} 分钟同步一次，不可调整';
    final hint = _nextRunHint(nextAt);
    return SettingTile(
      icon: Icons.timer_outlined,
      title: '同步间隔',
      subtitle: hint == null ? base : '$base\n$hint',
    );
  }

  /// 同步范围：说明哪些数据会被上传
  ///
  /// 云同步按逻辑文件逐个比对，覆盖的不只是书稿正文；写清范围可以避免
  /// 用户以为「只备份了文字」，也能解释为什么换机后设置与书架都对得上
  Widget _buildScopeTile() {
    return const SettingTile(
      icon: Icons.folder_outlined,
      title: '同步范围',
      subtitle: '书籍、卷与章节、设定与分组、统计、词典与主题、'
          '应用设置与杂项偏好、工作台会话与自定义颜色；'
          '翻译缓存按需单独备份',
    );
  }

  /// 下次自动同步的提示文案
  ///
  /// 返回 null 表示当前没有在跑的周期计时（未连接、限流冷却中或应用在后台），
  /// 此时不给倒计时，避免展示一个不会被兑现的时间点
  String? _nextRunHint(DateTime? nextAt) {
    if (nextAt == null) return null;
    final left = nextAt.difference(DateTime.now());
    if (left.isNegative || left.inSeconds < 60) return '下次同步：即将开始';
    final minutes = (left.inSeconds / 60).ceil();
    return '下次同步：约 $minutes 分钟后';
  }
}