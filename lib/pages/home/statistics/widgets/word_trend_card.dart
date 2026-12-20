import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/services/writing_stats_service.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/core/utils/word_count_utils.dart';
import 'package:yunmeng/shared/widgets/widgets.dart';

import 'stats_bar_chart.dart';
import 'stats_line_chart.dart';
import 'package:yunmeng/core/theme/qw_theme_extension.dart';

/// 字数趋势卡片
///
/// 三档视图共用同一份按天统计：
/// - 码字：每天净增字数
/// - 变化：当天比前一天多写/少写多少（负值向下画）
/// - 总字数：区间内累计字数
/// 右上角切换近 7 天/近 30 天，区间由页面切片后传入。
class WordTrendCard extends StatelessWidget {
  const WordTrendCard({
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

  /// 视图标签（码字/变化/总字数）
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
    final int total = stats.fold(0, (sum, stat) => sum + stat.wordsAdded);
    final bool hasWords = total != 0;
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
                  '字数趋势',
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
                  width: 168,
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
              _buildCaption(total),
              style: context.bodySmall?.copyWith(
                fontSize: 11,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            if (points.isEmpty || (!hasWords && tabIndex != 1))
              SizedBox(
                height: 140,
                child: Center(
                  child: Text(
                    '这个区间还没有码字记录',
                    style: context.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              )
            else
              StatsBarChart(
                points: points,
                barColor: colorScheme.primary,
                negativeBarColor: colorScheme.tertiary,
              ),
          ],
        ),
      ),
    );
  }

  /// 按当前视图生成柱状图数据点
  List<ChartPoint> _buildPoints() {
    final points = <ChartPoint>[];
    var cumulative = 0;
    for (var i = 0; i < stats.length; i++) {
      final stat = stats[i];
      final label = '${stat.date.month}/${stat.date.day}';
      switch (tabIndex) {
        case 1:
          final int previous = i == 0 ? 0 : stats[i - 1].wordsAdded;
          points.add(ChartPoint(label: label, value: stat.wordsAdded - previous));
        case 2:
          cumulative += stat.wordsAdded;
          points.add(ChartPoint(label: label, value: cumulative));
        default:
          points.add(ChartPoint(label: label, value: stat.wordsAdded));
      }
    }
    return points;
  }

  /// 图表上方的结论行，避免全靠肉眼估读
  String _buildCaption(int total) {
    if (stats.isEmpty) return '暂无数据';
    if (tabIndex == 2) {
      return '区间累计 ${WordCountUtils.formatWordCountShort(total, wanThreshold: 100000)} 字';
    }
    if (tabIndex == 1) {
      return '与前一日相比的增减，负值表示比前一天少写';
    }
    var peak = 0;
    var activeDays = 0;
    for (final stat in stats) {
      if (stat.wordsAdded > peak) peak = stat.wordsAdded;
      if (stat.wordsAdded > 0) activeDays++;
    }
    final average = stats.isEmpty ? 0 : total ~/ stats.length;
    return '合计 ${WordCountUtils.formatWordCountShort(total, wanThreshold: 100000)} 字'
        ' · 日均 ${WordCountUtils.formatWordCountShort(average, wanThreshold: 100000)} 字'
        ' · 峰值 ${WordCountUtils.formatWordCountShort(peak, wanThreshold: 100000)} 字'
        ' · 有效 $activeDays 天';
  }
}