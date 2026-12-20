import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/services/writing_stats_service.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/core/utils/word_count_utils.dart';
import 'package:yunmeng/shared/widgets/widgets.dart';

import 'stats_line_chart.dart';
import 'package:yunmeng/core/theme/qw_theme_extension.dart';

/// 速度与时长卡片
///
/// 「速度」按每小时键盘字数计（粘贴字数不计入，避免粘贴把速度拉爆），
/// 「时长」按分钟计的当日码字时长；两档共用同一份按天统计。
class SpeedDurationCard extends StatelessWidget {
  const SpeedDurationCard({
    required this.stats,
    required this.tabLabels,
    required this.tabIndex,
    required this.onTabChanged,
    required this.rangeLabels,
    required this.rangeIndex,
    required this.onRangeChanged,
    this.tooltip,
    super.key,
  });

  /// 已按当前区间切好的每日统计（按日期升序）
  final List<DailyStat> stats;

  /// 视图标签（速度/时长）
  final List<String> tabLabels;

  /// 当前视图下标
  final int tabIndex;

  /// 视图切换回调
  final ValueChanged<int> onTabChanged;

  /// 区间选项文案（近 7 天/近 30 天）
  final List<String> rangeLabels;

  /// 当前区间下标
  final int rangeIndex;

  /// 区间切换回调
  final ValueChanged<int> onRangeChanged;

  /// 标题右侧的说明文案
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final points = _buildPoints();
    final bool hasData = stats.any((stat) => stat.durationSeconds > 0);
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  '速度与时长',
                  style: context.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                if (tooltip != null) ...[
                  const SizedBox(width: 4),
                  CursorTooltipTarget(
                    showTooltip: true,
                    tooltipContent: Text(tooltip!, style: context.bodySmall),
                    child: Icon(
                      Icons.info_outline_rounded,
                      size: 14,
                      color: context.iconTintOr(colorScheme.onSurfaceVariant),
                    ),
                  ),
                ],
                const Spacer(),
                SizedBox(
                  width: 112,
                  child: SegmentedControl(
                    labels: tabLabels,
                    selectedIndex: tabIndex,
                    height: 28,
                    onChanged: onTabChanged,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                const Spacer(),
                SizedBox(
                  width: 92,
                  child: CustomDropdown(
                    width: 92,
                    height: 28,
                    value: rangeLabels[rangeIndex],
                    items: [
                      for (final label in rangeLabels)
                        DropdownItem(displayText: label, value: label),
                    ],
                    onChanged: (value) {
                      final int index = rangeLabels.indexOf(value);
                      if (index >= 0) onRangeChanged(index);
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              _buildCaption(),
              style: context.bodySmall?.copyWith(
                fontSize: 11,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            if (!hasData)
              SizedBox(
                height: 150,
                child: Center(
                  child: Text(
                    '这个区间还没有记录码字时长',
                    style: context.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              )
            else
              StatsLineChart(
                points: points,
                lineColor:
                    tabIndex == 0 ? colorScheme.primary : colorScheme.tertiary,
                unit: tabIndex == 0 ? '字/时' : '分钟',
                valueLabel: tabIndex == 0 ? '速度' : '时长',
                valueFormatter: _formatAxis,
                tooltipValueFormatter: _formatTooltip,
              ),
          ],
        ),
      ),
    );
  }

  /// 按当前视图生成折线数据点
  List<ChartPoint> _buildPoints() {
    return stats.map((stat) {
      final label = '${stat.date.month}/${stat.date.day}';
      if (tabIndex == 0) {
        // 速度：每小时键盘字数，没时长的日子记 0，不参与平均
        final int seconds = stat.durationSeconds;
        final int speed =
            seconds > 0 ? (stat.typedWords * 3600 / seconds).round() : 0;
        return ChartPoint(label: label, value: speed);
      }
      return ChartPoint(label: label, value: stat.durationSeconds);
    }).toList();
  }

  /// 图表上方结论行
  String _buildCaption() {
    if (stats.isEmpty) return '暂无数据';
    var totalTyped = 0;
    var totalSeconds = 0;
    var activeDays = 0;
    for (final stat in stats) {
      totalTyped += stat.typedWords;
      totalSeconds += stat.durationSeconds;
      if (stat.durationSeconds > 0) activeDays++;
    }
    if (tabIndex == 0) {
      final int averageSpeed =
          totalSeconds > 0 ? (totalTyped * 3600 / totalSeconds).round() : 0;
      return '平均 $averageSpeed 字/时'
          ' · 键盘 ${WordCountUtils.formatWordCountShort(totalTyped, wanThreshold: 100000)} 字'
          ' · 有时长 $activeDays 天';
    }
    final int averageSeconds = activeDays > 0 ? totalSeconds ~/ activeDays : 0;
    return '合计 ${_formatMinutes(totalSeconds)}'
        ' · 日均 ${_formatMinutes(averageSeconds)}'
        ' · 有效 $activeDays 天';
  }

  /// 纵轴刻度：速度直接显示数字，时长按秒换算成分钟/小时
  String _formatAxis(int value) {
    if (tabIndex == 0) return '$value';
    if (value >= 3600) {
      final hours = value / 3600.0;
      return '${hours.toStringAsFixed(1).replaceAll(RegExp(r'\.0$'), '')}h';
    }
    if (value < 60) return '${value}s';
    return '${value ~/ 60}m';
  }

  /// 悬浮提示：不足 1 分钟保留秒，其余和结论行同口径
  String _formatTooltip(int value) {
    if (tabIndex == 0) return '$value 字/时';
    if (value < 60) return '$value 秒';
    return _formatMinutes(value);
  }

  /// 秒 -> "X 时 Y 分" / "Y 分" / "不足 1 分"
  String _formatMinutes(int seconds) {
    if (seconds <= 0) return '0 分';
    final hours = seconds ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;
    if (hours > 0) return '$hours 时 $minutes 分';
    if (minutes == 0) return '不足 1 分';
    return '$minutes 分';
  }
}