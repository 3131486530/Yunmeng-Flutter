import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/shared/widgets/widgets.dart';
import 'package:yunmeng/core/theme/qw_theme_extension.dart';

/// 今日概览中的单项指标
class OverviewMetric {
  const OverviewMetric({required this.label, required this.value});

  /// 指标名（显示在数值下方）
  final String label;

  /// 指标值（已格式化，含单位）
  final String value;
}

/// 今日概览卡片
///
/// 四列并排显示码字字数、码字时长、码字速度与连续码字天数，
/// 右上角可切换今日/本周/本月/今年，切换只改取值区间，卡片位置不变。
class TodayOverviewCard extends StatelessWidget {
  const TodayOverviewCard({
    required this.title,
    required this.metrics,
    required this.rangeLabels,
    required this.rangeIndex,
    required this.onRangeChanged,
    this.tooltip,
    super.key,
  });

  /// 卡片标题（如「今日概览」）
  final String title;

  /// 指标列表，按从左到右顺序展示
  final List<OverviewMetric> metrics;

  /// 区间选项文案（如 今日/本周/本月/今年）
  final List<String> rangeLabels;

  /// 当前区间下标
  final int rangeIndex;

  /// 区间切换回调
  final ValueChanged<int> onRangeChanged;

  /// 标题右侧的说明文案，为空则不显示说明图标
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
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
                  title,
                  style: context.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                if (tooltip != null) ...[
                  const SizedBox(width: 4),
                  CursorTooltipTarget(
                    showTooltip: true,
                    tooltipContent:
                        Text(tooltip!, style: context.bodySmall),
                    child: Icon(
                      Icons.info_outline_rounded,
                      size: 14,
                      color: context.iconTintOr(colorScheme.onSurfaceVariant),
                    ),
                  ),
                ],
                const Spacer(),
                SizedBox(
                  width: 84,
                  child: CustomDropdown(
                    width: 84,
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
            const SizedBox(height: 10),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final metric in metrics)
                  Expanded(
                    child: Column(
                      children: [
                        Text(
                          metric.value,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.titleLarge?.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          metric.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.bodySmall?.copyWith(
                            fontSize: 11,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}