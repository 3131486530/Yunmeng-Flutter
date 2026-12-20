import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'stats_line_chart.dart';

/// 统计图表卡片
///
/// 带标题的折线图容器，用于展示码字字数或码字时长趋势。
class StatsChartCard extends StatelessWidget {
  /// 卡片标题
  final String title;

  /// 标题图标
  final IconData icon;

  /// 折线图数据点
  final List<ChartPoint> points;

  /// 折线颜色
  final Color lineColor;

  /// 数值标签（如"字数"、"时长"），显示在 tooltip 数值前
  final String valueLabel;

  /// Y 轴数值格式化函数
  final String Function(int value) valueFormatter;

  /// tooltip 数值格式化函数，为 null 时与 [valueFormatter] 一致
  final String Function(int value)? tooltipValueFormatter;

  /// 区间汇总文案（合计/日均/峰值），为空时不展示
  final String? summaryText;

  /// 参考线数值（如每日字数目标），为空时不绘制
  final int? referenceValue;

  /// 参考线文案，为空时不显示文字
  final String? referenceLabel;

  const StatsChartCard({
    required this.title,
    required this.icon,
    required this.points,
    required this.lineColor,
    required this.valueLabel,
    required this.valueFormatter,
    this.tooltipValueFormatter,
    this.summaryText,
    this.referenceValue,
    this.referenceLabel,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 18, color: lineColor),
                const SizedBox(width: 6),
                Text(title, style: context.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
              ],
            ),
            if (summaryText != null && summaryText!.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                summaryText!,
                style: context.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 12),
            if (_hasData)
              StatsLineChart(
                points: points,
                lineColor: lineColor,
                unit: '',
                valueLabel: valueLabel,
                valueFormatter: valueFormatter,
                tooltipValueFormatter: tooltipValueFormatter,
                referenceValue: referenceValue,
                referenceLabel: referenceLabel,
              )
            else
              _buildEmptyState(context),
          ],
        ),
      ),
    );
  }

  /// 是否已有有效数据（无数据点或全为 0 时不绘制折线）
  bool get _hasData => points.isNotEmpty && points.any((point) => point.value != 0);

  /// 构建空状态：保持与折线图一致的占位高度，避免切换区间时卡片高度跳动
  Widget _buildEmptyState(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 180,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.show_chart_rounded, size: 28, color: colorScheme.outline.withValues(alpha: 0.6)),
            const SizedBox(height: 8),
            Text(
              '暂无数据，开始码字后这里会显示趋势',
              style: context.bodySmall?.copyWith(color: colorScheme.outline),
            ),
          ],
        ),
      ),
    );
  }
}
