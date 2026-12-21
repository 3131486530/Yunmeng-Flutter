import 'package:material_ui/material_ui.dart';

import 'stats_line_chart.dart';

/// 柱状图
///
/// 与折线图共用 [ChartPoint]，用于「字数趋势」的三档视图：
/// 码字量与累计字数都是单向柱，较前日变化则是正负双向柱。
/// 出现负值时自动切成上下两半、共用一条零轴，负值向下画，
/// 这样「某天比前一天少写」不会被压成贴底的细条。
class StatsBarChart extends StatelessWidget {
  const StatsBarChart({
    required this.points,
    required this.barColor,
    this.negativeBarColor,
    this.height = 140,
    super.key,
  });

  /// 数据点（label 用于横轴，value 决定柱高）
  final List<ChartPoint> points;

  /// 正向柱颜色
  final Color barColor;

  /// 负向柱颜色，缺省时用主题的错误色
  final Color? negativeBarColor;

  /// 图表总高度（含横轴标签）
  final double height;

  @override
  Widget build(BuildContext context) {
    if (points.isEmpty) return SizedBox(height: height);
    final colorScheme = Theme.of(context).colorScheme;
    final int maxAbs = points.fold<int>(
      1,
      (max, point) => point.value.abs() > max ? point.value.abs() : max,
    );
    final bool hasNegative = points.any((point) => point.value < 0);
    // 点较多时横轴标签抽稀，避免近 30 天时日期互相压字
    final int labelStep = (points.length / 7).ceil().clamp(1, 30);
    return SizedBox(
      height: height,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: hasNegative
                ? _buildSymmetricBars(context, maxAbs)
                : _buildSingleBars(context, maxAbs),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              for (int i = 0; i < points.length; i++)
                Expanded(
                  child: Text(
                    (i % labelStep == 0 || i == points.length - 1)
                        ? points[i].label
                        : '',
                    maxLines: 1,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 9,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  /// 单向柱：零轴贴底
  Widget _buildSingleBars(BuildContext context, int maxAbs) {
    final colorScheme = Theme.of(context).colorScheme;
    return Stack(
      children: [
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Container(
            height: 1,
            color: colorScheme.outlineVariant.withValues(alpha: 0.6),
          ),
        ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final point in points)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 1.5),
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: FractionallySizedBox(
                      widthFactor: 0.66,
                      heightFactor: point.value <= 0
                          ? 0
                          : (point.value / maxAbs).clamp(0.02, 1.0),
                      child: Container(
                        decoration: BoxDecoration(
                          color: barColor,
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  /// 正负双向柱：零轴居中，上下两半各自按同一刻度缩放
  Widget _buildSymmetricBars(BuildContext context, int maxAbs) {
    final colorScheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: _buildHalfBars(context, maxAbs, positive: true)),
        Container(
          height: 1,
          color: colorScheme.outlineVariant.withValues(alpha: 0.6),
        ),
        Expanded(child: _buildHalfBars(context, maxAbs, positive: false)),
      ],
    );
  }

  /// 构建零轴一侧的柱子
  Widget _buildHalfBars(BuildContext context, int maxAbs, {required bool positive}) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final point in points)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 1.5),
              child: Align(
                alignment:
                    positive ? Alignment.bottomCenter : Alignment.topCenter,
                child: FractionallySizedBox(
                  widthFactor: 0.66,
                  heightFactor: _heightFactor(point.value, maxAbs, positive),
                  child: Container(
                    decoration: BoxDecoration(
                      color: positive
                          ? barColor
                          : (negativeBarColor ??
                              Theme.of(context).colorScheme.error),
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// 单根柱在本侧占半高的比例
  double _heightFactor(int value, int maxAbs, bool positive) {
    if (positive) {
      return value <= 0 ? 0 : (value / maxAbs).clamp(0.02, 1.0);
    }
    return value >= 0 ? 0 : ((-value) / maxAbs).clamp(0.02, 1.0);
  }
}